#include "functions/telemetry/racechrono_ble.h"

#include <Arduino.h>
#include <NimBLEDevice.h>
#include <esp_attr.h>
#include <esp_coexist.h>
#include <esp_system.h>

#include "functions/config/config.h"
#include "functions/core/state.h"
#include "functions/net/ble_api.h"

#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"
#include "freertos/task.h"

// OH_ENABLE_RC_BLE=0 drops the RaceChrono DIY service (0x1FF8): another
// board (the powertrain logger) is then the RaceChrono device and gets these
// values over ESP-NOW (espnow_link.cpp). NimBLE, the server and the app API
// stay up either way.
#ifndef OH_ENABLE_RC_BLE
#define OH_ENABLE_RC_BLE 0
#endif

namespace {

constexpr char kDeviceName[] = "OpenHaldex-RC";
// Advertised so the app finds this board by its API service, not by 0x1FF8
// (which the powertrain board advertises for RaceChrono).
constexpr char kApiServiceUuid[] = "4f480001-0000-4c44-8000-4f70656e4844";
constexpr uint16_t kRaceChronoServiceUuid = 0x1FF8;
constexpr uint16_t kCanDataCharacteristicUuid = 0x0001;
constexpr uint16_t kCanFilterCharacteristicUuid = 0x0002;
constexpr uint32_t kOpenHaldexTelemetryPid = 0xFFFF0001UL;
// Second decoded packet: chassis values that need firmware-side decoding (e.g.
// the steering sign fix), so RaceChrono doesn't have to decode raw frames.
constexpr uint32_t kOpenHaldexChassisPid = 0xFFFF0002UL;
constexpr uint32_t kOpenHaldexWheelPid = 0xFFFF0003UL;  // FL, FR, RL, RR in 0.01 km/h
constexpr uint32_t kOpenHaldexEnginePid = 0xFFFF0004UL;  // temps, boost, oil pressure, torque
constexpr uint16_t kMinNotifyIntervalMs = 20; // Protect the control loop: max 50 Hz per selected PID.
constexpr uint16_t kDefaultTelemetryIntervalMs = 50;
constexpr uint8_t kFilterCapacity = 32;
constexpr uint8_t kQueueDepth = 48;
constexpr uint32_t kBleBootGuardMagic = 0x5243424BUL; // "RCBK"; bump when the guarded startup sequence changes.
constexpr uint16_t kAdvIntervalMin = 160;  // x 0.625 ms
constexpr uint16_t kAdvIntervalMax = 320;
constexpr uint32_t kBleStartupDelayMs = 2500;

enum class BleBootPhase : uint8_t {
  Unknown = 0,
  InitializingStack = 1,
  CreatingServer = 2,
  CreatingService = 3,
  CreatingCharacteristics = 4,
  StartingAdvertising = 5,
  StartingTelemetryTask = 6,
  Running = 7,
  Failed = 8,
};

struct BleBootGuard {
  uint32_t magic;
  BleBootPhase phase;
};

// RTC memory survives a software/panic reset but is cleared by removing power.
// See racechronoBleInit(): only a crash skips BLE, and only for one boot.
// If BLE crashes during initialization, the next boot remains usable with BLE
// disabled rather than entering a permanent reboot loop.
RTC_NOINIT_ATTR BleBootGuard g_ble_boot_guard;

struct TelemetryPacket {
  uint32_t pid;
  uint8_t length;
  uint8_t data[8];
};

struct PidFilter {
  uint32_t pid;
  uint32_t last_queued_ms;
  uint16_t interval_ms;
  bool used;
};

QueueHandle_t g_packet_queue = nullptr;
NimBLECharacteristic* g_can_data_characteristic = nullptr;
portMUX_TYPE g_filter_lock = portMUX_INITIALIZER_UNLOCKED;
PidFilter g_filters[kFilterCapacity] = {};
bool g_allow_all = false;
uint16_t g_allow_all_interval_ms = kDefaultTelemetryIntervalMs;
uint32_t g_allow_all_last_queued_ms = 0;
// True while RaceChrono (or any client) is subscribed to CAN data. Tracked by
// subscription rather than connection, because the iOS app can be connected at
// the same time over the API service without wanting telemetry.
volatile bool g_client_connected = false;
constexpr uint8_t kMaxSubscribers = 4;
uint16_t g_subscribers[kMaxSubscribers] = {BLE_HS_CONN_HANDLE_NONE, BLE_HS_CONN_HANDLE_NONE,
                                           BLE_HS_CONN_HANDLE_NONE, BLE_HS_CONN_HANDLE_NONE};
portMUX_TYPE g_subscriber_lock = portMUX_INITIALIZER_UNLOCKED;

void setBleBootPhase(BleBootPhase phase, const char* message) {
  g_ble_boot_guard.magic = kBleBootGuardMagic;
  g_ble_boot_guard.phase = phase;
  Serial.printf("[racechrono] %s (stage %u)\n", message, (unsigned int)phase);
  Serial.flush();
}

void markBleStartupFailed() {
  g_can_data_characteristic = nullptr;
  if (g_ble_boot_guard.magic != kBleBootGuardMagic || g_ble_boot_guard.phase == BleBootPhase::Unknown ||
      g_ble_boot_guard.phase == BleBootPhase::Running) {
    g_ble_boot_guard.magic = kBleBootGuardMagic;
    g_ble_boot_guard.phase = BleBootPhase::Failed;
  }
}

uint16_t safeInterval(uint16_t requested_ms) {
  return requested_ms < kMinNotifyIntervalMs ? kMinNotifyIntervalMs : requested_ms;
}

void resetFilters() {
  portENTER_CRITICAL(&g_filter_lock);
  g_allow_all = false;
  g_allow_all_interval_ms = kDefaultTelemetryIntervalMs;
  g_allow_all_last_queued_ms = 0;
  for (PidFilter& filter : g_filters) {
    filter = {};
  }
  portEXIT_CRITICAL(&g_filter_lock);

  if (g_packet_queue) {
    xQueueReset(g_packet_queue);
  }
}

void allowAll(uint16_t interval_ms) {
  portENTER_CRITICAL(&g_filter_lock);
  g_allow_all = true;
  g_allow_all_interval_ms = safeInterval(interval_ms);
  g_allow_all_last_queued_ms = 0;
  portEXIT_CRITICAL(&g_filter_lock);
}

void allowPid(uint32_t pid, uint16_t interval_ms) {
  portENTER_CRITICAL(&g_filter_lock);
  PidFilter* free_filter = nullptr;
  for (PidFilter& filter : g_filters) {
    if (filter.used && filter.pid == pid) {
      filter.interval_ms = safeInterval(interval_ms);
      filter.last_queued_ms = 0;
      portEXIT_CRITICAL(&g_filter_lock);
      return;
    }
    if (!filter.used && !free_filter) {
      free_filter = &filter;
    }
  }
  if (free_filter) {
    free_filter->pid = pid;
    free_filter->interval_ms = safeInterval(interval_ms);
    free_filter->last_queued_ms = 0;
    free_filter->used = true;
  }
  portEXIT_CRITICAL(&g_filter_lock);
}

bool filterAllowsNow(uint32_t pid, uint32_t now_ms) {
  bool allowed = false;
  portENTER_CRITICAL(&g_filter_lock);
  if (g_allow_all) {
    if (g_allow_all_last_queued_ms == 0 || (now_ms - g_allow_all_last_queued_ms) >= g_allow_all_interval_ms) {
      g_allow_all_last_queued_ms = now_ms;
      allowed = true;
    }
  } else {
    for (PidFilter& filter : g_filters) {
      if (!filter.used || filter.pid != pid) {
        continue;
      }
      if (filter.last_queued_ms == 0 || (now_ms - filter.last_queued_ms) >= filter.interval_ms) {
        filter.last_queued_ms = now_ms;
        allowed = true;
      }
      break;
    }
  }
  portEXIT_CRITICAL(&g_filter_lock);
  return allowed;
}

void queuePacket(uint32_t pid, const uint8_t* data, uint8_t length) {
  if (!g_client_connected || !g_packet_queue || !data || length == 0 || length > 8) {
    return;
  }
  if (!filterAllowsNow(pid, millis())) {
    return;
  }

  TelemetryPacket packet = {};
  packet.pid = pid;
  packet.length = length;
  memcpy(packet.data, data, length);
  (void)xQueueSend(g_packet_queue, &packet, 0);
}

// Builds the four decoded packets (0xFFFF0001-0004). Shared by the RaceChrono
// notify path and the ESP-NOW forwarder.
void buildDecoded(uint8_t out[4][8]) {
  uint8_t* payload = out[0];
  const uint16_t speed_x100 = (uint16_t)min((uint32_t)received_vehicle_speed * 100UL, 65535UL);
  const uint16_t rpm = received_vehicle_rpm;
  const float pedal = constrain(received_pedal_value, 0.0f, 100.0f);

  // RaceChrono equation byte helpers decode big-endian values.
  payload[0] = (uint8_t)(speed_x100 >> 8);
  payload[1] = (uint8_t)speed_x100;
  payload[2] = (uint8_t)(rpm >> 8);
  payload[3] = (uint8_t)rpm;
  payload[4] = (uint8_t)(pedal * 2.55f + 0.5f);
  payload[5] = (uint8_t)constrain((int)lroundf(lock_target), 0, 100);
  payload[6] = (uint8_t)constrain((int)received_haldex_engagement, 0, 100);
  payload[7] = (uint8_t)openhaldexEffectiveMode();

  // 0xFFFF0002 (big-endian, for RaceChrono equations):
  //  0-1 steering angle, 0.1 deg, signed    2-3 brake pressure, 0.1 bar, signed
  //  4-5 Haldex clutch temp C, signed (0x7FFF = not yet read)
  //  6 gear   7 flags: bit0 ABS, bit1 ESP, bit2 EDS, bit3 reverse
  uint8_t* chassis = out[1];
  memset(chassis, 0, 8);
  const int16_t steering = received_steering_angle_decidegrees;
  const int16_t brake = received_brake_pressure_decibar;
  const int16_t clutch = received_haldex_clutch_temp_valid ? received_haldex_clutch_temp_c : (int16_t)0x7FFF;
  chassis[0] = (uint8_t)((uint16_t)steering >> 8);
  chassis[1] = (uint8_t)steering;
  chassis[2] = (uint8_t)((uint16_t)brake >> 8);
  chassis[3] = (uint8_t)brake;
  chassis[4] = (uint8_t)((uint16_t)clutch >> 8);
  chassis[5] = (uint8_t)clutch;
  chassis[6] = received_gear_number;
  chassis[7] = (received_abs_active ? 0x01 : 0) | (received_esp_active ? 0x02 : 0) | (received_eds_active ? 0x04 : 0) |
               (received_reverse_active ? 0x08 : 0);

  // 0xFFFF0003: four wheel speeds, uint16 big-endian, 0.01 km/h each.
  uint8_t* wheels = out[2];
  for (int i = 0; i < 4; i++) {
    wheels[i * 2] = (uint8_t)(received_wheel_speed_centi[i] >> 8);
    wheels[i * 2 + 1] = (uint8_t)received_wheel_speed_centi[i];
  }

  // 0xFFFF0004: engine. 0-3 coolant / oil / intake air / gearbox temp,
  // degC + 40 (u8). 4 boost, 0.02 bar (u8, gauge). 5 oil pressure, 0.1 bar
  // (u8). 6-7 gearbox input torque Nm, int16 big-endian (DSG only).
  auto temp40 = [](int16_t c) { return (uint8_t)constrain((int)c + 40, 0, 255); };
  uint8_t* engine = out[3];
  engine[0] = temp40(received_coolant_temp_c);
  engine[1] = temp40(received_oil_temp_c);
  engine[2] = temp40(received_intake_air_temp_c);
  engine[3] = temp40(received_trans_temp_c);
  engine[4] = (uint8_t)min((uint32_t)received_vehicle_boost / 20UL, 255UL);
  engine[5] = (uint8_t)constrain((int)received_oil_pressure_decibar, 0, 255);
  const int16_t torque = received_engine_torque_nm;
  engine[6] = (uint8_t)((uint16_t)torque >> 8);
  engine[7] = (uint8_t)torque;
}

constexpr uint32_t kDecodedPids[4] = {kOpenHaldexTelemetryPid, kOpenHaldexChassisPid, kOpenHaldexWheelPid,
                                      kOpenHaldexEnginePid};

void queueDecodedTelemetry() {
  uint8_t out[4][8];
  buildDecoded(out);
  for (int i = 0; i < 4; i++) queuePacket(kDecodedPids[i], out[i], 8);
}

// Returns the subscriber count after the change.
uint8_t setSubscriber(uint16_t conn, bool subscribed) {
  uint8_t count = 0;
  portENTER_CRITICAL(&g_subscriber_lock);
  int slot = -1;
  for (uint8_t i = 0; i < kMaxSubscribers; i++) {
    if (g_subscribers[i] == conn) {
      slot = i;
    }
  }
  if (subscribed && slot < 0) {
    for (uint8_t i = 0; i < kMaxSubscribers; i++) {
      if (g_subscribers[i] == BLE_HS_CONN_HANDLE_NONE) {
        g_subscribers[i] = conn;
        break;
      }
    }
  } else if (!subscribed && slot >= 0) {
    g_subscribers[slot] = BLE_HS_CONN_HANDLE_NONE;
  }
  for (uint8_t i = 0; i < kMaxSubscribers; i++) {
    if (g_subscribers[i] != BLE_HS_CONN_HANDLE_NONE) {
      count++;
    }
  }
  portEXIT_CRITICAL(&g_subscriber_lock);
  return count;
}

void subscriberChanged(uint16_t conn, bool subscribed) {
  const bool was_connected = g_client_connected;
  const uint8_t count = setSubscriber(conn, subscribed);
  g_client_connected = count > 0;
  if (subscribed && !was_connected) {
    resetFilters();
    LOG_INFO("racechrono", "BLE telemetry client subscribed");
  } else if (!g_client_connected && was_connected) {
    resetFilters();
    LOG_INFO("racechrono", "BLE telemetry client gone");
  }
}

volatile BleRadioMode g_radio_mode = BleRadioMode::Normal;

bool startAdvertisingForMode() {
  if (g_radio_mode == BleRadioMode::Silent) {
    return true;
  }
  return NimBLEDevice::startAdvertising();
}

class ServerCallbacks final : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer* server, NimBLEConnInfo& conn_info) override {
    LOG_INFO("racechrono", "BLE central connected handle=%u peers=%u", (unsigned)conn_info.getConnHandle(),
             (unsigned)server->getConnectedCount());
    if (g_radio_mode != BleRadioMode::Normal) {  // was already connecting when the test step began
      server->disconnect(conn_info.getConnHandle());
      return;
    }
    server->setDataLen(conn_info.getConnHandle(), 251);
#if OH_ENABLE_RC_BLE
    // 15 ms interval (the fastest iOS accepts) for RaceChrono telemetry, and
    // keep advertising so a second central (RaceChrono + the app) can join.
    server->updateConnParams(conn_info.getConnHandle(), 12, 12, 0, 400);
    startAdvertisingForMode();
#else
    // Only the app connects (5 Hz status): 30-50 ms interval and no
    // advertising while connected. Bluetooth and Wi-Fi share one radio, and
    // every BLE event holds back the cockpit's Wi-Fi frames.
    server->updateConnParams(conn_info.getConnHandle(), 24, 40, 0, 400);
#endif
  }

  void onDisconnect(NimBLEServer* server, NimBLEConnInfo& conn_info, int reason) override {
    (void)server;
    subscriberChanged(conn_info.getConnHandle(), false);
    bleApiOnDisconnect(conn_info.getConnHandle());
    LOG_INFO("racechrono", "BLE central disconnected reason=%d", reason);
    startAdvertisingForMode();
  }
};

