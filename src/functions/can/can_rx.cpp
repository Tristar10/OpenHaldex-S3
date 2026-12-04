#include <cmath>
#include <cstdlib>
#include <cstring>
#include "functions/can/can.h"

#include "functions/config/pins.h"
#include "functions/config/config.h"
#include "functions/core/state.h"
#include "functions/core/calcs.h"
#include "functions/can/can_id.h"
#include "functions/canview/canview.h"
#include "functions/telemetry/racechrono_ble.h"
#include "functions/canview/vw_mqb_chassis_dbc.h"
#include "functions/canview/vw_pq_chassis_dbc.h"
#include "functions/can/can_state.h"
#include "functions/can/signal_seen.h"
#include "functions/core/launch.h"
#include "functions/power/power.h"
#include "functions/diag/uds.h"

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <esp_timer.h>

namespace {
portMUX_TYPE g_rpm_diag_mux = portMUX_INITIALIZER_UNLOCKED;
CanRpmDiag g_rpm_diag = {};
uint32_t g_rpm_last_us = 0;

void rpmDiagNote(uint32_t id, uint8_t bus, uint16_t value) {
  const uint32_t now_us = (uint32_t)esp_timer_get_time();
  portENTER_CRITICAL(&g_rpm_diag_mux);
  CanRpmDiag& d = g_rpm_diag;
  if (g_rpm_last_us != 0) {
    const uint32_t dt = now_us - g_rpm_last_us;
    if (d.dtN == 0 || dt < d.dtMinUs) d.dtMinUs = dt;
    if (dt > d.dtMaxUs) d.dtMaxUs = dt;
    d.dtSumUs += dt;
    d.dtN++;
    if (dt > 50000) d.gaps50++;
  }
  g_rpm_last_us = now_us;
  d.frames++;
  if (value != d.value) d.changes++;
  d.value = value;
  d.id = id;
  d.bus = bus;
  portEXIT_CRITICAL(&g_rpm_diag_mux);
}
CanIdWatch g_watch[2][2] = {};
uint32_t g_watch_last_us[2][2] = {};

inline void idWatchNote(uint32_t id, uint8_t bus) {
  int k = id == 0x0A8 ? 0 : (id == 0x187 ? 1 : -1);
  if (k < 0) return;
  const uint32_t now_us = (uint32_t)esp_timer_get_time();
  portENTER_CRITICAL(&g_rpm_diag_mux);
  CanIdWatch& w = g_watch[k][bus];
  if (g_watch_last_us[k][bus] != 0) {
    const uint32_t dt = now_us - g_watch_last_us[k][bus];
    if (dt > w.dtMaxUs) w.dtMaxUs = dt;
  }
  g_watch_last_us[k][bus] = now_us;
  w.frames++;
  portEXIT_CRITICAL(&g_rpm_diag_mux);
}
}  // namespace

void canIdWatchTake(CanIdWatch out[2][2]) {
  portENTER_CRITICAL(&g_rpm_diag_mux);
  memcpy(out, g_watch, sizeof(g_watch));
  memset(g_watch, 0, sizeof(g_watch));
  portEXIT_CRITICAL(&g_rpm_diag_mux);
}

void canRpmDiagTake(CanRpmDiag& out) {
  portENTER_CRITICAL(&g_rpm_diag_mux);
  out = g_rpm_diag;
  const uint16_t v = g_rpm_diag.value;
  const uint32_t id = g_rpm_diag.id;
  const uint8_t bus = g_rpm_diag.bus;
  g_rpm_diag = {};
  g_rpm_diag.value = v;
  g_rpm_diag.id = id;
  g_rpm_diag.bus = bus;
  portEXIT_CRITICAL(&g_rpm_diag_mux);
}

// Frame equality helper used to mark generated (mutated) traffic for CAN View.
static bool can_messages_equal(const twai_message_t& a, const twai_message_t& b) {
  if (a.identifier != b.identifier)
    return false;
  if (a.extd != b.extd)
    return false;
  if (a.rtr != b.rtr)
    return false;
  if (a.data_length_code != b.data_length_code)
    return false;
  for (uint8_t i = 0; i < a.data_length_code && i < 8; i++) {
    if (a.data[i] != b.data[i])
      return false;
  }
  return true;
}

enum mapped_bus_t { MAPPED_BUS_UNKNOWN = 0, MAPPED_BUS_ANY, MAPPED_BUS_CHASSIS, MAPPED_BUS_HALDEX };

struct mapped_signal_binding_t {
  String source_key;
  mapped_bus_t bus = MAPPED_BUS_UNKNOWN;
  uint32_t frame_id = 0;
  const dbc_signal_t* signal = nullptr;
  uint8_t generation = 0;
  bool ready = false;
};

