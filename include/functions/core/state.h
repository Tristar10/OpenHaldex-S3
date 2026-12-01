#pragma once

#include "functions/core/state_model.h"

#include <Arduino.h>

enum openhaldex_mode_t {
  MODE_STOCK,
  MODE_FWD,
  MODE_5050,
  MODE_6040,
  MODE_7030,
  MODE_8020,
  MODE_9010,
  MODE_SPEED,
  MODE_THROTTLE,
  MODE_MAP,
  MODE_RPM,
  MODE_MANUAL, // fixed lock at manualLockPct (set from the MMI); not restored at boot
  openhaldex_mode_t_MAX,
  MODE_CUSTOM = MODE_SPEED, // legacy alias
  MODE_7525 = MODE_7030     // legacy alias
};

enum mode_trigger_operator_t {
  MODE_TRIGGER_GT,
  MODE_TRIGGER_GTE,
  MODE_TRIGGER_LT,
  MODE_TRIGGER_LTE,
  MODE_TRIGGER_EQ,
  MODE_TRIGGER_NEQ,
  MODE_TRIGGER_CHANGE,
  mode_trigger_operator_t_MAX
};

struct mode_trigger_config_t {
  bool enabled;
  String signal;
  mode_trigger_operator_t op;
  float value;
  openhaldex_mode_t mode;
  bool broadcastOpenHaldexOverCAN;
};

struct mode_trigger_runtime_t {
  bool active;
  bool seen;
  float lastValue;
  uint32_t lastSeenMs;
  uint32_t ageMs;
};

struct lockpoint_t {
  uint8_t speed;
  uint8_t lock;
  uint8_t intensity;
};

#define CUSTOM_LOCK_POINTS_MAX_COUNT 10
struct openhaldex_custom_mode_t {
  lockpoint_t lockpoints[CUSTOM_LOCK_POINTS_MAX_COUNT];
  uint8_t lockpoint_bitfield_high_byte;
  uint8_t lockpoint_bitfield_low_byte;
  uint8_t lockpoint_count;
};

struct openhaldex_state_t {
  openhaldex_mode_t mode;
  openhaldex_custom_mode_t custom_mode;
  uint8_t pedal_threshold;
  bool mode_override;
};

const char* get_openhaldex_mode_string(openhaldex_mode_t mode);

// Global state
extern openhaldex_state_t state;
extern float lock_target;

// Telemetry (CAN)
extern uint8_t received_haldex_state;
extern uint8_t received_haldex_engagement_raw;
extern uint8_t received_haldex_engagement;
extern uint8_t appliedTorque;

extern uint8_t haldexLearnTable[101];
extern bool haldexLearnTableValid;
extern volatile bool haldexLearnActive;
extern volatile bool haldexLearnCancel;
extern volatile uint8_t haldexLearnStep;
extern volatile uint8_t haldexLearnCF;
extern bool haldexLearnRestorePending;
extern bool haldexLearnRestoreDisableController;
extern openhaldex_mode_t haldexLearnRestoreMode;
extern uint8_t haldexLearnRestoreLastMode;

extern float received_pedal_value;
extern uint16_t received_vehicle_speed;
extern uint16_t received_vehicle_rpm;
extern uint16_t received_vehicle_boost;
extern bool received_vehicle_boost_valid;  // false while MO_Ladedruck reads raw 0
extern uint8_t haldexGeneration;

// Gen 5 (MQB) per-corner wheel speed, km/h. Populated alongside the averaged
// received_vehicle_speed; zero until the first ESP_19 frame is seen.
// Wheel speeds in 0.01 km/h (FL, FR, RL, RR), full resolution for telemetry.
extern uint16_t received_wheel_speed_centi[4];
extern uint16_t received_wheel_speed_fl;
extern uint16_t received_wheel_speed_fr;
extern uint16_t received_wheel_speed_rl;
extern uint16_t received_wheel_speed_rr;