class CanDataCallbacks final : public NimBLECharacteristicCallbacks {
  void onSubscribe(NimBLECharacteristic* characteristic, NimBLEConnInfo& conn_info, uint16_t sub_value) override {
    (void)characteristic;
    subscriberChanged(conn_info.getConnHandle(), sub_value != 0);
  }
};

class FilterCallbacks final : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* characteristic, NimBLEConnInfo& conn_info) override {
    (void)conn_info;
    const NimBLEAttValue& value = characteristic->getValue();
    const uint8_t* bytes = value.data();
    const size_t length = value.size();
    if (!bytes || length == 0) {
      return;
    }

    if (bytes[0] == 0 && length == 1) {
      resetFilters();
      return;
    }
    if (bytes[0] == 1 && length == 3) {
      allowAll(((uint16_t)bytes[1] << 8) | bytes[2]);
      return;
    }
    if (bytes[0] == 2 && length == 7) {
      const uint16_t interval_ms = ((uint16_t)bytes[1] << 8) | bytes[2];
      const uint32_t pid = ((uint32_t)bytes[3] << 24) | ((uint32_t)bytes[4] << 16) |
                           ((uint32_t)bytes[5] << 8) | bytes[6];
      allowPid(pid, interval_ms);
    }
  }
};

ServerCallbacks g_server_callbacks;
CanDataCallbacks g_can_data_callbacks;
FilterCallbacks g_filter_callbacks;

