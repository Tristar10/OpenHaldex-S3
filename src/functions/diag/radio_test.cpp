#include "functions/diag/radio_test.h"

#include <Arduino.h>
#include <WiFi.h>
#include <esp_heap_caps.h>
#include <esp_wifi.h>
#include <string.h>

#include "functions/config/config.h"
#include "functions/storage/filelog.h"
#include "functions/telemetry/espnow_link.h"
#include "functions/telemetry/mmi_link.h"
#include "functions/telemetry/racechrono_ble.h"

extern uint32_t g_sta_drops;
extern uint32_t g_tx_stall_recoveries;
extern uint32_t g_radio_restarts;

namespace {

struct Step {
  const char* name;
  BleRadioMode ble;
  bool espnow;
  uint32_t settle_ms;  // after the change, before counting
};

// A6 leaves the app time to find the board and reconnect.
constexpr Step kSteps[] = {
  {"A1-normal", BleRadioMode::Normal, false, 3000},
  {"A2-adv", BleRadioMode::AdvertiseOnly, false, 3000},
  {"A3-slowadv", BleRadioMode::AdvertiseSlow, false, 3000},
  {"A4-silent", BleRadioMode::Silent, false, 3000},
  {"A5-espnow", BleRadioMode::Silent, true, 3000},
  {"A6-normal", BleRadioMode::Normal, false, 15000},
};
constexpr uint8_t kStepCount = sizeof(kSteps) / sizeof(kSteps[0]);
constexpr Step kHold = {"HOLD-silent", BleRadioMode::Silent, false, 3000};
constexpr uint8_t kHoldStep = 7;
constexpr uint32_t kMeasureMs = 40000;
constexpr uint32_t kHoldWindowMs = 30000;
// A forgotten hold must not leave the app locked out for a whole drive.
constexpr uint32_t kHoldMaxMs = 45UL * 60UL * 1000UL;

volatile uint8_t g_step = 0;  // 0 idle, 1-6 = A1-A6, 7 = hold
bool g_measuring = false;
uint32_t g_phase_ms = 0;      // settle or measurement began
uint32_t g_hold_ms = 0;
uint32_t g_base_drops = 0, g_base_stalls = 0, g_base_restarts = 0, g_base_fail = 0, g_base_espnow = 0;

const Step& current() { return g_step == kHoldStep ? kHold : kSteps[g_step - 1]; }

void apply(BleRadioMode ble, bool espnow) {
  espnowLinkSetEnabled(espnow);
  if (!racechronoBleSetRadioMode(ble)) {
    Serial.println("[TEST] WARNING: Bluetooth mode change failed");
    LOG_WARN("radiotest", "Bluetooth mode change failed");
  }
}

void printState(const char* what) {
  int ps = -1;
  if (WiFi.getMode() != WIFI_MODE_NULL) {
    wifi_ps_type_t v;
    if (esp_wifi_get_ps(&v) == ESP_OK) ps = (int)v;
  }
  EspnowLinkStats en;
  espnowLinkGetStats(en);
  MmiLinkStats mm;
  mmiLinkGetStats(mm);
  const bool joined = WiFi.status() == WL_CONNECTED;
  LOG_INFO("radiotest",
           "%s %s step=%u seq=%u ms=%lu linked=%d rssi=%d ch=%u ps=%d fast_hz=%u ble_conn=%d ble_itvl=%.2fms "
           "espnow=%d free_int=%u",
           what, current().name, (unsigned)g_step, (unsigned)mmiLinkLastSeq(), (unsigned long)millis(),
           mm.linked ? 1 : 0, joined ? (int)WiFi.RSSI() : 0, (unsigned)en.channel, ps,
           (unsigned)mmiLinkGetFastHz(), racechronoBleConnections(), racechronoBleConnIntervalMs(), en.ready ? 1 : 0,
           (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
  Serial.printf("[TEST] %s %s step=%u seq=%u ms=%lu linked=%d rssi=%d ch=%u ps=%d fast_hz=%u ble_conn=%d "
                "ble_itvl=%.2fms espnow=%d free_int=%u\n",
                what, current().name, (unsigned)g_step, (unsigned)mmiLinkLastSeq(), (unsigned long)millis(),
                mm.linked ? 1 : 0, joined ? (int)WiFi.RSSI() : 0, (unsigned)en.channel, ps,
                (unsigned)mmiLinkGetFastHz(), racechronoBleConnections(), racechronoBleConnIntervalMs(),
                en.ready ? 1 : 0, (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
}

void beginMeasure(uint32_t now) {
  MmiLinkStats mm;
  mmiLinkGetStats(mm);
  EspnowLinkStats en;
  espnowLinkGetStats(en);
  g_base_drops = g_sta_drops;
  g_base_stalls = g_tx_stall_recoveries;
  g_base_restarts = g_radio_restarts;
  g_base_fail = mm.sendFail;
  g_base_espnow = en.sent;
  printState("BEGIN");
  g_measuring = true;
  g_phase_ms = now;
  mmiLinkStepTimingStart();
}

void endMeasure() {
  MmiStepTiming t;
  mmiLinkStepTimingTake(t);
  printState("END");
  MmiLinkStats mm;
  mmiLinkGetStats(mm);
  EspnowLinkStats en;
  espnowLinkGetStats(en);

  // Static: loopTask's stack is small.
  static char line[240];
  const MmiTiming& b = t.base;
  snprintf(line, sizeof(line),
           "%s sends=%lu acked=%lu refused=%lu send_dt_ms=%.1f/%.1f/%.1f rtt_ms=%.1f/%.1f/%.1f espnow_sent=%lu "
           "sta_drops=%lu stalls=%lu radio_restarts=%lu",
           current().name, (unsigned long)b.sends, (unsigned long)b.rttN, (unsigned long)(mm.sendFail - g_base_fail),
           b.sendDtMinUs / 1000.0f, b.sendDtN ? b.sendDtSumUs / 1000.0f / b.sendDtN : 0.0f, b.sendDtMaxUs / 1000.0f,
           b.rttMinUs / 1000.0f, b.rttN ? b.rttSumUs / 1000.0f / b.rttN : 0.0f, b.rttMaxUs / 1000.0f,
           (unsigned long)(en.sent - g_base_espnow), (unsigned long)(g_sta_drops - g_base_drops),
           (unsigned long)(g_tx_stall_recoveries - g_base_stalls), (unsigned long)(g_radio_restarts - g_base_restarts));
  Serial.printf("[TEST] STATS %s\n", line);
  LOG_INFO("radiotest", "STATS %s", line);

  size_t n = snprintf(line, sizeof(line), "%s", current().name);
  for (size_t i = 0; i < kMmiRttBins && n < sizeof(line); i++) {
    if (i + 1 < kMmiRttBins) {
      n += snprintf(line + n, sizeof(line) - n, " <%u:%lu", (unsigned)kMmiRttBinMs[i], (unsigned long)t.rttHist[i]);
    } else {
      n += snprintf(line + n, sizeof(line) - n, " more:%lu", (unsigned long)t.rttHist[i]);
    }
  }
  Serial.printf("[TEST] RTTHIST_MS %s\n", line);
  LOG_INFO("radiotest", "RTTHIST_MS %s", line);

  // Round trip by where in the hotspot's 102.4 ms beacon period the frame was
  // sent. Flat = no tie to the beacon.
  n = snprintf(line, sizeof(line), "%s tsf=%d", current().name, t.tsfValid ? 1 : 0);
  for (size_t i = 0; i < kMmiBeaconBins && n < sizeof(line); i++) {
    n += snprintf(line + n, sizeof(line) - n, " %.1f(%lu)",
                  t.beaconN[i] ? t.beaconRttSumUs[i] / 1000.0f / t.beaconN[i] : 0.0f, (unsigned long)t.beaconN[i]);
  }
  Serial.printf("[TEST] RTT_BY_BEACON_PHASE_MS %s\n", line);
  LOG_INFO("radiotest", "RTT_BY_BEACON_PHASE_MS %s", line);
  g_measuring = false;
}

void enterStep(uint8_t step, uint32_t now) {
  g_step = step;
  g_measuring = false;
  g_phase_ms = now;
  Serial.printf("[TEST] CHANGE to %s at ms=%lu\n", current().name, (unsigned long)now);
  apply(current().ble, current().espnow);
}

void finish(const char* why) {
  if (g_measuring) endMeasure();
  apply(BleRadioMode::Normal, false);
  espnowLinkApplyStored();
  g_step = 0;
  Serial.printf("[TEST] DONE (%s), back to normal at seq=%u ms=%lu\n", why, (unsigned)mmiLinkLastSeq(),
                (unsigned long)millis());
  LOG_INFO("radiotest", "done (%s), back to normal", why);
}

void handleLine(const char* cmd) {
  const uint32_t now = millis();
  if (strcmp(cmd, "TEST RUN") == 0 || strcmp(cmd, "TEST RUN ANY") == 0) {
    if (g_step != 0) {
      Serial.println("[TEST] REFUSED: a test is running, send TEST STOP first");
      return;
    }
    MmiLinkStats mm;
    mmiLinkGetStats(mm);
    if (cmd[8] == 0 && (!mm.linked || racechronoBleConnections() == 0)) {
      Serial.printf("[TEST] REFUSED: cockpit linked=%d app connected=%d, both needed (TEST RUN ANY skips this)\n",
                    mm.linked ? 1 : 0, racechronoBleConnections());
      return;
    }
    Serial.println("[TEST] RUN accepted");
    LOG_INFO("radiotest", "run started");
    enterStep(1, now);
  } else if (strcmp(cmd, "TEST HOLD") == 0) {
    if (g_step != 0) {
      Serial.println("[TEST] REFUSED: a test is running, send TEST STOP first");
      return;
    }
    Serial.println("[TEST] HOLD accepted");
    LOG_INFO("radiotest", "hold started");
    g_hold_ms = now;
    enterStep(kHoldStep, now);
  } else if (strcmp(cmd, "TEST STOP") == 0) {
    if (g_step == 0) {
      Serial.println("[TEST] nothing running");
    } else {
      finish("stopped");
    }
  } else if (strncmp(cmd, "TEST", 4) == 0) {
    Serial.println("[TEST] commands: TEST RUN | TEST RUN ANY | TEST HOLD | TEST STOP");
  }
}

void readSerial() {
  static char buf[32];
  static size_t len = 0;
  static bool overflow = false;
  for (int i = 0; i < 64 && Serial.available() > 0; i++) {
    const int c = Serial.read();
    if (c == '\r' || c == '\n') {
      if (len > 0 && !overflow) {
        buf[len] = 0;
        handleLine(buf);
      }
      len = 0;
      overflow = false;
    } else if (c >= 0 && len < sizeof(buf) - 1) {
      buf[len++] = (char)c;
    } else if (c >= 0) {
      overflow = true;
    }
  }
}

}  // namespace

uint8_t radioTestStep() { return g_step; }

void radioTestTick() {
  readSerial();
  if (g_step == 0) return;
  const uint32_t now = millis();
  if (g_step == kHoldStep && now - g_hold_ms >= kHoldMaxMs) {
    finish("hold time limit");
    return;
  }
  if (!g_measuring) {
    if (now - g_phase_ms >= current().settle_ms) beginMeasure(now);
    return;
  }
  if (now - g_phase_ms < (g_step == kHoldStep ? kHoldWindowMs : kMeasureMs)) return;
  if (g_step == kHoldStep) {
    endMeasure();
    beginMeasure(millis());
  } else if (g_step < kStepCount) {
    endMeasure();
    enterStep(g_step + 1, millis());
  } else {
    finish("complete");
  }
}