// Haldex clutch (coupling) temperature, degrees C. Polled via UDS (DID
// 0x2BF1) rather than passive CAN, so it updates at a few seconds' interval
// and received_haldex_clutch_temp_valid stays false until the first
// successful read.
extern int16_t received_haldex_clutch_temp_c;
extern bool received_haldex_clutch_temp_valid;

// Gen 5 (MQB) only, from LWI_01/ESP_05/Motor_07/Getriebe_14. Steering angle
// and brake pressure carry one decimal place (value is degrees/Bar x10) to
// preserve precision in an integer field; temperatures are whole degrees C.
extern int16_t received_steering_angle_decidegrees;
extern int16_t received_brake_pressure_decibar;
extern int16_t received_oil_temp_c;
extern int16_t received_coolant_temp_c;
extern int16_t received_trans_temp_c;
extern bool received_dsg_launch_active;  // GETRIEBE_14 GE_LaunchControl
extern uint8_t received_gear_number;    // GE_Zielgang (0 P/N, 1-7, 8 R), else MO_Istgang
extern uint8_t received_gear_selector;  // GE_Fahrstufe 5 P/6 R/7 N/8 D/9 S, 0xFF = not seen
extern uint32_t last_getriebe11_ms;     // 0 = GETRIEBE_11 never seen
extern int16_t received_oil_pressure_decibar;  // -1 = no reading (MO_Oeldruck raw >= 248)
extern bool received_abs_active;
extern bool received_esp_active;
extern bool received_eds_active; // closest available signal to "XDS"; see docs/RACECHRONO_WIFI.md
extern int16_t received_intake_air_temp_c;
extern int16_t received_engine_torque_nm; // Getriebe_12 GE_Aufnahmemoment (gearbox input torque); DSG only
extern bool received_reverse_active;      // Gateway_72 BCM1_Rueckfahrlicht_Schalter (reverse light switch)

// Experimental autocross/track features - gated behind a master toggle since
// the CAN signals they act on (gear, Haldex clutch temp) have not yet been
// road-tested for accuracy. Gen 5 only; see docs/EXPERIMENTAL_FEATURES.md.
extern bool experimentalFeaturesEnabled;

extern bool reverseAutoSwitchEnabled;
extern openhaldex_mode_t reverseAutoSwitchMode;

extern bool haldexThermalProtectionEnabled;
extern int16_t haldexThermalProtectionThresholdC;
extern openhaldex_mode_t haldexThermalProtectionMode;

// Flags
extern bool isStandalone;
extern bool isGen1Standalone;
extern bool isGen2Standalone;
extern bool isGen4Standalone;
extern bool isBusFailure;
extern bool hasCANChassis;
extern bool hasCANHaldex;
extern bool broadcastOpenHaldexOverCAN;
extern bool disableController;
extern bool logToFileEnabled;
extern bool logCanToFileEnabled;
extern bool logErrorToFileEnabled;
extern bool logSerialEnabled;
extern bool logDebugFirmwareEnabled;
extern bool logDebugNetworkEnabled;
extern bool logDebugCanEnabled;
extern bool received_report_clutch1;
extern bool received_report_clutch2;
extern bool received_temp_protection;
extern bool received_coupling_open;
extern bool received_speed_limit;
extern bool lowPowerSleepEnabled;
extern uint32_t lowPowerSleepDelayMs;
extern uint32_t lowPowerWakeTimerSeconds;
extern uint32_t lowPowerProbeDurationMs;

bool loggingDebugCaptureActive();

void mappedInputSignalsInit();
bool mappedInputSignalsGet(String& speed, String& throttle, String& rpm, uint32_t timeout_ms = 0);
bool mappedInputSignalsSet(const String& speed, const String& throttle, const String& rpm, uint32_t timeout_ms = 50);
bool mappedInputSignalsConfigured();