void telemetryTask(void* arg) {
  (void)arg;
  TelemetryPacket packet = {};
  uint32_t last_decoded_ms = 0;

  for (;;) {
    const uint32_t now_ms = millis();
    if (g_client_connected && (now_ms - last_decoded_ms) >= kDefaultTelemetryIntervalMs) {
      last_decoded_ms = now_ms;
      queueDecodedTelemetry();
    }

    if (xQueueReceive(g_packet_queue, &packet, pdMS_TO_TICKS(10)) == pdTRUE && g_client_connected &&
        g_can_data_characteristic) {
      uint8_t value[12] = {};
      // Packet ID is the one little-endian field in the RaceChrono BLE protocol.
      value[0] = (uint8_t)packet.pid;
      value[1] = (uint8_t)(packet.pid >> 8);
      value[2] = (uint8_t)(packet.pid >> 16);
      value[3] = (uint8_t)(packet.pid >> 24);
      memcpy(&value[4], packet.data, packet.length);
      // Send this frame's bytes explicitly. setValue()+notify() only marks the
      // attribute changed and NimBLE reads it later, so back-to-back frames
      // overwrote each other and RaceChrono received only the last of a burst.
      uint16_t targets[kMaxSubscribers];
      portENTER_CRITICAL(&g_subscriber_lock);
      memcpy(targets, g_subscribers, sizeof(targets));
      portEXIT_CRITICAL(&g_subscriber_lock);
      for (uint16_t conn : targets) {
        if (conn == BLE_HS_CONN_HANDLE_NONE) {
          continue;
        }
        // Out of host buffers (e.g. a big app response in flight): retry for a
        // few ms rather than dropping the frame.
        for (int attempt = 0; attempt < 4; attempt++) {
          if (g_can_data_characteristic->notify(value, packet.length + 4, conn)) {
            break;
          }
          vTaskDelay(pdMS_TO_TICKS(2));
        }
      }
    }
  }
}