static volatile uint32_t mapped_speed_tick_ms = 0;
static volatile uint32_t mapped_throttle_tick_ms = 0;
static volatile uint32_t mapped_rpm_tick_ms = 0;
static const uint32_t k_mapped_input_timeout_ms = 1000;
static mapped_signal_binding_t mode_trigger_binding = {};
static mode_trigger_config_t mode_trigger_config = {};
static bool mode_trigger_prev_seen = false;
static float mode_trigger_prev_value = 0.0f;
static bool mode_trigger_change_latched = false;

static String normalize_mapping_token(const String& input) {
  String out = input;
  out.trim();
  out.toLowerCase();
  return out;
}

static String normalize_signal_name(const char* name) {
  String out = String(name ? name : "");
  out.replace("_", " ");
  out.trim();
  out.toLowerCase();
  return out;
}

static String normalize_signal_unit(const char* unit) {
  String out = String(unit ? unit : "");
  out.trim();
  out.toLowerCase();
  return out;
}

static bool split_mapping_key(const String& key, String& bus, String& frame, String& signal, String& unit) {
  int p1 = key.indexOf('|');
  int p2 = (p1 >= 0) ? key.indexOf('|', p1 + 1) : -1;
  int p3 = (p2 >= 0) ? key.indexOf('|', p2 + 1) : -1;
  if (p1 < 0 || p2 < 0 || p3 < 0) {
    return false;
  }
  bus = key.substring(0, p1);
  frame = key.substring(p1 + 1, p2);
  signal = key.substring(p2 + 1, p3);
  unit = key.substring(p3 + 1);
  bus = normalize_mapping_token(bus);
  frame = normalize_mapping_token(frame);
  signal = normalize_mapping_token(signal);
  unit = normalize_mapping_token(unit);
  return true;
}

static mapped_bus_t parse_mapping_bus(const String& bus) {
  if (bus == "all" || bus.length() == 0) {
    return MAPPED_BUS_ANY;
  }
  if (bus == "chassis" || bus == "chs") {
    return MAPPED_BUS_CHASSIS;
  }
  if (bus == "haldex" || bus == "hdx") {
    return MAPPED_BUS_HALDEX;
  }
  return MAPPED_BUS_UNKNOWN;
}

static bool parse_mapping_frame_id(const String& frame, uint32_t& out_id) {
  if (frame.length() == 0) {
    return false;
  }
  char* endptr = nullptr;
  const unsigned long parsed = strtoul(frame.c_str(), &endptr, 0);
  if (endptr == frame.c_str() || *endptr != '\0') {
    return false;
  }
  out_id = (uint32_t)parsed;
  return true;
}

static const dbc_signal_t* active_chassis_signals() {
  return (haldexGeneration == 5) ? k_vw_mqb_chassis_signals : k_vw_pq_chassis_signals;
}

static uint16_t active_chassis_signal_count() {
  return (haldexGeneration == 5) ? k_vw_mqb_chassis_signal_count : k_vw_pq_chassis_signal_count;
}

static const dbc_signal_t* find_dbc_signal(uint32_t id, const String& signal_name, const String& signal_unit) {
  const dbc_signal_t* name_match = nullptr;
  const dbc_signal_t* active_signals = active_chassis_signals();
  const uint16_t signal_count = active_chassis_signal_count();
  for (uint16_t i = 0; i < signal_count; i++) {
    const dbc_signal_t* sig = &active_signals[i];
    if (sig->id != id) {
      continue;
    }
    if (normalize_signal_name(sig->name) != signal_name) {
      continue;
    }
    if (normalize_signal_unit(sig->unit) == signal_unit) {
      return sig;
    }
    if (!name_match) {
      name_match = sig;
    }
  }
  return name_match;
}

static const dbc_signal_t* find_mux_signal(uint32_t id) {
  const dbc_signal_t* active_signals = active_chassis_signals();
  const uint16_t signal_count = active_chassis_signal_count();
  for (uint16_t i = 0; i < signal_count; i++) {
    const dbc_signal_t* sig = &active_signals[i];
    if (sig->id == id && sig->mux == -2) {
      return sig;
    }
  }
  return nullptr;
}

static bool frame_mux_matches(const dbc_signal_t* signal, const twai_message_t& frame) {
  if (!signal || signal->mux < 0) {
    return true;
  }
  const dbc_signal_t* mux_sig = find_mux_signal(signal->id);
  if (!mux_sig) {
    return false;
  }
  const uint64_t raw = dbc_extract_raw(frame.data, mux_sig->start_bit, mux_sig->length, mux_sig->is_little_endian);
  return ((int)raw) == signal->mux;
}

