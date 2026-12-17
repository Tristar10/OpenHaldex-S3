#include "functions/telemetry/mmi_link.h"

#include <Arduino.h>
#include <WiFi.h>
#include <WiFiUdp.h>

#include "functions/api/api.h"  // OH_ENABLE_WEB
#include "functions/config/config.h"
#include "functions/core/state.h"
#include "functions/core/launch.h"
#include "functions/diag/radio_test.h"
#include "functions/presets/presets.h"
#include "functions/storage/storage.h"
#include "functions/telemetry/ble_drive.h"
#include "functions/telemetry/espnow_link.h"
#include "functions/telemetry/racechrono_ble.h"

#include <esp_heap_caps.h>
#include <esp_timer.h>
#include <esp_wifi.h>

#include "freertos/FreeRTOS.h"

namespace {

// The stock MMI firewall passes UDP 49153-49162 from hotspot clients, the
// range wireless CarPlay/AirPlay also takes ports from. The head unit's
// receiver binds whichever port in it is free, so the board discovers it:
// while unlinked, probes step through the range (starting at the last port
// that answered) and the port an ack comes back from is the one kept.
constexpr uint16_t kPortFirst = 49153;
constexpr uint16_t kPortLast = 49162;
constexpr uint16_t kPortDefault = 49160;
constexpr uint32_t kKey = 0;                 // ttlink -k
constexpr uint32_t kStreamIntervalMs = 40;   // 25 Hz once the head unit answers
constexpr uint32_t kProbeIntervalMs = 250;   // until then, one probe per 250 ms, next port each time
constexpr uint32_t kQuietMs = 300;          // no ack this long -> slow down until one arrives
constexpr uint32_t kQuietIntervalMs = 250;
constexpr uint32_t kLinkTimeoutMs = 3000;    // no ack this long -> back to probing
constexpr uint32_t kSocketRecycleMs = 10000; // unanswered probing this long -> new socket
constexpr uint32_t kIdleIntervalMs = 500;    // STA not connected
constexpr uint32_t kCatalogRepeatMs = 5000;  // TTP1 re-sent while linked (UDP can drop it)
constexpr uint8_t kCmdApplyPreset = 1;
constexpr uint8_t kCmdSetMode = 2;   // byte 11 = openhaldex_mode_t (not MANUAL)
constexpr uint8_t kCmdSetLock = 3;   // byte 11 = lock % 0..100 -> MANUAL mode
constexpr uint8_t kCmdTestPattern = 4;  // byte 11 = seconds/10 (0 = stop), test pattern on TTG1


// Channel ids. Keep in sync with ttlink.c and gauge-send.py.
enum : uint16_t {
  CH_RPM = 1,
  CH_SPEED = 2,          // km/h
  CH_PEDAL = 3,          // %
  CH_TORQUE = 4,         // Nm (DSG gearbox input torque)
  CH_COOLANT = 5,        // degC
  CH_OIL = 6,            // degC
  CH_IAT = 7,            // degC
  CH_BOOST = 8,          // kPa above atmospheric
  CH_HALDEX_REQ = 10,    // % (OpenHaldex lock target)
  CH_HALDEX_ACT = 11,    // % (reported engagement)
  CH_MODE = 12,          // openhaldex mode number
  CH_GEAR = 13,          // GE_Zielgang: 0 P/N, 1-7, 8 R (MO_Istgang fallback)
  CH_TRANS = 16,         // degC, DSG sump
  CH_OIL_PRESS = 18,     // bar
  CH_CLUTCH_TEMP = 19,   // degC, Haldex clutch (UDS, ~2 s)
  CH_STEERING = 20,      // deg
  CH_BRAKE = 21,         // bar
  CH_PRESET = 22,        // active preset id, 255 = none (confirms TTC1 APPLY_PRESET)
  CH_MANUAL_LOCK = 23,   // MANUAL setpoint %, 255 = not in MANUAL (confirms TTC1 SET_LOCK)
  CH_DSG_LAUNCH = 24,    // 1 = DSG launch control active (GETRIEBE_14 GE_LaunchControl)
  CH_LAUNCH_STATE = 25,  // board launch detector: 0 idle, 1 armed, 2 running, 3 done, 4 aborted
  CH_LAUNCH_TIME = 26,   // s: running time, or the 0-100 km/h result when done
  CH_SELECTOR = 31,      // GE_Fahrstufe: 5 P, 6 R, 7 N, 8 D, 9 S (only while GETRIEBE_11 is fresh)
  CH_WHEEL_FL = 40,      // km/h (0.01 steps); 41 FR, 42 RL, 43 RR
  CH_CHASSIS_FLAGS = 44, // bit0 ABS, bit1 ESP, bit2 EDS active, bit3 reverse
  CH_RADIO_TEST = 45,    // step of the parked radio test, only while it runs
  CH_BLE_ON = 46,        // 1 = Bluetooth on, 0 = silent while driving (for the log)
  CH_UPTIME = 60,        // s
  CH_RSSI = 61,          // dBm
  CH_SENT = 62,
};

size_t addValue(uint8_t* buf, size_t len, uint8_t& count, uint16_t id, float value);

volatile uint32_t g_test_until_ms = 0;  // test pattern active while millis() < this

bool testActive(uint32_t now) { return g_test_until_ms != 0 && (int32_t)(g_test_until_ms - now) > 0; }

// 0..1..0 triangle with the given period.
float tri(float t, float period) {
  const float x = fmodf(t, period) / period;
  return x < 0.5f ? x * 2.0f : (1.0f - x) * 2.0f;
}

// Fills the TTG1 values with a sweep. 20 s cycle: 4 s held launch (standing,
// brake 60 bar, throttle 100 %, DSG launch flag, lock ramping to 100), then
// 16 s of every channel sweeping through its range.
size_t buildTestValues(uint8_t* buf, size_t len, uint8_t& count, uint32_t now) {
  const float t = now / 1000.0f;
  const float cyc = fmodf(t, 20.0f);
  const bool launch = cyc < 4.0f;
  const float s = tri(t, 8.0f);
  const float lock = launch ? fminf(100.0f, cyc * 40.0f) : 100.0f * tri(t, 6.0f);
  len = addValue(buf, len, count, CH_RPM, launch ? 3800.0f : 800.0f + 6200.0f * s);
  len = addValue(buf, len, count, CH_SPEED, launch ? 0.0f : 200.0f * s);
  len = addValue(buf, len, count, CH_PEDAL, launch ? 100.0f : 100.0f * tri(t, 5.0f));
  len = addValue(buf, len, count, CH_TORQUE, launch ? 250.0f : -50.0f + 450.0f * s);
  len = addValue(buf, len, count, CH_COOLANT, 60.0f + 50.0f * tri(t, 30.0f));
  len = addValue(buf, len, count, CH_OIL, 60.0f + 70.0f * tri(t, 34.0f));
  len = addValue(buf, len, count, CH_IAT, 10.0f + 50.0f * tri(t, 26.0f));
  len = addValue(buf, len, count, CH_BOOST, launch ? 80.0f : 180.0f * s);
  len = addValue(buf, len, count, CH_HALDEX_REQ, lock);
  len = addValue(buf, len, count, CH_HALDEX_ACT, fmaxf(0.0f, lock - 8.0f));
  len = addValue(buf, len, count, CH_MODE, (float)(int)openhaldexEffectiveMode());
  len = addValue(buf, len, count, CH_GEAR, launch ? 1.0f : (float)(1 + ((int)t % 7)));
  len = addValue(buf, len, count, CH_TRANS, 50.0f + 60.0f * tri(t, 28.0f));
  len = addValue(buf, len, count, CH_OIL_PRESS, launch ? 3.5f : 1.0f + 4.0f * s);
  len = addValue(buf, len, count, CH_CLUTCH_TEMP, 30.0f + 90.0f * tri(t, 24.0f));
  len = addValue(buf, len, count, CH_STEERING, launch ? 0.0f : 180.0f * sinf(t * 0.8f));
  len = addValue(buf, len, count, CH_BRAKE, launch ? 60.0f : 100.0f * tri(t, 7.0f));
  len = addValue(buf, len, count, CH_DSG_LAUNCH, launch ? 1.0f : 0.0f);
  len = addValue(buf, len, count, CH_LAUNCH_STATE, launch ? 1.0f : (cyc < 9.0f ? 2.0f : (cyc < 14.0f ? 3.0f : 0.0f)));
  len = addValue(buf, len, count, CH_LAUNCH_TIME, cyc < 4.0f ? 0.0f : (cyc < 9.0f ? cyc - 4.0f : (cyc < 14.0f ? 4.87f : 0.0f)));
  return len;
}

WiFiUDP g_udp;
bool g_udp_open = false;
uint32_t g_udp_open_ms = 0;  // when the socket was (re)opened

// Close the socket so the next tick opens a fresh one (new local port).
void closeSocket() {
  if (g_udp_open) {
    g_udp.stop();
    g_udp_open = false;
  }
}
bool g_started = false;

// Port the head unit's receiver is on (last one that answered, or the one
// being probed). Written by the tick and readIncoming(), both on loop().
uint16_t g_port = kPortDefault;
uint16_t g_good_port = kPortDefault;  // last port an ack came from

uint16_t nextPort(uint16_t p) { return p >= kPortLast ? kPortFirst : (uint16_t)(p + 1); }

portMUX_TYPE g_stats_mux = portMUX_INITIALIZER_UNLOCKED;
MmiLinkStats g_stats = {};
uint32_t g_last_ack_ms = 0;

// Send times by sequence number, for round-trip time.
constexpr size_t kRing = 64;
uint32_t g_sent_ms[kRing];
uint32_t g_sent_us[kRing];
MmiTiming g_timing = {};
uint32_t g_last_send_us = 0;

volatile uint16_t g_last_seq = 0;

// Radio test step window. Round trips count only for frames sent inside it.
MmiStepTiming g_step = {};
volatile bool g_step_on = false;
uint32_t g_step_start_us = 0;
int64_t g_tsf_offset_us = 0;  // hotspot TSF - esp_timer, at the step's start
constexpr uint32_t kBeaconPeriodUs = 102400;

void noteSendDt(MmiTiming& t, uint32_t dt) {
  if (t.sendDtN == 0 || dt < t.sendDtMinUs) t.sendDtMinUs = dt;
  if (dt > t.sendDtMaxUs) t.sendDtMaxUs = dt;
  t.sendDtSumUs += dt;
  t.sendDtN++;
}

void noteRtt(MmiTiming& t, uint32_t rtt_us) {
  if (t.rttN == 0 || rtt_us < t.rttMinUs) t.rttMinUs = rtt_us;
  if (rtt_us > t.rttMaxUs) t.rttMaxUs = rtt_us;
  t.rttSumUs += rtt_us;
  t.rttN++;
}

// Called under g_stats_mux after each accepted send.
void timingNoteSend(uint16_t seq) {
  const uint32_t now_us = (uint32_t)esp_timer_get_time();
  g_sent_us[seq % kRing] = now_us;
  if (g_last_send_us != 0) {
    const uint32_t dt = now_us - g_last_send_us;
    noteSendDt(g_timing, dt);
    if (g_step_on) noteSendDt(g_step.base, dt);
  }
  g_last_send_us = now_us;
  g_last_seq = seq;
  g_timing.sends++;
  if (g_step_on) g_step.base.sends++;
}

// Called under g_stats_mux for each ack that matches a send.
void timingNoteRtt(uint32_t sent_us, uint32_t rtt_us) {
  noteRtt(g_timing, rtt_us);
  if (!g_step_on || (int32_t)(sent_us - g_step_start_us) < 0) return;
  noteRtt(g_step.base, rtt_us);
  size_t bin = 0;
  while (bin + 1 < kMmiRttBins && rtt_us >= kMmiRttBinMs[bin] * 1000UL) bin++;
  g_step.rttHist[bin]++;
  if (g_step.tsfValid) {
    const int64_t sent64 = esp_timer_get_time() - rtt_us;
    const uint32_t phase = (uint32_t)((uint64_t)(sent64 + g_tsf_offset_us) % kBeaconPeriodUs);
    const size_t b = phase * kMmiBeaconBins / kBeaconPeriodUs;
    g_step.beaconN[b]++;
    g_step.beaconRttSumUs[b] += rtt_us;
  }
}
uint16_t g_sent_seq[kRing];

void put16(uint8_t* p, uint16_t v) {
  p[0] = (uint8_t)(v >> 8);
  p[1] = (uint8_t)v;
}

void put32(uint8_t* p, uint32_t v) {
  p[0] = (uint8_t)(v >> 24);
  p[1] = (uint8_t)(v >> 16);
  p[2] = (uint8_t)(v >> 8);
  p[3] = (uint8_t)v;
}

uint32_t get32(const uint8_t* p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
}

size_t addValue(uint8_t* buf, size_t len, uint8_t& count, uint16_t id, float value) {
  put16(buf + len, id);
  put32(buf + len + 2, (uint32_t)(int32_t)lroundf(value * 1000.0f));
  count++;
  return len + 6;
}

// Uptime as exact ms (the wire value is seconds x 1000): a float of
// millis()/1000 loses whole milliseconds after a few hours, and the head unit
// times each frame's delivery from it.
size_t addUptime(uint8_t* buf, size_t len, uint8_t& count) {
  put16(buf + len, CH_UPTIME);
  put32(buf + len + 2, millis());
  count++;
  return len + 6;
}

constexpr uint32_t kSlowChannelMs = 250;

size_t buildDatagram(uint8_t* buf, uint16_t seq, uint32_t sent) {
  memcpy(buf, "TTG1", 4);
  put32(buf + 4, kKey);
  put16(buf + 8, seq);
  const uint32_t now = millis();
  const bool test = testActive(now);
  buf[10] = test ? 0x01 : 0;  // flags: bit0 = test pattern
  uint8_t count = 0;
  size_t len = 12;
  // Temperatures, signal strength and the sent counter barely change: send
  // them 4 times a second (the head unit blanks a channel after 1.5 s; it keeps each channel's last value), so
  // the 25 Hz frames carry only what moves.
  static uint32_t next_slow_ms = 0;
  const bool slow = (int32_t)(now - next_slow_ms) >= 0;
  if (slow) next_slow_ms = now + kSlowChannelMs;

  if (test) {
    len = buildTestValues(buf, len, count, now);
  } else {
  // Boost (8), gear (13) and selector (31) are owned by the TT-Engine board
  // (OBD polling); oil pressure (18) can't be read on this car. The MMI locks
  // each channel to one sender. BLE/RaceChrono still gets everything.
  len = addValue(buf, len, count, CH_RPM, received_vehicle_rpm);
  len = addValue(buf, len, count, CH_SPEED, received_vehicle_speed);
  len = addValue(buf, len, count, CH_PEDAL, constrain(received_pedal_value, 0.0f, 100.0f));
  len = addValue(buf, len, count, CH_TORQUE, received_engine_torque_nm);
  if (slow) {
    len = addValue(buf, len, count, CH_COOLANT, received_coolant_temp_c);
    len = addValue(buf, len, count, CH_OIL, received_oil_temp_c);
    len = addValue(buf, len, count, CH_IAT, received_intake_air_temp_c);
    len = addValue(buf, len, count, CH_TRANS, received_trans_temp_c);
    if (received_haldex_clutch_temp_valid) {
      len = addValue(buf, len, count, CH_CLUTCH_TEMP, received_haldex_clutch_temp_c);
    }
  }
  len = addValue(buf, len, count, CH_HALDEX_REQ, lock_target);
  len = addValue(buf, len, count, CH_HALDEX_ACT, received_haldex_engagement);
  len = addValue(buf, len, count, CH_MODE, (float)(int)openhaldexEffectiveMode());
  len = addValue(buf, len, count, CH_STEERING, received_steering_angle_decidegrees / 10.0f);
  len = addValue(buf, len, count, CH_BRAKE, received_brake_pressure_decibar / 10.0f);
  len = addValue(buf, len, count, CH_DSG_LAUNCH, received_dsg_launch_active ? 1.0f : 0.0f);
  len = addValue(buf, len, count, CH_LAUNCH_STATE, (float)launchState());
  len = addValue(buf, len, count, CH_LAUNCH_TIME, launchElapsedMs() / 1000.0f);
  // For the log, not drawn: every other full frame (12.5 Hz).
  static bool chassis_turn = false;
  chassis_turn = !chassis_turn;
  if (chassis_turn) {
    for (int i = 0; i < 4; i++) {
      len = addValue(buf, len, count, CH_WHEEL_FL + i, received_wheel_speed_centi[i] / 100.0f);
    }
    len = addValue(buf, len, count, CH_CHASSIS_FLAGS,
                   (float)((received_abs_active ? 1 : 0) | (received_esp_active ? 2 : 0) |
                           (received_eds_active ? 4 : 0) | (received_reverse_active ? 8 : 0)));
  }
  }
  len = addValue(buf, len, count, CH_PRESET, presetsActiveId());
  len = addValue(buf, len, count, CH_MANUAL_LOCK,
                 state.mode == MODE_MANUAL ? (float)manualLockPct : 255.0f);
  if (radioTestStep() != 0) {
    len = addValue(buf, len, count, CH_RADIO_TEST, (float)radioTestStep());
  }
  len = addUptime(buf, len, count);
  if (slow || test) {
    len = addValue(buf, len, count, CH_BLE_ON, bleDriveSilent() ? 0.0f : 1.0f);
    len = addValue(buf, len, count, CH_RSSI, (float)WiFi.RSSI());
    len = addValue(buf, len, count, CH_SENT, (float)sent);
  }

  buf[11] = count;
  return len;
}

// Preset catalog, TTP1: magic, key u32, catalog version u16, count u8, then
// per preset: id u8, mode u8, name length u8, name bytes (<= 16, no NUL).
void sendCatalog(IPAddress gateway) {
  uint8_t buf[11 + kPresetMax * (3 + kPresetNameMax)];
  memcpy(buf, "TTP1", 4);
  put32(buf + 4, kKey);
  put16(buf + 8, presetsCatalogVersion());
  size_t len = 11;
  uint8_t count = 0;
  PresetInfo p;
  for (uint8_t i = 0; i < presetsCount() && presetsGet(i, p); i++) {
    const size_t n = strnlen(p.name, kPresetNameMax);
    buf[len++] = p.id;
    buf[len++] = p.mode;
    buf[len++] = (uint8_t)n;
    memcpy(buf + len, p.name, n);
    len += n;
    count++;
  }
  buf[10] = count;
  if (g_udp.beginPacket(gateway, g_port) == 1) {
    g_udp.write(buf, len);
    g_udp.endPacket();
  }
}

// Command reply, TTR1: magic, key u32, echoed command seq u16, result u8
// (PresetResult; 0 = ok), active preset id u8, catalog version u16.
void sendCommandReply(IPAddress gateway, uint16_t cmd_seq, uint8_t result) {
  uint8_t buf[14];
  memcpy(buf, "TTR1", 4);
  put32(buf + 4, kKey);
  put16(buf + 8, cmd_seq);
  buf[10] = result;
  buf[11] = presetsActiveId();
  put16(buf + 12, presetsCatalogVersion());
  if (g_udp.beginPacket(gateway, g_port) == 1) {
    g_udp.write(buf, sizeof(buf));
    g_udp.endPacket();
  }
}

// Command, TTC1: magic, key u32, command seq u16, command u8, then for
// APPLY_PRESET (1): preset id u8, catalog version u16. 14 bytes.
// A repeated seq within 5 s (the head unit retrying after a lost TTR1; retries
// are ~500 ms apart) is answered again without re-applying. After 5 s the same
// number counts as a new command, so a rebooted head unit that restarts its
// numbering is not ignored.
void handleCommand(const uint8_t* in, int n, IPAddress gateway) {
  static int32_t last_seq = -1;
  static uint8_t last_result = 0;
  static uint32_t last_cmd_ms = 0;
  constexpr uint32_t kRetryWindowMs = 5000;
  if (n < 14 || get32(in + 4) != kKey) {
    return;
  }
  const uint16_t seq = (uint16_t)((in[8] << 8) | in[9]);
  const uint8_t cmd = in[10];
  if ((int32_t)seq == last_seq && millis() - last_cmd_ms < kRetryWindowMs) {
    sendCommandReply(gateway, seq, last_result);
    return;
  }
  uint8_t result = 0xFF;  // unknown command
  if (cmd == kCmdApplyPreset) {
    const uint8_t id = in[11];
    const uint16_t version = (uint16_t)((in[12] << 8) | in[13]);
    result = (uint8_t)presetsApply(id, version);
    LOG_INFO("mmi", "APPLY_PRESET id=%u ver=0x%04X -> %s", (unsigned)id, (unsigned)version,
             presetsResultName((PresetResult)result));
  } else if (cmd == kCmdSetMode) {
    result = (uint8_t)presetsSetMode(in[11]);
    LOG_INFO("mmi", "SET_MODE %u -> %s", (unsigned)in[11], presetsResultName((PresetResult)result));
  } else if (cmd == kCmdTestPattern) {
    mmiLinkTestPattern((uint16_t)in[11] * 10);
    result = 0;
    LOG_INFO("mmi", "TEST_PATTERN %u s", (unsigned)in[11] * 10);
  } else if (cmd == kCmdSetLock) {
    result = (uint8_t)presetsSetManualLock(in[11]);
    LOG_INFO("mmi", "SET_LOCK %u%% -> %s", (unsigned)in[11], presetsResultName((PresetResult)result));
  }
  last_seq = seq;
  last_result = result;
  last_cmd_ms = millis();
  sendCommandReply(gateway, seq, result);
}

// Bench override: send to this address instead of the STA gateway (0 = use
// the gateway, which is the MMI in the car). Set from /api/wifi "mmiTarget".
static volatile uint32_t g_target_override = 0;

// Head-unit link stats (tt-zoom tele33+): "TTQ1" to the receiver's port gets
// one "TTS1" + JSON reply. Only queried at 1 Hz while the app asked for it in
// the last 10 s (/api/mmi/hu), so the car normally never sees the extra traffic.
constexpr size_t kHuJsonMax = 1600;
constexpr uint32_t kHuQueryIntervalMs = 1000;
constexpr uint32_t kHuWantedMs = 10000;
char g_hu_json[kHuJsonMax + 1];
size_t g_hu_json_len = 0;
uint32_t g_hu_json_ms = 0;
volatile uint32_t g_hu_wanted_ms = 0;
portMUX_TYPE g_hu_mux = portMUX_INITIALIZER_UNLOCKED;
uint8_t g_rx_buf[kHuJsonMax + 4];

void sendHuQuery(IPAddress gateway) {
  if (g_udp.beginPacket(gateway, g_port) == 1) {
    g_udp.write((const uint8_t*)"TTQ1", 4);
    g_udp.endPacket();
  }
}

// Drains queued datagrams from the head unit: "TTS1" stats replies, "TTA1" acks (echoed seq u16 @4,
// reserved u16 @6, rx u32 @8, lost u32 @12, head-unit uptime u32 @16) and
// "TTC1" commands. Anything not from the STA gateway is ignored.
void readIncoming(IPAddress gateway) {
  uint8_t* in = g_rx_buf;
  for (;;) {
    const int size = g_udp.parsePacket();
    if (size <= 0) {
      return;
    }
    const int n = g_udp.read(in, sizeof(g_rx_buf));
    if (n < 4 || g_udp.remoteIP() != gateway) {
      continue;
    }
    if (memcmp(in, "TTS1", 4) == 0) {
      const size_t len = (size_t)n - 4;
      if (len <= kHuJsonMax) {
        portENTER_CRITICAL(&g_hu_mux);
        memcpy(g_hu_json, in + 4, len);
        g_hu_json[len] = 0;
        g_hu_json_len = len;
        g_hu_json_ms = millis() | 1;
        portEXIT_CRITICAL(&g_hu_mux);
      }
      continue;
    }
    const uint16_t from_port = g_udp.remotePort();
    const bool port_ok = from_port >= kPortFirst && from_port <= kPortLast;
    if (memcmp(in, "TTC1", 4) == 0) {
      if (port_ok) {
        g_port = from_port;  // reply to the port the receiver sends from
      }
      handleCommand(in, n, gateway);
      continue;
    }
    if (n < 20 || memcmp(in, "TTA1", 4) != 0) {
      continue;
    }
    if (port_ok && from_port != g_good_port) {
      LOG_INFO("mmi", "head unit answering on udp %u", (unsigned)from_port);
    }
    if (port_ok) {
      g_port = from_port;
      g_good_port = from_port;
    }
    const uint16_t seq = (uint16_t)((in[4] << 8) | in[5]);
    const uint32_t now = millis();
    const size_t slot = seq % kRing;

    portENTER_CRITICAL(&g_stats_mux);
    if (g_sent_seq[slot] == seq) {
      const uint32_t rtt_us = (uint32_t)esp_timer_get_time() - g_sent_us[slot];
      timingNoteRtt(g_sent_us[slot], rtt_us);
      const uint32_t rtt = now - g_sent_ms[slot];
      g_stats.rttLastMs = rtt;
      if (rtt > g_stats.rttMaxMs) {
        g_stats.rttMaxMs = rtt;
      }
    }
    g_stats.acks++;
    g_stats.huRx = get32(in + 8);
    g_stats.huLost = get32(in + 12);
    g_last_ack_ms = now;
    portEXIT_CRITICAL(&g_stats_mux);
  }
}

// Called from loop() (~100 Hz). Never blocks: one non-blocking UDP send at
// most per call, plus draining any queued acks. Keeps its state in statics so
// it needs no task of its own (saves a 4 KB stack).
// Fast frame (off by default): rpm, pedal, speed only, flags bit1, sent
// between the full frames. Same seq/ack stream as the full frames.
volatile uint8_t g_fast_hz = 0;
volatile uint32_t g_fast_gw = 0;  // gateway while linked, else 0

size_t buildFastDatagram(uint8_t* buf, uint16_t seq) {
  memcpy(buf, "TTG1", 4);
  put32(buf + 4, kKey);
  put16(buf + 8, seq);
  buf[10] = 0x02;  // flags: bit1 = fast frame (subset of channels)
  uint8_t count = 0;
  size_t len = 12;
  len = addValue(buf, len, count, CH_RPM, received_vehicle_rpm);
  len = addValue(buf, len, count, CH_PEDAL, constrain(received_pedal_value, 0.0f, 100.0f));
  len = addValue(buf, len, count, CH_SPEED, received_vehicle_speed);
  // Send time (ms resolution), so the head unit can tell send jitter from
  // Wi-Fi/receive jitter.
  len = addUptime(buf, len, count);
  buf[11] = count;
  return len;
}

// Wi-Fi stall diagnosis: log the moment sends start being refused (the
// stall onset, seconds before the maintain task reacts) and when they come
// back. Heap, RSSI, how long the head unit had been silent, BLE load and the
// ESP-NOW side tell a heap/coexistence stall from a head unit that stopped
// answering. All in the board log (app: More > Logs).
void noteSendResult(bool ok, uint32_t now) {
  static bool failing = false;
  static uint32_t fail_since_ms = 0;
  static uint32_t fails = 0;
  if (!ok) {
    fails++;
    if (!failing) {
      failing = true;
      fail_since_ms = now;
      EspnowLinkStats en;
      espnowLinkGetStats(en);
      const uint32_t last_ack = g_last_ack_ms;
      LOG_WARN("wifidiag",
               "send refused: free_int=%u largest=%u min_ever=%u rssi=%d ack_age=%ld ble_conn=%d ble_backlog=%d "
               "espnow_sent=%lu espnow_fail=%lu espnow_err=0x%lx fast_hz=%u up=%lus",
               (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
               (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL),
               (unsigned)heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL), (int)WiFi.RSSI(),
               last_ack ? (long)(now - last_ack) : -1L, racechronoBleConnections(), racechronoBleBacklog() ? 1 : 0,
               (unsigned long)en.sent, (unsigned long)en.failed, (unsigned long)(uint32_t)en.lastError, (unsigned)g_fast_hz,
               (unsigned long)(now / 1000));
    }
    return;
  }
  if (failing) {
    failing = false;
    LOG_WARN("wifidiag", "sends resumed after %lu refused in %lu ms, free_int=%u",
             (unsigned long)fails, (unsigned long)(now - fail_since_ms),
             (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
    fails = 0;
  }
}

// The head unit normally acks within ~70 ms. Once it goes quiet, stop pushing
// 50 frames/s into the radio: they only pile up in the driver's TX queue in
// internal RAM. 4 frames/s keep asking; the first ack restores the full rate.
bool ackQuiet(uint32_t now) {
  const uint32_t last = g_last_ack_ms;
  return last != 0 && (int32_t)(now - last) > (int32_t)kQuietMs;
}

void mmiLinkTickImpl() {
  static uint16_t seq = 0;
  static uint32_t sent = 0;
  static bool was_linked = false;
  static uint32_t last_gateway = 0;
  static uint32_t next_due_ms = 0;
  static uint32_t next_fast_ms = 0;
  static bool slowed = false;

  const uint32_t now = millis();
  // Answered again: send a full frame now and go back to 25 Hz.
  if (slowed && g_fast_gw != 0) {
    readIncoming(IPAddress((uint32_t)g_fast_gw));
    if (!ackQuiet(millis())) {
      slowed = false;
      next_due_ms = now;
    }
  }
  if ((int32_t)(now - next_due_ms) < 0) {
    const uint8_t hz = g_fast_hz;
    const uint32_t gw = g_fast_gw;
    // Drain acks every call (~10 ms) so the measured round trip is not
    // padded by up to one 40 ms send interval.
    if (gw != 0) {
      readIncoming(IPAddress(gw));
    }
    // Skip if the full frame is due within 4 ms: it carries the same values.
    if (hz == 0 || gw == 0 || slowed || ackQuiet(now) || testActive(now) || (int32_t)(now - next_fast_ms) < 0 ||
        (int32_t)(next_due_ms - now) <= 4) {
      return;
    }
    next_fast_ms = now + 1000 / hz;
    const IPAddress gateway(gw);
    uint8_t fbuf[12 + 6 * 4];
    const size_t flen = buildFastDatagram(fbuf, seq);
    bool ok = false;
    if (g_udp.beginPacket(gateway, g_port) == 1) {
      g_udp.write(fbuf, flen);
      ok = g_udp.endPacket() == 1;
    }
    noteSendResult(ok, now);
    portENTER_CRITICAL(&g_stats_mux);
    if (ok) {
      sent++;
      g_stats.fastSent++;
      g_sent_seq[seq % kRing] = seq;
      g_sent_ms[seq % kRing] = now;
      timingNoteSend(seq);
      g_stats.sent = sent;
    } else {
      g_stats.sendFail++;
    }
    portEXIT_CRITICAL(&g_stats_mux);
    if (ok) {
      seq++;
    }
    return;
  }

  const bool sta = (WiFi.status() == WL_CONNECTED);
  IPAddress gateway = sta ? WiFi.gatewayIP() : IPAddress(0, 0, 0, 0);
  if (sta && gateway == IPAddress(0, 0, 0, 0)) {
    // The MMI hotspot sends an empty DHCP router option when the car has no
    // internet, so there is no gateway. The MMI is the subnet's .1
    // (10.173.189.1 in the car): use (localIP & mask) | 1.
    const IPAddress ip = WiFi.localIP();
    const IPAddress mask = WiFi.subnetMask();
    if (ip != IPAddress(0, 0, 0, 0)) {
      gateway = IPAddress(ip[0] & mask[0], ip[1] & mask[1], ip[2] & mask[2], (ip[3] & mask[3]) | 1);
    }
  }
  if (sta && g_target_override != 0) {
    gateway = IPAddress(g_target_override);
  }

  if (!sta || gateway == IPAddress(0, 0, 0, 0)) {
    portENTER_CRITICAL(&g_stats_mux);
    g_stats.staConnected = false;
    g_stats.linked = false;
    g_stats.gateway = 0;
    portEXIT_CRITICAL(&g_stats_mux);
    g_fast_gw = 0;
    if (was_linked) {
      LOG_WARN("mmi", "link down (STA disconnected)");
      was_linked = false;
    }
    // The hotspot went away (MMI restart): start over with a fresh socket
    // once it is back rather than trusting one opened on the old link.
    closeSocket();
    last_gateway = 0;
    next_due_ms = now + kIdleIntervalMs;
    return;
  }

  // Before opening the socket: closing it afterwards (until v1.1.58) sent the
  // first probe from a throwaway socket, so its ack was lost and the link only
  // came back after a full port sweep (2-2.5 s more on every reconnect).
  if ((uint32_t)gateway != last_gateway) {
    last_gateway = (uint32_t)gateway;
    closeSocket();
    LOG_INFO("mmi", "STA gateway %s, probing udp %u-%u", gateway.toString().c_str(), (unsigned)kPortFirst,
             (unsigned)kPortLast);
#if OH_ENABLE_WEB
    // OpenHaldex's own AP is 192.168.4.1/24; a hotspot on the same subnet
    // cannot be reached reliably. (No AP in the one-board build.)
    if (gateway[0] == 192 && gateway[1] == 168 && gateway[2] == 4) {
      LOG_WARN("mmi", "STA gateway is on the AP subnet 192.168.4.x");
    }
#endif
  }

  if (!g_udp_open) {
    g_udp_open = g_udp.begin(0) == 1;  // any local port; acks come back to it
    g_udp_open_ms = now;
    if (!g_udp_open) {
      LOG_ERROR("mmi", "UDP socket open failed");
      next_due_ms = now + kProbeIntervalMs;
      return;
    }
  }

  readIncoming(gateway);

  uint8_t buf[12 + 6 * 32];  // 30 values at most today
  const size_t len = buildDatagram(buf, seq, sent);
  bool send_ok = false;
  if (g_udp.beginPacket(gateway, g_port) == 1) {
    g_udp.write(buf, len);
    if (g_udp.endPacket() == 1) {
      sent++;
      send_ok = true;
    } else {
      g_stats.sendFail++;
    }
  } else {
    g_stats.sendFail++;
  }
  noteSendResult(send_ok, now);

  portENTER_CRITICAL(&g_stats_mux);
  g_sent_seq[seq % kRing] = seq;
  g_sent_ms[seq % kRing] = now;
  if (send_ok) timingNoteSend(seq);
  g_stats.staConnected = true;
  g_stats.gateway = (uint32_t)gateway;
  g_stats.sent = sent;
  g_stats.port = g_port;
  // Signed: readIncoming() stamps acks with a later millis() than `now`, so
  // an ack from this very tick would otherwise wrap to ~49 days and never link.
  const bool linked = g_last_ack_ms != 0 && (int32_t)(now - g_last_ack_ms) < (int32_t)kLinkTimeoutMs;
  g_stats.linked = linked;
  portEXIT_CRITICAL(&g_stats_mux);
  // Probes repeat one seq: most land on ports nobody answers on, and
  // advancing would show up as "lost" on the head unit after every sweep.
  if (linked) {
    seq++;
  }
  g_fast_gw = linked ? (uint32_t)gateway : 0;
  if (g_fast_hz != 0) {
    next_fast_ms = now + 1000 / g_fast_hz;  // fast frames fill the gap after this one
  }

  static uint32_t last_catalog_ms = 0;
  static uint16_t last_catalog_version = 0;
  if (linked && (!was_linked || presetsCatalogVersion() != last_catalog_version ||
                 now - last_catalog_ms >= kCatalogRepeatMs)) {
    sendCatalog(gateway);
    last_catalog_ms = now;
    last_catalog_version = presetsCatalogVersion();
  }

  static uint32_t last_hu_query_ms = 0;
  if (linked && g_hu_wanted_ms != 0 && (int32_t)(now - g_hu_wanted_ms) < (int32_t)kHuWantedMs &&
      now - last_hu_query_ms >= kHuQueryIntervalMs) {
    sendHuQuery(gateway);
    last_hu_query_ms = now;
  }

  // Probing with no answer for a while on this socket: recycle it. Covers a
  // socket left stale by an MMI restart that the STA never noticed.
  if (!linked && (int32_t)(now - g_udp_open_ms) >= (int32_t)kSocketRecycleMs &&
      (g_last_ack_ms == 0 || (int32_t)(now - g_last_ack_ms) >= (int32_t)kSocketRecycleMs)) {
    LOG_INFO("mmi", "no answer for %u s, reopening socket", (unsigned)(kSocketRecycleMs / 1000));
    closeSocket();
  }

  const bool just_lost = was_linked && !linked;
  if (linked != was_linked) {
    if (linked) {
      LOG_INFO("mmi", "link up, head unit %s:%u answering", gateway.toString().c_str(), (unsigned)g_port);
    } else {
      LOG_WARN("mmi", "link lost, probing udp %u-%u again", (unsigned)kPortFirst, (unsigned)kPortLast);
      portENTER_CRITICAL(&g_stats_mux);
      g_stats.linkLost++;
      g_stats.lastLostMs = now ? now : 1;
      portEXIT_CRITICAL(&g_stats_mux);
    }
    was_linked = linked;
  }

  // Fixed cadence: step from the previous due time, but never queue a burst
  // after a stall.
  // Unlinked: the next probe goes to the next port in the range. On losing
  // the link, start again from the port that last answered.
  if (!linked) {
    g_port = just_lost ? g_good_port : nextPort(g_port);
  }
  const bool quiet = linked && ackQuiet(now);
  static uint32_t quiet_logged_ms = 0;
  if (quiet && !slowed && (quiet_logged_ms == 0 || now - quiet_logged_ms >= 10000)) {
    quiet_logged_ms = now;
    LOG_WARN("wifidiag", "no ack for %ld ms, slowing to 4/s: rssi=%d free_int=%u", (long)(now - g_last_ack_ms),
             (int)WiFi.RSSI(), (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
  }
  slowed = quiet;
  const uint32_t interval = !linked ? kProbeIntervalMs : quiet ? kQuietIntervalMs : kStreamIntervalMs;
  next_due_ms += interval;
  if ((int32_t)(now - next_due_ms) >= 0) {
    next_due_ms = now + interval;
  }
}

} // namespace

void mmiLinkGetStats(MmiLinkStats& out) {
  portENTER_CRITICAL(&g_stats_mux);
  out = g_stats;
  const uint32_t last = g_last_ack_ms;
  portEXIT_CRITICAL(&g_stats_mux);
  out.lastAckAgeMs = last == 0 ? 0 : millis() - last;
}

size_t mmiLinkHeadUnitStats(char* out, size_t cap, uint32_t& age_ms) {
  const uint32_t now = millis();
  g_hu_wanted_ms = now | 1;
  size_t n = 0;
  portENTER_CRITICAL(&g_hu_mux);
  if (g_hu_json_ms != 0 && g_hu_json_len < cap) {
    memcpy(out, g_hu_json, g_hu_json_len + 1);
    n = g_hu_json_len;
    age_ms = now - g_hu_json_ms;
  }
  portEXIT_CRITICAL(&g_hu_mux);
  return n;
}

void mmiLinkInit() {
  if (g_started) {
    return;
  }
  for (size_t i = 0; i < kRing; i++) {
    g_sent_seq[i] = 0xFFFF;
  }
  g_started = true;
  mmiLinkSetTarget(storageGetMmiTarget());
  mmiLinkSetFastHz(storageGetMmiFastHz());
  LOG_INFO("mmi", "MMI link ready, udp %u-%u to STA gateway", (unsigned)kPortFirst, (unsigned)kPortLast);
}

void mmiLinkTestPattern(uint16_t seconds) {
  if (seconds > 600) seconds = 600;
  g_test_until_ms = seconds == 0 ? 0 : (millis() + seconds * 1000UL) | 1;
  LOG_INFO("mmi", "test pattern %s", seconds ? "on" : "off");
}

uint32_t mmiLinkTestPatternRemainingMs() {
  const uint32_t now = millis();
  return testActive(now) ? g_test_until_ms - now : 0;
}

bool mmiLinkSetTarget(const String& ip) {
  if (ip.length() == 0) {
    g_target_override = 0;
    return true;
  }
  IPAddress addr;
  if (!addr.fromString(ip)) {
    return false;
  }
  g_target_override = (uint32_t)addr;
  LOG_WARN("mmi", "bench target override %s (not the STA gateway)", ip.c_str());
  return true;
}

void mmiLinkTimingTake(MmiTiming& out) {
  portENTER_CRITICAL(&g_stats_mux);
  out = g_timing;
  g_timing = {};
  portEXIT_CRITICAL(&g_stats_mux);
}

void mmiLinkStepTimingStart() {
  // TSF is 0 while not joined or before the first beacon.
  const int64_t tsf = WiFi.status() == WL_CONNECTED ? esp_wifi_get_tsf_time(WIFI_IF_STA) : 0;
  const int64_t now = esp_timer_get_time();
  portENTER_CRITICAL(&g_stats_mux);
  g_step = {};
  g_step.tsfValid = tsf > 0;
  g_tsf_offset_us = tsf - now;
  g_step_start_us = (uint32_t)now;
  g_step_on = true;
  portEXIT_CRITICAL(&g_stats_mux);
}

void mmiLinkStepTimingTake(MmiStepTiming& out) {
  portENTER_CRITICAL(&g_stats_mux);
  g_step_on = false;
  out = g_step;
  portEXIT_CRITICAL(&g_stats_mux);
}

uint16_t mmiLinkLastSeq() { return g_last_seq; }

void mmiLinkSetFastHz(uint8_t hz) {
  g_fast_hz = (hz == 50 || hz == 100) ? hz : 0;
  LOG_INFO("mmi", "fast frame %u Hz", (unsigned)g_fast_hz);
}

uint8_t mmiLinkGetFastHz() { return g_fast_hz; }

void mmiLinkTick() {
  if (g_started) {
    mmiLinkTickImpl();
  }
}