bool initializeBleServer() {
  setBleBootPhase(BleBootPhase::InitializingStack, "Initializing NimBLE stack");
  if (!NimBLEDevice::init(kDeviceName)) {
    LOG_ERROR("racechrono", "NimBLE initialization failed");
    return false;
  }
  // Large MTU; data length extension is requested per connection in onConnect.
  NimBLEDevice::setMTU(517);
  // 1M PHY only. An iPhone switching the link to 2M was followed by an
  // interrupt watchdog reset on TT-Engine (same NimBLE, same chip): trace
  // ended in the BT controller on CPU0 ~0.6 s after the 2M PHY update. The
  // 3 Dec reset here "as the app connected" fits the same cause. The app
  // needs a few hundred bytes/s, so 1M costs nothing that matters.
  NimBLEDevice::setDefaultPhy(BLE_GAP_LE_PHY_1M_MASK, BLE_GAP_LE_PHY_1M_MASK);
  // Bond with "Just Works" (no PIN). Only the app's API characteristics require
  // encryption; RaceChrono's DIY service stays open as its protocol expects.
  NimBLEDevice::setSecurityAuth(true, false, true);
  NimBLEDevice::setSecurityIOCap(BLE_HS_IO_NO_INPUT_OUTPUT);

  // The cockpit link is the latency-critical radio user; the app's BLE is not.
  {
    const esp_err_t err = esp_coex_preference_set(ESP_COEX_PREFER_WIFI);
    LOG_INFO("racechrono", "coex prefer Wi-Fi: err=0x%x", (unsigned)err);
  }
  setBleBootPhase(BleBootPhase::CreatingServer, "Creating BLE server");
  NimBLEServer* server = NimBLEDevice::createServer();
  if (!server) {
    LOG_ERROR("racechrono", "Unable to create BLE server");
    return false;
  }
  server->setCallbacks(&g_server_callbacks, false);

#if OH_ENABLE_RC_BLE
  setBleBootPhase(BleBootPhase::CreatingService, "Creating RaceChrono service");
  NimBLEService* service = server->createService(NimBLEUUID(kRaceChronoServiceUuid));
  if (!service) {
    LOG_ERROR("racechrono", "Unable to create RaceChrono BLE service");
    return false;
  }

  setBleBootPhase(BleBootPhase::CreatingCharacteristics, "Creating RaceChrono characteristics");
  g_can_data_characteristic = service->createCharacteristic(
    NimBLEUUID(kCanDataCharacteristicUuid), NIMBLE_PROPERTY::READ | NIMBLE_PROPERTY::NOTIFY);
  NimBLECharacteristic* filter_characteristic =
    service->createCharacteristic(NimBLEUUID(kCanFilterCharacteristicUuid), NIMBLE_PROPERTY::WRITE);
  if (!g_can_data_characteristic || !filter_characteristic) {
    LOG_ERROR("racechrono", "Unable to create RaceChrono BLE characteristics");
    return false;
  }
  // Characteristic callbacks are never owned/deleted by NimBLE 2.x.
  filter_characteristic->setCallbacks(&g_filter_callbacks);
  g_can_data_characteristic->setCallbacks(&g_can_data_callbacks);
#endif

  // The app's JSON API shares this server. Not fatal if it fails: RaceChrono
  // telemetry still works.
  bleApiAttach(server);

  setBleBootPhase(BleBootPhase::StartingAdvertising, "Starting BLE advertising");
  NimBLEAdvertising* advertising = NimBLEDevice::getAdvertising();
  if (!advertising) {
    LOG_ERROR("racechrono", "Unable to create BLE advertiser");
    return false;
  }
  // Advertising packet (31 bytes max): flags 3 + API UUID 18 (+ 0x1FF8 4) =
  // 21/25 bytes. The name goes in the scan response so it never overflows.
  NimBLEAdvertisementData adv;
  adv.setFlags(BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP);
#if OH_ENABLE_RC_BLE
  adv.addServiceUUID(NimBLEUUID(kRaceChronoServiceUuid));
#endif
  adv.addServiceUUID(NimBLEUUID(kApiServiceUuid));
  NimBLEAdvertisementData scan;
  scan.setName(kDeviceName);
  advertising->enableScanResponse(true);
  // 100-200 ms between adverts (units of 0.625 ms): the app still finds the
  // board within a second, and the radio is left to Wi-Fi the rest of the time.
  advertising->setMinInterval(kAdvIntervalMin);
  advertising->setMaxInterval(kAdvIntervalMax);
  if (!advertising->setAdvertisementData(adv) || !advertising->setScanResponseData(scan)) {
    LOG_ERROR("racechrono", "Unable to set BLE advertising data");
    return false;
  }
  if (!advertising->start()) {
    LOG_ERROR("racechrono", "Unable to start BLE advertising");
    return false;
  }

#if OH_ENABLE_RC_BLE
  setBleBootPhase(BleBootPhase::StartingTelemetryTask, "Starting telemetry task");
  if (xTaskCreatePinnedToCore(telemetryTask, "racechronoBle", 4096, nullptr, 2, nullptr, OH_APP_TASK_CORE) != pdPASS) {
    LOG_ERROR("racechrono", "Unable to start BLE telemetry task");
    return false;
  }
#endif
  return true;
}

} // namespace