static bool mapping_bus_matches(mapped_bus_t bus, uint8_t bus_index) {
  if (bus == MAPPED_BUS_ANY) {
    return true;
  }
  if (bus == MAPPED_BUS_CHASSIS) {
    return bus_index == 0;
  }
  if (bus == MAPPED_BUS_HALDEX) {
    return bus_index != 0;
  }
  return false;
}

static void refresh_binding(mapped_signal_binding_t& binding, const String& source_key_raw) {
  const String source_key = normalize_mapping_token(source_key_raw);
  if (binding.source_key == source_key && binding.generation == haldexGeneration) {
    return;
  }

  binding.source_key = source_key;
  binding.bus = MAPPED_BUS_UNKNOWN;
  binding.frame_id = 0;
  binding.signal = nullptr;
  binding.generation = haldexGeneration;
  binding.ready = false;

  if (source_key.length() == 0) {
    return;
  }

  String bus;
  String frame;
  String signal;
  String unit;
  if (!split_mapping_key(source_key, bus, frame, signal, unit)) {
    return;
  }

  binding.bus = parse_mapping_bus(bus);
  if (binding.bus == MAPPED_BUS_UNKNOWN) {
    return;
  }

  if (!parse_mapping_frame_id(frame, binding.frame_id)) {
    return;
  }

  binding.signal = find_dbc_signal(binding.frame_id, signal, unit);
  binding.ready = binding.signal != nullptr;
}

static bool apply_binding_from_frame(const mapped_signal_binding_t& binding, const twai_message_t& frame,
                                     uint8_t bus_index, float& out_value) {
  if (!binding.ready || !binding.signal) {
    return false;
  }
  if (!mapping_bus_matches(binding.bus, bus_index)) {
    return false;
  }
  if ((frame.identifier & 0x1FFFFFFF) != (binding.frame_id & 0x1FFFFFFF)) {
    return false;
  }
  if (!frame_mux_matches(binding.signal, frame)) {
    return false;
  }
  const float value = dbc_decode_signal(binding.signal, frame.data);
  if (!std::isfinite(value)) {
    return false;
  }
  out_value = value;
  return true;
}

static uint8_t map_haldex_engagement_percent(uint16_t raw, uint16_t raw_min, uint16_t raw_max) {
  if (raw_max <= raw_min) {
    return 0;
  }
  const long mapped = map((long)raw, (long)raw_min, (long)raw_max, 0L, 100L);
  return (uint8_t)constrain(mapped, 0L, 100L);
}

static bool trigger_values_equal(float left, float right) {
  return std::fabs(left - right) <= 0.001f;
}

static bool mode_trigger_configs_equal(const mode_trigger_config_t& left, const mode_trigger_config_t& right) {
  return left.enabled == right.enabled && left.signal == right.signal && left.op == right.op &&
         trigger_values_equal(left.value, right.value) && left.mode == right.mode &&
         left.broadcastOpenHaldexOverCAN == right.broadcastOpenHaldexOverCAN;
}

static bool evaluate_mode_trigger_condition(float value) {
  switch (mode_trigger_config.op) {
  case MODE_TRIGGER_GT:
    return value > mode_trigger_config.value;
  case MODE_TRIGGER_GTE:
    return value >= mode_trigger_config.value;
  case MODE_TRIGGER_LT:
    return value < mode_trigger_config.value;
  case MODE_TRIGGER_LTE:
    return value <= mode_trigger_config.value;
  case MODE_TRIGGER_EQ:
    return trigger_values_equal(value, mode_trigger_config.value);
  case MODE_TRIGGER_NEQ:
    return !trigger_values_equal(value, mode_trigger_config.value);
  case MODE_TRIGGER_CHANGE: {
    const bool target_now = trigger_values_equal(value, mode_trigger_config.value);
    const bool target_before =
      mode_trigger_prev_seen && trigger_values_equal(mode_trigger_prev_value, mode_trigger_config.value);
    if (target_now && !target_before) {
      mode_trigger_change_latched = true;
    } else if (!target_now) {
      mode_trigger_change_latched = false;
    }
    return mode_trigger_change_latched;
  }
  default:
    break;
  }
  return false;
}