void modeTriggerInit();
bool modeTriggerConfigGet(mode_trigger_config_t& config, uint32_t timeout_ms = 0);
bool modeTriggerConfigSet(const mode_trigger_config_t& config, uint32_t timeout_ms = 50);
void modeTriggerRuntimeGet(mode_trigger_runtime_t& runtime);
void modeTriggerRuntimeUpdate(bool active, float value, uint32_t seen_ms);
void modeTriggerRuntimeReset();
bool modeTriggerOverrideActive();
openhaldex_mode_t openhaldexEffectiveMode();
bool openhaldexEffectiveBroadcastOpenHaldexOverCAN();
const char* modeTriggerOperatorName(mode_trigger_operator_t op);
bool modeTriggerOperatorFromString(const String& raw, mode_trigger_operator_t& op);

extern bool modeTriggerSuppressed;

#define DASHBOARD_SIGNAL_SLOT_COUNT 8
void dashboardSignalsInit();
bool dashboardSignalsGet(String* slots, size_t count, uint32_t timeout_ms = 0);
bool dashboardSignalsSet(const String* slots, size_t count, uint32_t timeout_ms = 50);

extern long lastCANChassisTick;
extern long lastCANHaldexTick;
extern uint8_t lastMode;
// MODE_MANUAL setpoint, lock % 0..100. RAM only: a reboot never comes back locked.
extern volatile uint8_t manualLockPct;
extern uint8_t activePresetId;  // last applied preset (255 = none); persisted

extern bool can_ready;
extern bool can0_ready;
extern bool can1_ready;

// Settings
extern uint8_t disableThrottle;
extern uint16_t disableSpeed;
extern uint16_t disengageUnderSpeedMap;
extern uint16_t disengageUnderSpeedSpeedMode;
extern uint16_t disengageUnderSpeedThrottleMode;
extern uint16_t disengageUnderSpeedRpmMode;
extern float lockReleaseRatePctPerSec;

// 1D curve mode tables
#define CURVE_POINTS_MAX 12
extern uint8_t speed_curve_count;
extern uint16_t speed_curve_bins[CURVE_POINTS_MAX];
extern uint8_t speed_curve_lock[CURVE_POINTS_MAX];
extern uint8_t throttle_curve_count;
extern uint8_t throttle_curve_bins[CURVE_POINTS_MAX];
extern uint8_t throttle_curve_lock[CURVE_POINTS_MAX];
extern uint8_t rpm_curve_count;
extern uint16_t rpm_curve_bins[CURVE_POINTS_MAX];
extern uint8_t rpm_curve_lock[CURVE_POINTS_MAX];

// Map mode tables
#define MAP_SPEED_BINS 9
#define MAP_THROTTLE_BINS 7

extern uint16_t map_speed_bins[MAP_SPEED_BINS];
extern uint8_t map_throttle_bins[MAP_THROTTLE_BINS];
extern uint8_t map_lock_table[MAP_THROTTLE_BINS][MAP_SPEED_BINS];

// A complete map (bins + lock table) as one value, so it can be swapped in or
// read out atomically. The live tables above are only written through
// mapTableApply(); control code reads them through mapTableSnapshot().
struct MapTable {
  uint16_t speedBins[MAP_SPEED_BINS];
  uint8_t throttleBins[MAP_THROTTLE_BINS];
  uint8_t lock[MAP_THROTTLE_BINS][MAP_SPEED_BINS];
};
void mapTableSnapshot(MapTable& out);
void mapTableApply(const MapTable& in);
bool mapTableEquals(const MapTable& a, const MapTable& b);

// Debug stack markers
extern uint32_t stackCHS;
extern uint32_t stackHDX;
extern uint32_t stackframes10;
extern uint32_t stackframes20;
extern uint32_t stackframes25;
extern uint32_t stackframes100;
extern uint32_t stackframes200;
extern uint32_t stackframes1000;
extern uint32_t stackbroadcastOpenHaldex;
extern uint32_t stackupdateLabels;
extern uint32_t stackshowHaldexState;
extern uint32_t stackwriteEEP;
