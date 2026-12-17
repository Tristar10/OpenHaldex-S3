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
constexpr uint16_t kIdleRpm = 1300;      // above: revving or staging, keep the rpm smooth
constexpr uint32_t kMovingMs = 3000;     // this long before switching
constexpr uint32_t kStandingMs = 20000;
constexpr uint32_t kLinkDownMs = 30000;  // cockpit link down this long -> Bluetooth on
constexpr uint32_t kCanStaleMs = 2000;   // no chassis frames: the speed is worthless

bool g_silent = false;

}  // namespace

bool bleDriveSilent() { return g_silent; }

void bleDriveTick() {
#if OH_BLE_SILENT_DRIVING
  static uint32_t last_ms = 0, moving_since = 0, standing_since = 0, link_seen = 0;
  const uint32_t now = millis();
  if (now - last_ms < kCheckMs) return;
  last_ms = now;

  const bool can_ok = lastCANChassisTick != 0 && (int32_t)(now - (uint32_t)lastCANChassisTick) < (int32_t)kCanStaleMs;
  const uint16_t kmh = can_ok ? received_vehicle_speed : 0;
  // 0 = not in that state; | 1 keeps a real time stamp from being 0.
  if (kmh < kMovingKmh) moving_since = 0;
  else if (moving_since == 0) moving_since = now | 1;
  if (kmh > kStandingKmh || (can_ok && received_vehicle_rpm >= kIdleRpm)) standing_since = 0;
  else if (standing_since == 0) standing_since = now | 1;

  MmiLinkStats mm;
  mmiLinkGetStats(mm);
  if (mm.linked) link_seen = now;

  // The radio test owns the Bluetooth state while it runs and leaves it on.
  if (radioTestStep() != 0) {
    g_silent = false;
    return;
  }

  const bool moving = moving_since != 0 && (int32_t)(now - moving_since) >= (int32_t)kMovingMs;
  const bool standing = standing_since != 0 && (int32_t)(now - standing_since) >= (int32_t)kStandingMs;
  const bool link_gone = now - link_seen >= kLinkDownMs;
  bool want = g_silent;
  if (standing || link_gone) want = false;
  else if (moving && mm.linked) want = true;
  if (want == g_silent) return;

  static uint32_t retry_ms = 0;
  if (retry_ms != 0 && (int32_t)(now - retry_ms) < 0) return;
  if (!racechronoBleSetRadioMode(want ? BleRadioMode::Silent : BleRadioMode::Normal)) {
    retry_ms = (now + 5000) | 1;  // Bluetooth not up this boot, or the host was busy
    return;
  }
  retry_ms = 0;
  g_silent = want;
  LOG_INFO("bledrive", "Bluetooth %s: %u km/h, cockpit link %s", want ? "silent" : "on", (unsigned)kmh,
           mm.linked ? "up" : "down");
#endif
}