static void refresh_mode_trigger_binding() {
  mode_trigger_config_t next_config = {};
  if (!modeTriggerConfigGet(next_config, 0)) {
    return;
  }

  if (!mode_trigger_configs_equal(mode_trigger_config, next_config)) {
    mode_trigger_prev_seen = false;
    mode_trigger_prev_value = 0.0f;
    mode_trigger_change_latched = false;
    modeTriggerRuntimeReset();
  }

  mode_trigger_config = next_config;
  refresh_binding(mode_trigger_binding, mode_trigger_config.signal);

  if (!mode_trigger_config.enabled || mode_trigger_config.signal.length() == 0 || !mode_trigger_binding.ready) {
    modeTriggerRuntimeReset();
  }
}

static void apply_mode_trigger_from_frame(const twai_message_t& frame, uint8_t bus_index, uint32_t now_ms) {
  if (!mode_trigger_config.enabled || !mode_trigger_binding.ready) {
    return;
  }

  float trigger_value = 0.0f;
  if (!apply_binding_from_frame(mode_trigger_binding, frame, bus_index, trigger_value)) {
    return;
  }

  const bool trigger_active = evaluate_mode_trigger_condition(trigger_value);
  modeTriggerRuntimeUpdate(trigger_active, trigger_value, now_ms);
  mode_trigger_prev_value = trigger_value;
  mode_trigger_prev_seen = true;
}

