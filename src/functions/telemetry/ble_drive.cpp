#include "functions/telemetry/ble_drive.h"

#include <Arduino.h>

#include "functions/config/config.h"
#include "functions/core/state.h"
#include "functions/diag/radio_test.h"
#include "functions/storage/filelog.h"
#include "functions/telemetry/mmi_link.h"
#include "functions/telemetry/racechrono_ble.h"

#ifndef OH_BLE_SILENT_DRIVING
#define OH_BLE_SILENT_DRIVING 1
#endif

namespace {

constexpr uint32_t kCheckMs = 200;
constexpr uint16_t kMovingKmh = 5;
constexpr uint16_t kStandingKmh = 1;
// Silent whenever the engine runs, not only on the move: all three radio
// stalls of the 2026-12-17 drive came with Bluetooth on next to ESP-NOW and
// the cockpit link. The app wakes Bluetooth through TT-Engine; without it,
// switch the engine off.
constexpr uint16_t kEngineRpm = 400;
constexpr uint32_t kMovingMs = 3000;     // this long before switching
constexpr uint32_t kStandingMs = 20000;
constexpr uint8_t kLeaseMaxS = 30;
constexpr uint32_t kCanStaleMs = 2000;   // no chassis frames: the speed is worthless

bool g_silent = false;
uint32_t g_lease_ms = 0;  // when it was granted
uint32_t g_lease_len_ms = 0;  // 0 = no lease

}  // namespace

bool bleDriveSilent() { return g_silent; }

uint8_t bleDriveLeaseLeft() {
  const uint32_t age = millis() - g_lease_ms;
  return age >= g_lease_len_ms ? 0 : (uint8_t)((g_lease_len_ms - age + 999) / 1000);
}

void bleDriveLease(uint8_t seconds) {
  const bool running = bleDriveLeaseLeft() != 0;
  if (running != (seconds != 0)) {  // not the renewals every 5 s
    LOG_INFO("bledrive", "Bluetooth %s by the app", seconds ? "asked for" : "released");
  }
  g_lease_ms = millis();
  g_lease_len_ms = min(seconds, kLeaseMaxS) * 1000UL;
}

void bleDriveTick() {
#if OH_BLE_SILENT_DRIVING
  if (g_lease_len_ms != 0 && bleDriveLeaseLeft() == 0) g_lease_len_ms = 0;  // never comes back on clock rollover
  static uint32_t last_ms = 0, moving_since = 0, standing_since = 0;
  const uint32_t now = millis();
  if (now - last_ms < kCheckMs) return;
  last_ms = now;

  const bool can_ok = lastCANChassisTick != 0 && (int32_t)(now - (uint32_t)lastCANChassisTick) < (int32_t)kCanStaleMs;
  const uint16_t kmh = can_ok ? received_vehicle_speed : 0;
  const bool engine = can_ok && received_vehicle_rpm >= kEngineRpm;
  // 0 = not in that state; | 1 keeps a real time stamp from being 0.
  if (kmh < kMovingKmh && !engine) moving_since = 0;
  else if (moving_since == 0) moving_since = now | 1;
  if (kmh > kStandingKmh || engine) standing_since = 0;
  else if (standing_since == 0) standing_since = now | 1;

  MmiLinkStats mm;  // only for the log line: the cockpit link no longer decides
  mmiLinkGetStats(mm);

  // The radio test owns the Bluetooth state while it runs and leaves it on.
  if (radioTestStep() != 0) {
    g_silent = false;
    return;
  }

  const bool moving = moving_since != 0 && (int32_t)(now - moving_since) >= (int32_t)kMovingMs;
  const bool standing = standing_since != 0 && (int32_t)(now - standing_since) >= (int32_t)kStandingMs;
  bool want = g_silent;
  // On only on request (the app's lease through TT-Engine) or standing with
  // the engine off; the cockpit link plays no part. If TT-Engine is down,
  // switch the engine off to reach this board.
  if (standing || g_lease_len_ms != 0) want = false;
  else if (moving) want = true;
  if (want == g_silent) return;

  static uint32_t retry_ms = 0;
  if (retry_ms != 0 && (int32_t)(now - retry_ms) < 0) return;
  if (!racechronoBleSetRadioMode(want ? BleRadioMode::Silent : BleRadioMode::Normal)) {
    retry_ms = (now + 5000) | 1;  // Bluetooth not up this boot, or the host was busy
    return;
  }
  retry_ms = 0;
  g_silent = want;
  LOG_INFO("bledrive", "Bluetooth %s: %u km/h, cockpit link %s, lease %u s", want ? "silent" : "on", (unsigned)kmh,
           mm.linked ? "up" : "down", (unsigned)bleDriveLeaseLeft());
#endif
}