void racechronoBleInit() {
  if (g_packet_queue) {
    return;
  }

  if (g_ble_boot_guard.magic == kBleBootGuardMagic && g_ble_boot_guard.phase != BleBootPhase::Unknown &&
      g_ble_boot_guard.phase != BleBootPhase::Running) {
    // The previous boot did not finish BLE startup. Only a real crash (panic,
    // watchdog) or a clean startup failure skips BLE, and only for
    // this one boot: the guard is cleared so the next reset tries again. A
    // normal reset that merely interrupted startup (USB serial open, flashing,
    // RESET button, power-on) retries right away. Previously any of these left
    // BLE off until power was removed, which in the car may be never.
    const esp_reset_reason_t reason = esp_reset_reason();
    // A brownout is not BLE's fault: in the car it is the supply sagging
    // while the engine cranks, which often lands inside BLE startup (the
    // board powers up with the ignition, a second or two before the
    // starter). Skipping BLE then left the app and RaceChrono with no
    // board for the whole drive. Only real crashes skip it.
    const bool crashed = reason == ESP_RST_PANIC || reason == ESP_RST_INT_WDT || reason == ESP_RST_TASK_WDT ||
                         reason == ESP_RST_WDT;
    const BleBootPhase failed_phase = g_ble_boot_guard.phase;
    g_ble_boot_guard.phase = BleBootPhase::Unknown;
    if (crashed || failed_phase == BleBootPhase::Failed) {
      delay(kBleStartupDelayMs);
      Serial.printf("[racechrono] BLE skipped this boot (previous startup %s at stage %u, reset reason %d); "
                    "retrying on next reset\n",
                    crashed ? "crashed" : "failed", (unsigned int)failed_phase, (int)reason);
      Serial.flush();
      LOG_ERROR("racechrono", "BLE skipped this boot after a startup failure; retrying on next reset");
      return;
    }
    Serial.printf("[racechrono] Previous BLE startup interrupted by a normal reset (reason %d); retrying\n",
                  (int)reason);
  }

  g_packet_queue = xQueueCreate(kQueueDepth, sizeof(TelemetryPacket));
  if (!g_packet_queue) {
    LOG_ERROR("racechrono", "Unable to allocate BLE telemetry queue");
    return;
  }

  if (!initializeBleServer()) {
    markBleStartupFailed();
    Serial.println("[racechrono] BLE startup failed; will retry on next reset");
    Serial.flush();
    return;
  }

  g_ble_boot_guard.phase = BleBootPhase::Running;
  Serial.println("[racechrono] BLE ready as OpenHaldex-RC");
  Serial.flush();
  LOG_INFO("racechrono", "BLE DIY service ready name=%s", kDeviceName);
}