// Chassis-side receive loop:
// - caches incoming chassis traffic for CAN View
// - updates core telemetry (throttle/rpm/speed)
// - mutates pass-through frames when controller is enabled
// - forwards toward Haldex bus
void parseCAN_chs(void* arg) {
  static uint32_t last_abs_speed_ms = 0;
  static bool abs_speed_valid = false;
  static const uint32_t k_abs_speed_timeout_ms = 500;
  static const uint16_t k_rx_burst_yield_frames = 64;
  static mapped_signal_binding_t mapped_speed_binding = {};
  static mapped_signal_binding_t mapped_throttle_binding = {};
  static mapped_signal_binding_t mapped_rpm_binding = {};
  static String mapped_speed_source = "";
  static String mapped_throttle_source = "";
  static String mapped_rpm_source = "";

  while (1) {
#if detailedDebugStack
    stackCHS = uxTaskGetStackHighWaterMark(NULL);
#endif
    (void)mappedInputSignalsGet(mapped_speed_source, mapped_throttle_source, mapped_rpm_source, 0);
    refresh_binding(mapped_speed_binding, mapped_speed_source);
    refresh_binding(mapped_throttle_binding, mapped_throttle_source);
    refresh_binding(mapped_rpm_binding, mapped_rpm_source);
    refresh_mode_trigger_binding();

    uint16_t burst_frames = 0;
    while (chassis_can_receive(rx_msg_chs())) {
      // Offer the original chassis frame to a non-blocking telemetry queue before
      // any Haldex control mutation. Queue saturation drops telemetry only.
      racechronoBleSubmitChassisFrame(rx_msg_chs());
      lastCANChassisTick = millis();
      const uint32_t now_ms = millis();
      powerTrackChassisFrame(rx_msg_chs(), now_ms);
      canviewCacheFrame(rx_msg_chs(), 0);
      idWatchNote(rx_msg_chs().identifier, 0);
      signalSeenTrack(rx_msg_chs().identifier, 0, now_ms);
      apply_mode_trigger_from_frame(rx_msg_chs(), 0, now_ms);

      float mapped_value = 0.0f;
      if (apply_binding_from_frame(mapped_throttle_binding, rx_msg_chs(), 0, mapped_value)) {
        if (mapped_value < 0.0f) {
          mapped_value = 0.0f;
        }
        received_pedal_value = mapped_value;
        vehicle_state.throttle = received_pedal_value;
        mapped_throttle_tick_ms = now_ms;
      }
      if (apply_binding_from_frame(mapped_rpm_binding, rx_msg_chs(), 0, mapped_value)) {
        if (mapped_value < 0.0f) {
          mapped_value = 0.0f;
        }
        received_vehicle_rpm = (uint16_t)lroundf(mapped_value);
        mapped_rpm_tick_ms = now_ms;
        rpmDiagNote(rx_msg_chs().identifier, 0, received_vehicle_rpm);
      }
      if (apply_binding_from_frame(mapped_speed_binding, rx_msg_chs(), 0, mapped_value)) {
        if (mapped_value < 0.0f) {
          mapped_value = 0.0f;
        }
        received_vehicle_speed = (uint16_t)lroundf(mapped_value);
        vehicle_state.speed = received_vehicle_speed;
        mapped_speed_tick_ms = now_ms;
      }

      const bool speed_mapped_recent =
        (mapped_speed_source.length() > 0) && ((now_ms - (uint32_t)mapped_speed_tick_ms) <= k_mapped_input_timeout_ms);
      const bool throttle_mapped_recent = (mapped_throttle_source.length() > 0) &&
                                          ((now_ms - (uint32_t)mapped_throttle_tick_ms) <= k_mapped_input_timeout_ms);
      const bool rpm_mapped_recent =
        (mapped_rpm_source.length() > 0) && ((now_ms - (uint32_t)mapped_rpm_tick_ms) <= k_mapped_input_timeout_ms);

      tx_msg_hdx().identifier = rx_msg_chs().identifier;

      if (isStandalone) {
        switch (rx_msg_chs().identifier) {
        case diagnostics_1_ID:
        case diagnostics_2_ID:
        case diagnostics_3_ID:
        case diagnostics_4_ID:
        case diagnostics_5_ID:
          // Standalone mode keeps diagnostic gateway traffic alive across buses.
          tx_msg_hdx() = rx_msg_chs();
          tx_msg_hdx().extd = rx_msg_chs().extd;
          tx_msg_hdx().rtr = rx_msg_chs().rtr;
          tx_msg_hdx().data_length_code = rx_msg_chs().data_length_code;
          haldex_can_send(tx_msg_hdx(), (10 / portTICK_PERIOD_MS), false);
          break;
        }
      }

      if (!isStandalone) {
        switch (rx_msg_chs().identifier) {
        case MOTOR1_ID:
          if (!throttle_mapped_recent) {
            received_pedal_value = rx_msg_chs().data[5] * 0.4f;
            vehicle_state.throttle = received_pedal_value;
          }
          if (!rpm_mapped_recent) {
            received_vehicle_rpm = ((rx_msg_chs().data[3] << 8) | rx_msg_chs().data[2]) * 0.25f;
            rpmDiagNote(rx_msg_chs().identifier, 0, received_vehicle_rpm);
          }
          break;

        case BRAKES1_ID: {
          // ABS aggregate vehicle speed (BR1_Wheel_Speed_kmh, 0.01 km/h units).
          if (!speed_mapped_recent) {
            uint64_t raw = dbc_extract_raw(rx_msg_chs().data, 17, 15, 1);
            received_vehicle_speed = (uint16_t)((raw + 50) / 100);
            vehicle_state.speed = received_vehicle_speed;
            last_abs_speed_ms = millis();
            abs_speed_valid = true;
          }
          break;
        }

        case MOTOR2_ID:
          // Fallback only when ABS speed is missing/stale.
          if (!speed_mapped_recent && (!abs_speed_valid || (millis() - last_abs_speed_ms) > k_abs_speed_timeout_ms)) {
            received_vehicle_speed = rx_msg_chs().data[3] * 128 / 100;
            vehicle_state.speed = received_vehicle_speed;
          }
          break;

        case MOTOR_04:
          if (haldexGeneration == 5) {
            const uint16_t mo_ladedruck_raw =
              (uint16_t)(((uint16_t)rx_msg_chs().data[5] << 1) | (rx_msg_chs().data[4] >> 7)) & 0x01FF;
            const int32_t boost_mbar = (int32_t)(mo_ladedruck_raw * 10.0f + 0.5f) - 1000;
            received_vehicle_boost = (boost_mbar > 0) ? (uint16_t)boost_mbar : 0;
            // Raw 0 (engine off / no reading) is not 0 bar absolute.
            received_vehicle_boost_valid = mo_ladedruck_raw != 0;

            // MO_Istgang: byte1 low nibble. MO_Oeldruck: byte2, scale 0.04 Bar.
            // Raw >= 248 is the "no reading" value: the TT's EA888 sends a
            // constant 248 (9.92 bar) engine off and at idle. -1 = invalid.
            // On S tronic cars (8S TT) MO_Istgang is always 0; GETRIEBE_11
            // carries the real gear, so only fall back to MO_Istgang without it.
            if (last_getriebe11_ms == 0 || (millis() - last_getriebe11_ms) > 1000) {
              received_gear_number = rx_msg_chs().data[1] & 0x0F;
            }
            const uint8_t oil_raw = rx_msg_chs().data[2];
            received_oil_pressure_decibar = (oil_raw >= 248) ? -1 : (int16_t)lroundf(oil_raw * 0.04f * 10.0f);
          }
          break;

        case MOTOR_20:
          if (haldexGeneration == 5 && !throttle_mapped_recent) {
            received_pedal_value = ((rx_msg_chs().data[1] >> 4) | ((rx_msg_chs().data[2] & 0x0F) << 4)) * 0.4f;
            vehicle_state.throttle = received_pedal_value;
          }
          break;

        case ESP_19:
          // Wheel speeds are always decoded. Only the vehicle-speed override
          // below yields to a mapped speed input: previously the whole case was
          // skipped when speed was mapped (the Gen 5 default), which left all
          // four wheel speeds stuck at 0 in telemetry.
          if (haldexGeneration == 5) {
            const uint16_t wheel_speed_hl_raw = (uint16_t)((rx_msg_chs().data[1] << 8) | rx_msg_chs().data[0]);
            const uint16_t wheel_speed_hr_raw = (uint16_t)((rx_msg_chs().data[3] << 8) | rx_msg_chs().data[2]);
            const uint16_t wheel_speed_vl_raw = (uint16_t)((rx_msg_chs().data[5] << 8) | rx_msg_chs().data[4]);
            const uint16_t wheel_speed_vr_raw = (uint16_t)((rx_msg_chs().data[7] << 8) | rx_msg_chs().data[6]);
            const float average_wheel_speed =
              (wheel_speed_hl_raw + wheel_speed_hr_raw + wheel_speed_vl_raw + wheel_speed_vr_raw) * (0.0075f / 4.0f);

            // vl/vr = vorne (front) left/right, hl/hr = hinten (rear) left/right.
            received_wheel_speed_fl = (uint16_t)(wheel_speed_vl_raw * 0.0075f + 0.5f);
            received_wheel_speed_fr = (uint16_t)(wheel_speed_vr_raw * 0.0075f + 0.5f);
            received_wheel_speed_rl = (uint16_t)(wheel_speed_hl_raw * 0.0075f + 0.5f);
            received_wheel_speed_rr = (uint16_t)(wheel_speed_hr_raw * 0.0075f + 0.5f);
            // 0.0075 km/h per bit = 0.75 centi-km/h per bit.
            received_wheel_speed_centi[0] = (uint16_t)min(65535UL, (wheel_speed_vl_raw * 3UL + 2) / 4);
            received_wheel_speed_centi[1] = (uint16_t)min(65535UL, (wheel_speed_vr_raw * 3UL + 2) / 4);
            received_wheel_speed_centi[2] = (uint16_t)min(65535UL, (wheel_speed_hl_raw * 3UL + 2) / 4);
            received_wheel_speed_centi[3] = (uint16_t)min(65535UL, (wheel_speed_hr_raw * 3UL + 2) / 4);
            launchTrack(((uint32_t)received_wheel_speed_centi[0] + received_wheel_speed_centi[1] +
                         received_wheel_speed_centi[2] + received_wheel_speed_centi[3]) / 4,
                        now_ms);

            if (!speed_mapped_recent) {
              received_vehicle_speed = (uint16_t)(average_wheel_speed + 0.5f);
              vehicle_state.speed = received_vehicle_speed;
              last_abs_speed_ms = millis();
              abs_speed_valid = true;
            }
          }
          break;

        case ESP_21:
          if (haldexGeneration == 5) {
            // ABS_Bremsung bit56, EDS_Eingriff bit60, ESP_Eingriff bit61 - all in byte7.
            // EDS (electronic differential lock) is the braking intervention XDS is built
            // on; this bus has no signal distinctly labeled "XDS".
            received_abs_active = (rx_msg_chs().data[7] >> 0) & 0x01;
            received_eds_active = (rx_msg_chs().data[7] >> 4) & 0x01;
            received_esp_active = (rx_msg_chs().data[7] >> 5) & 0x01;
          }
          if (haldexGeneration == 5 && !speed_mapped_recent &&
              (!abs_speed_valid || (millis() - last_abs_speed_ms) > k_abs_speed_timeout_ms)) {
            received_vehicle_speed = (uint16_t)((((rx_msg_chs().data[5] << 8) | rx_msg_chs().data[4]) * 0.01f) + 0.5f);
            vehicle_state.speed = received_vehicle_speed;
            last_abs_speed_ms = millis();
            abs_speed_valid = true;
          }
          break;

        case LWI_01:
          // LWI_Lenkradwinkel: bit16 len13 LE magnitude, sign bit29. Stored as
          // tenths of a degree to keep one decimal of precision as an integer.
          if (haldexGeneration == 5) {
            const uint16_t raw = (uint16_t)(rx_msg_chs().data[2] | ((rx_msg_chs().data[3] & 0x1F) << 8));
            const bool negative = (rx_msg_chs().data[3] >> 5) & 0x01;
            // Convention: RIGHT = positive, LEFT = negative. The raw VZ bit
            // mapping gave left-positive on the car, so it is flipped here.
            const float angle_deg = negative ? (raw * 0.1f) : -(raw * 0.1f);
            received_steering_angle_decidegrees = (int16_t)lroundf(angle_deg * 10.0f);
          }
          break;

        case ESP_05:
          // ESP_Bremsdruck: bit16 len10 LE, scale 0.3 Bar, offset -30 Bar.
          if (haldexGeneration == 5) {
            const uint16_t raw = (uint16_t)(rx_msg_chs().data[2] | ((rx_msg_chs().data[3] & 0x03) << 8));
            const float pressure_bar = raw * 0.3f - 30.0f;
            received_brake_pressure_decibar = (int16_t)lroundf(pressure_bar * 10.0f);
          }
          break;

        case MOTOR_07:
          // MO_Ansaugluft_Temp: byte1, scale 0.75, offset -48degC. MO_Oel_Temp:
          // byte2, scale 1, offset -60degC. MO_Kuehlmittel_Temp: byte3, scale
          // 0.75, offset -48degC.
          if (haldexGeneration == 5) {
            received_intake_air_temp_c = (int16_t)lroundf(rx_msg_chs().data[1] * 0.75f - 48.0f);
            received_oil_temp_c = (int16_t)rx_msg_chs().data[2] - 60;
            received_coolant_temp_c = (int16_t)lroundf(rx_msg_chs().data[3] * 0.75f - 48.0f);
          }
          break;

        case GETRIEBE_12:
          // GE_Aufnahmemoment: bit48 len10 LE, scale 1, offset -509 Nm. DSG only.
          if (haldexGeneration == 5) {
            const uint16_t raw = (uint16_t)(rx_msg_chs().data[6] | ((rx_msg_chs().data[7] & 0x03) << 8));
            received_engine_torque_nm = (int16_t)raw - 509;
          }
          break;

        case GETRIEBE_11:
          // GE_Fahrstufe: start bit 42, 4 bits (5 P, 6 R, 7 N, 8 D, 9 S, 0 between).
          // GE_Zielgang: start bit 60, 4 bits (0 P/N, 1-7, 8 R). Verified on the
          // 8S TT powertrain bus; only used if the gateway routes it to us.
          if (haldexGeneration == 5) {
            received_gear_selector = (rx_msg_chs().data[5] >> 2) & 0x0F;
            received_gear_number = rx_msg_chs().data[7] >> 4;
            last_getriebe11_ms = millis() | 1;
          }
          break;

        case GETRIEBE_14:
          // GE_Sumpftemperatur: byte7, scale 1, offset -58degC.
          if (haldexGeneration == 5) {
            received_trans_temp_c = (int16_t)rx_msg_chs().data[7] - 58;
            // GE_LaunchControl: bit51 = byte6 bit3 (DSG launch control active).
            received_dsg_launch_active = (rx_msg_chs().data[6] >> 3) & 0x01;
          }
          break;

        case GATEWAY_72:
          // BCM1_Rueckfahrlicht_Schalter (reverse light switch): bit25 = byte3 bit1.
          if (haldexGeneration == 5) {
            received_reverse_active = (rx_msg_chs().data[3] >> 1) & 0x01;
          }
          break;

        case OPENHALDEX_EXTERNAL_CONTROL_ID:
          // External mode messages are intentionally ignored for mode selection.
          // Main UI/API configuration is authoritative.
          break;
        }

        bool generatedFrame = false;
        twai_message_t original = rx_msg_chs();

        // STOCK: bridge unchanged. MAP: mutate known control frames for selected generation.
        if (openhaldexEffectiveMode() != MODE_STOCK) {
          if (haldexGeneration == 1 || haldexGeneration == 2 || haldexGeneration == 4 || haldexGeneration == 5) {
            getLockData(rx_msg_chs());
            generatedFrame = !can_messages_equal(original, rx_msg_chs());
          }
        } else {
          lock_target = 0;
        }

        tx_msg_hdx() = rx_msg_chs();
        tx_msg_hdx().extd = rx_msg_chs().extd;
        tx_msg_hdx().rtr = rx_msg_chs().rtr;
        tx_msg_hdx().data_length_code = rx_msg_chs().data_length_code;
        haldex_can_send(tx_msg_hdx(), (10 / portTICK_PERIOD_MS), generatedFrame);
      }

      if (++burst_frames >= k_rx_burst_yield_frames) {
        burst_frames = 0;
        taskYIELD();
      }
    }

    vTaskDelay(1);
  }
}

// Haldex-side receive loop:
// - caches incoming Haldex traffic for CAN View
// - derives telemetry/status flags used by diagnostics UI
// - optionally rebroadcasts Haldex frames onto chassis bus
void parseCAN_hdx(void* arg) {
  static const uint16_t k_rx_burst_yield_frames = 64;
  static mapped_signal_binding_t mapped_speed_binding = {};
  static mapped_signal_binding_t mapped_throttle_binding = {};
  static mapped_signal_binding_t mapped_rpm_binding = {};
  static String mapped_speed_source = "";
  static String mapped_throttle_source = "";
  static String mapped_rpm_source = "";

  while (1) {
#if detailedDebugStack
    stackHDX = uxTaskGetStackHighWaterMark(NULL);
#endif
    (void)mappedInputSignalsGet(mapped_speed_source, mapped_throttle_source, mapped_rpm_source, 0);
    refresh_binding(mapped_speed_binding, mapped_speed_source);
    refresh_binding(mapped_throttle_binding, mapped_throttle_source);
    refresh_binding(mapped_rpm_binding, mapped_rpm_source);
    refresh_mode_trigger_binding();

    uint16_t burst_frames = 0;
    while (haldex_can_receive(rx_msg_hdx())) {
      lastCANHaldexTick = millis();
      const bool suppress_internal_diag = diagUdsObserveHaldexFrame(rx_msg_hdx());
      canviewCacheFrame(rx_msg_hdx(), 1);
      idWatchNote(rx_msg_hdx().identifier, 1);
      const uint32_t now_ms = millis();
      signalSeenTrack(rx_msg_hdx().identifier, 1, now_ms);
      apply_mode_trigger_from_frame(rx_msg_hdx(), 1, now_ms);

      float mapped_value = 0.0f;
      if (apply_binding_from_frame(mapped_throttle_binding, rx_msg_hdx(), 1, mapped_value)) {
        if (mapped_value < 0.0f) {
          mapped_value = 0.0f;
        }
        received_pedal_value = mapped_value;
        vehicle_state.throttle = received_pedal_value;
        mapped_throttle_tick_ms = now_ms;
      }
      if (apply_binding_from_frame(mapped_rpm_binding, rx_msg_hdx(), 1, mapped_value)) {
        if (mapped_value < 0.0f) {
          mapped_value = 0.0f;
        }
        received_vehicle_rpm = (uint16_t)lroundf(mapped_value);
        mapped_rpm_tick_ms = now_ms;
        rpmDiagNote(rx_msg_hdx().identifier, 1, received_vehicle_rpm);
      }
      if (apply_binding_from_frame(mapped_speed_binding, rx_msg_hdx(), 1, mapped_value)) {
        if (mapped_value < 0.0f) {
          mapped_value = 0.0f;
        }
        received_vehicle_speed = (uint16_t)lroundf(mapped_value);
        vehicle_state.speed = received_vehicle_speed;
        mapped_speed_tick_ms = now_ms;
      }

      // Engagement extraction is generation-specific and follows legacy OpenHaldex behavior.
      if (haldexGeneration == 5) {
        if (rx_msg_hdx().identifier == HALDEX_ID_GEN5) {
          received_haldex_engagement_raw = rx_msg_hdx().data[2];
          received_haldex_engagement = map_haldex_engagement_percent(received_haldex_engagement_raw, 0, 250);
          received_haldex_state = rx_msg_hdx().data[3];
        }
      } else {
        if (haldexGeneration == 1) {
          received_haldex_engagement_raw = rx_msg_hdx().data[1];
          received_haldex_engagement = map_haldex_engagement_percent(received_haldex_engagement_raw, 128, 198);
        }

        if (haldexGeneration == 2) {
          received_haldex_engagement_raw = rx_msg_hdx().data[1] + rx_msg_hdx().data[4];
          received_haldex_engagement = map_haldex_engagement_percent(received_haldex_engagement_raw, 128, 255);
        }

        if (haldexGeneration == 4) {
          received_haldex_engagement_raw = rx_msg_hdx().data[1];
          received_haldex_engagement = map_haldex_engagement_percent(received_haldex_engagement_raw, 128, 255);
        }
        received_haldex_state = rx_msg_hdx().data[0];
      }
      awd_state.actual = received_haldex_engagement;

      received_report_clutch1 = (received_haldex_state & (1 << 0));
      received_temp_protection = (received_haldex_state & (1 << 1));
      received_report_clutch2 = (received_haldex_state & (1 << 2));
      received_coupling_open = (received_haldex_state & (1 << 3));
      received_speed_limit = (received_haldex_state & (1 << 6));

      // Forward Haldex traffic onto chassis CAN (bridge behavior).
      if (openhaldexEffectiveBroadcastOpenHaldexOverCAN() && !suppress_internal_diag) {
        chassis_can_send(rx_msg_hdx(), (10 / portTICK_PERIOD_MS));
      }

      if (++burst_frames >= k_rx_burst_yield_frames) {
        burst_frames = 0;
        taskYIELD();
      }
    }

    vTaskDelay(1);
  }
}