bool racechronoBleBacklog() {
  return g_client_connected && g_packet_queue && uxQueueMessagesWaiting(g_packet_queue) > 0;
}

int racechronoBleConnections() {
  NimBLEServer* server = NimBLEDevice::getServer();
  return server ? (int)server->getConnectedCount() : 0;
}

float racechronoBleConnIntervalMs() {
  NimBLEServer* server = NimBLEDevice::getServer();
  if (!server || server->getConnectedCount() == 0) {
    return 0.0f;
  }
  return server->getPeerInfo((uint8_t)0).getConnInterval() * 1.25f;
}

bool racechronoBleSetRadioMode(BleRadioMode mode) {
  static bool applied = true;  // false: the last switch failed, so run it again
  if (mode == g_radio_mode && applied) {
    return true;
  }
  NimBLEServer* server = NimBLEDevice::getServer();
  NimBLEAdvertising* advertising = NimBLEDevice::getAdvertising();
  if (!server || !advertising || g_ble_boot_guard.phase != BleBootPhase::Running) {
    return false;  // BLE skipped or failed this boot
  }
  g_radio_mode = mode;
  bool ok = NimBLEDevice::stopAdvertising();
  const bool normal = mode == BleRadioMode::Normal;
  const bool slow = mode == BleRadioMode::AdvertiseSlow;
  advertising->setConnectableMode(normal ? BLE_GAP_CONN_MODE_UND : BLE_GAP_CONN_MODE_NON);
  advertising->setMinInterval(slow ? 1600 : kAdvIntervalMin);
  advertising->setMaxInterval(slow ? 1600 : kAdvIntervalMax);
  if (!normal) {
    for (const uint16_t handle : server->getPeerDevices()) {
      server->disconnect(handle);
    }
  }
  applied = startAdvertisingForMode() && ok;
  return applied;
}

void racechronoBuildDecoded(uint32_t pids[4], uint8_t data[4][8]) {
  buildDecoded(data);
  for (int i = 0; i < 4; i++) pids[i] = kDecodedPids[i];
}

void racechronoBleSubmitChassisFrame(const twai_message_t& frame) {
  if (frame.rtr || frame.data_length_code == 0) {
    return;
  }
  queuePacket(frame.identifier & 0x1FFFFFFFUL, frame.data, min((uint8_t)8, frame.data_length_code));
}
