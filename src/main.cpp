#include <Arduino.h>
#include <WiFi.h>

#include "functions/api/api.h"  // defines OH_ENABLE_WEB (default 1)

uint32_t g_radio_restarts = 0;
uint32_t g_radio_restart_last_ms = 0;
uint32_t g_sta_drops = 0;          // STA connected -> disconnected
uint32_t g_sta_drop_last_ms = 0;
uint32_t g_tx_stall_last_ms = 0;
int g_wifi_ps = -1;  // esp_wifi_get_ps() after the STA came up       // Wi-Fi radio power-cycles after 60 s unjoined
uint32_t g_tx_stall_recoveries = 0;  // Wi-Fi TX-stall rejoins (one-board build)

#if OH_ENABLE_WEB
#include <WiFiClientSecure.h>
#include <HTTPClient.h>
#include <ESPmDNS.h>
#include <DNSServer.h>
#include <ESPAsyncWebServer.h>
#endif

#include "functions/canview/canview.h"
#include "functions/can/can.h"
#include "functions/config/config.h"
#include "functions/core/state.h"
#include "functions/tasks/tasks.h"
#include "functions/storage/storage.h"
#include "functions/storage/filelog.h"
#include "functions/core/boot_history.h"
#include "functions/telemetry/espnow_link.h"
#if OH_ENABLE_WEB
#include "functions/web/web.h"
#include "functions/net/update.h"
#endif
#include "functions/power/power.h"
#include "functions/diag/uds.h"
#include "functions/diag/radio_test.h"
#include "functions/telemetry/racechrono_ble.h"
#if OH_ENABLE_RC3
#include "functions/telemetry/racechrono_wifi.h"
#endif
#include "functions/telemetry/mmi_link.h"
#include "functions/telemetry/ble_drive.h"
#include "functions/presets/presets.h"

#include <esp_heap_caps.h>
#include <esp_wifi.h>

#if OH_ENABLE_WEB
static AsyncWebServer server(80);
#endif

// Internal RAM, not PSRAM, is the limit once BLE + CAN + Wi-Fi run together.
// loopTask peaks ~4 KB (a little more in the radio test, which switches BLE
// from loop()); Arduino's default reserves 8 KB.
SET_LOOP_TASK_STACK_SIZE(7 * 1024);

#if OH_ENABLE_WEB
static const char* AP_SSID = "OpenHaldex-S3";
static const char* MDNS_NAME = "openhaldex";
static const uint32_t WIFI_STA_RETRY_MS = 10000;
static const char* OTA_VERSION_URL = "https://openhaldex.dev/release/s3/version.json";
static volatile bool g_internet_ok = false;
static DNSServer g_ap_dns;
static bool g_ap_dns_running = false;
static bool g_ap_started = false;
static String g_ap_password_applied;
static uint32_t g_sta_last_attempt_ms = 0;
static String g_sta_last_attempt_ssid;

static String apPasswordForSoftAp() {
  String ap_pass;
  (void)storageGetWifiApPassword(ap_pass);
  if (ap_pass.length() == 0) {
    return String("");
  }
  if (ap_pass.length() < 8 || ap_pass.length() > 63) {
    LOG_WARN("wifi", "Ignoring invalid AP password length=%d (must be 8..63)", ap_pass.length());
    return String("");
  }
  return ap_pass;
}

bool wifiInternetOk() {
  return g_internet_ok;
}

// Lightweight connectivity probe for OTA status.
// Only runs DNS lookup when STA is connected.
static void internetCheckTask(void* arg) {
  (void)arg;
  bool last_internet_ok = false;
  bool internet_state_known = false;
  for (;;) {
    if (WiFi.status() == WL_CONNECTED) {
      WiFiClientSecure client;
      client.setTimeout(8000);
      client.setHandshakeTimeout(8000);
      client.setInsecure();
      HTTPClient http;
      http.setTimeout(8000);
      http.setFollowRedirects(HTTPC_STRICT_FOLLOW_REDIRECTS);
      http.setRedirectLimit(3);

      if (http.begin(client, OTA_VERSION_URL)) {
        int code = http.GET();
        g_internet_ok = (code == 200);
        http.end();
      } else {
        g_internet_ok = false;
      }
    } else {
      g_internet_ok = false;
    }

    if (!internet_state_known || g_internet_ok != last_internet_ok) {
      if (g_internet_ok) {
        LOG_INFO("wifi", "Internet connectivity check: online");
      } else {
        LOG_WARN("wifi", "Internet connectivity check: offline");
      }
      last_internet_ok = g_internet_ok;
      internet_state_known = true;
    }

    vTaskDelay(pdMS_TO_TICKS(30000));
  }
}

// Advertise openhaldex.local on active interfaces.
static void startMdns() {
  MDNS.end();
  delay(50);
  for (uint8_t i = 0; i < 3; i++) {
    if (MDNS.begin(MDNS_NAME)) {
      MDNS.addService("http", "tcp", 80);
      LOG_INFO("wifi", "mDNS ready host=openhaldex.local");
      return;
    }
  }
  LOG_WARN("wifi", "mDNS start failed");
}

// AP-side DNS responder helps AP clients resolve openhaldex.local reliably.
static void startApDns() {
  if ((WiFi.getMode() & WIFI_MODE_AP) == 0) {
    if (g_ap_dns_running) {
      g_ap_dns.stop();
      g_ap_dns_running = false;
    }
    return;
  }

  IPAddress ap_ip = WiFi.softAPIP();
  if (ap_ip == IPAddress(0, 0, 0, 0)) {
    return;
  }

  g_ap_dns.stop();
  g_ap_dns.start(53, "*", ap_ip);
  g_ap_dns_running = true;
  LOG_INFO("wifi", "AP DNS ready ip=%s", ap_ip.toString().c_str());
}

// Start AP, but only restart it when AP password changed.
static void startApInterface() {
  String ap_pass = apPasswordForSoftAp();

  wifi_mode_t mode = WiFi.getMode();
  if ((mode & WIFI_MODE_AP) == 0) {
    WiFi.mode((mode & WIFI_MODE_STA) ? WIFI_AP_STA : WIFI_AP);
  }

  bool pass_changed = (!g_ap_started || ap_pass != g_ap_password_applied);
  if (pass_changed) {
    const char* pass_ptr = ap_pass.length() > 0 ? ap_pass.c_str() : nullptr;
    WiFi.softAPdisconnect(true);
    delay(50);
    WiFi.softAP(AP_SSID, pass_ptr, 1, false, 4);
    g_ap_started = true;
    g_ap_password_applied = ap_pass;
    LOG_INFO("wifi", "AP started ip=%s secured=%d", WiFi.softAPIP().toString().c_str(), ap_pass.length() > 0 ? 1 : 0);
  }

  startApDns();
}

// Apply STA policy while leaving AP alive:
// - enabled + creds: keep trying to connect/reconnect
// - disabled or no creds: AP only
static void applyStaPolicy(bool force_connect_attempt) {
  String ssid;
  String pass;
  bool sta_enabled = storageGetWifiStaEnabled();
  bool have_creds = storageGetWifiCreds(ssid, pass) && ssid.length() > 0;

  if (!sta_enabled || !have_creds) {
    g_sta_last_attempt_ms = 0;
    g_sta_last_attempt_ssid = "";

    if ((WiFi.getMode() & WIFI_MODE_STA) != 0) {
      WiFi.disconnect(false, true);
      WiFi.setAutoReconnect(false);
      WiFi.mode(WIFI_AP);
      startApDns();
      startMdns();
    }
    return;
  }

  if (WiFi.getMode() != WIFI_AP_STA) {
    WiFi.mode(WIFI_AP_STA);
    startApDns();
    startMdns();
  }

  WiFi.setAutoReconnect(true);
  // Keep DHCP but force resolver selection for hotspot edge cases.
  WiFi.config(INADDR_NONE, INADDR_NONE, INADDR_NONE, IPAddress(8, 8, 8, 8), IPAddress(1, 1, 1, 1));

  if (!force_connect_attempt && WiFi.status() == WL_CONNECTED && WiFi.SSID() == ssid) {
    return;
  }

  uint32_t now = millis();
  bool ssid_changed = (ssid != g_sta_last_attempt_ssid);
  bool retry_due = (g_sta_last_attempt_ms == 0) || ((now - g_sta_last_attempt_ms) >= WIFI_STA_RETRY_MS);
  if (!force_connect_attempt && !ssid_changed && !retry_due) {
    return;
  }

  LOG_INFO("wifi", "STA connect attempt ssid=%s", ssid.c_str());
  WiFi.begin(ssid.c_str(), pass.c_str());
  g_sta_last_attempt_ms = now;
  g_sta_last_attempt_ssid = ssid;
}

// Boot/apply-time setup. AP first, then STA policy.
static void wifiStart() {
  WiFi.setSleep(false);
  startApInterface();

  String ssid;
  String pass;
  bool sta_enabled = storageGetWifiStaEnabled();
  bool have_creds = storageGetWifiCreds(ssid, pass) && ssid.length() > 0;

  if (!have_creds) {
    LOG_WARN("wifi", "No STA credentials, AP only");
  } else if (!sta_enabled) {
    LOG_WARN("wifi", "STA disabled, AP only");
  } else {
    LOG_INFO("wifi", "STA enabled; background connect active ssid=%s", ssid.c_str());
  }

  applyStaPolicy(sta_enabled && have_creds);
  startMdns();
}

// Keep STA searching/reconnecting while enabled.
static void wifiStaMaintainTask(void* arg) {
  (void)arg;
  bool last_connected = false;
  for (;;) {
    applyStaPolicy(false);

    bool now_connected = (WiFi.status() == WL_CONNECTED);
    if (now_connected != last_connected) {
      if (now_connected) {
        LOG_INFO("wifi", "STA connected ip=%s", WiFi.localIP().toString().c_str());
        startMdns();
      } else {
        LOG_WARN("wifi", "STA disconnected");
      }
      last_connected = now_connected;
    }

    vTaskDelay(pdMS_TO_TICKS(5000));
  }
}

// Runtime apply path used by /api/wifi settings updates.
static void wifiApplyTask(void* arg) {
  (void)arg;
  wifiStart();
  vTaskDelete(nullptr);
}

void wifiApplySettings() {
  xTaskCreatePinnedToCore(wifiApplyTask, "wifiApply", 4096, nullptr, 1, nullptr, OH_APP_TASK_CORE);
}

#else  // !OH_ENABLE_WEB

// One-board build: the iOS app (over BLE) replaces the web UI, so Wi-Fi is only
// a client of the MMI's hotspot (for the gauge link). No AP, DNS, mDNS, web
// server or internet update check. With no hotspot configured (or joining
// disabled) Wi-Fi stays completely off, which frees the most internal RAM.
static const uint32_t WIFI_STA_RETRY_MS = 10000;
static uint32_t g_sta_last_attempt_ms = 0;
static String g_sta_last_attempt_ssid;
static bool g_wifi_on = false;
static uint32_t g_sta_attempts = 0;
static bool g_scan_pending = false;
static uint32_t g_scan_started_ms = 0;
static void finishStaScan(const String& ssid, const String& pass);

bool wifiInternetOk() {
  return false;
}

static void applyStaPolicy(bool force_connect_attempt) {
  String ssid;
  String pass;
  const bool sta_enabled = storageGetWifiStaEnabled();
  const bool have_creds = storageGetWifiCreds(ssid, pass) && ssid.length() > 0;

  if (!sta_enabled || !have_creds) {
    g_sta_last_attempt_ms = 0;
    g_sta_last_attempt_ssid = "";
    if (g_wifi_on) {
      WiFi.disconnect(true, true);
      WiFi.mode(WIFI_OFF);
      g_wifi_on = false;
      LOG_INFO("wifi", "Wi-Fi off (no hotspot configured or joining disabled)");
    }
    return;
  }

  if (!g_wifi_on) {
    WiFi.mode(WIFI_STA);
    // 802.11b/g only, no 802.11n: v1.1.45 logs showed unicast to the MMI
    // stop being acked (head unit silent ~1 s, then the TX queue refuses
    // everything) while ESP-NOW broadcasts still went out: the pattern of a
    // stuck 11n block-ack (A-MPDU) session. b/g has none; 54 Mbit/s is far
    // more than this link's few KB/s.
    if (esp_wifi_set_protocol(WIFI_IF_STA, WIFI_PROTOCOL_11B | WIFI_PROTOCOL_11G) != ESP_OK) {
      LOG_WARN("wifi", "could not limit STA to 802.11b/g");
    }
    // Arduino's setSleep() on a started STA applies the *previous* value and
    // only stores the new one (WiFiGeneric.cpp), so the radio stayed in modem
    // sleep (ps=1 measured, v1.1.49): it then only wakes at beacons (~100 ms)
    // and cockpit frames leave in clumps. Store NONE for later starts, and
    // set it on the driver directly.
    WiFi.setSleep(false);
    {
      const esp_err_t err = esp_wifi_set_ps(WIFI_PS_NONE);
      wifi_ps_type_t ps = WIFI_PS_MIN_MODEM;
      esp_wifi_get_ps(&ps);
      g_wifi_ps = (int)ps;
      LOG_INFO("wifi", "power save set NONE: err=0x%x now=%d (0 none, 1 min modem)", (unsigned)err, (int)ps);
    }
    // Reconnects are ours (below), so a lost hotspot never triggers the
    // library's all-channel rescan loop.
    WiFi.setAutoReconnect(false);
    g_wifi_on = true;
    force_connect_attempt = true;
  }

  if (WiFi.status() == WL_CONNECTED && WiFi.SSID() == ssid) {
    storageSetWifiStaChannel((uint8_t)WiFi.channel());  // no-op unless it changed
    g_sta_attempts = 0;
    if (!force_connect_attempt) return;
  }
  if (g_scan_pending) {
    finishStaScan(ssid, pass);
    return;
  }
  const uint32_t now = millis();
  const bool ssid_changed = (ssid != g_sta_last_attempt_ssid);
  const bool retry_due = (g_sta_last_attempt_ms == 0) || ((now - g_sta_last_attempt_ms) >= WIFI_STA_RETRY_MS);
  if (!force_connect_attempt && !ssid_changed && !retry_due) {
    return;
  }
  // ESP-NOW (OHT1 to the TT-Engine board) shares this radio and its channel,
  // and TT-Engine stays on the hotspot's channel once it has joined. So the
  // radio must sit on the hotspot's *current* channel even when we are not
  // joined, and the head unit may pick a different channel each start.
  // Attempts therefore probe one channel only (begin() with a channel never
  // sweeps), and every 3rd attempt (or while no channel is known) runs a quick
  // scan first: if the hotspot is visible, its channel is saved and used,
  // even if the join then fails. Not visible: park on the saved channel, or
  // channel 1 (where TT-Engine's hop starts) if none is saved.
  const uint8_t saved_ch = storageGetWifiStaChannel();  // cleared when the hotspot changes
  const bool scan_first = (saved_ch == 0) || (g_sta_attempts % 3 == 2);
  g_sta_attempts++;
  g_sta_last_attempt_ms = now;
  g_sta_last_attempt_ssid = ssid;
  WiFi.disconnect(false, false);
  if (scan_first && WiFi.scanNetworks(true, false, false, 120) != WIFI_SCAN_FAILED) {
    g_scan_pending = true;
    g_scan_started_ms = now;
    return;  // finished on a later call (scan takes ~1.6 s)
  }
  const uint8_t ch = saved_ch != 0 ? saved_ch : 1;
  LOG_INFO("wifi", "STA connect attempt ssid=%s ch=%u", ssid.c_str(), (unsigned)ch);
  WiFi.begin(ssid.c_str(), pass.c_str(), ch);
}

// Completes a scan started by applyStaPolicy: picks the hotspot's channel
// (strongest entry if it shows more than once) and joins on it.
static void finishStaScan(const String& ssid, const String& pass) {
  const int16_t n = WiFi.scanComplete();
  if (n == WIFI_SCAN_RUNNING && millis() - g_scan_started_ms < 8000) {
    return;
  }
  g_scan_pending = false;
  uint8_t found = 0;
  int32_t best_rssi = -1000;
  for (int16_t i = 0; i < n; i++) {
    if (WiFi.SSID(i) == ssid && WiFi.RSSI(i) > best_rssi) {
      best_rssi = WiFi.RSSI(i);
      found = (uint8_t)WiFi.channel(i);
    }
  }
  WiFi.scanDelete();
  if (found != 0) {
    storageSetWifiStaChannel(found);
  }
  const uint8_t saved_ch = storageGetWifiStaChannel();
  const uint8_t ch = found != 0 ? found : (saved_ch != 0 ? saved_ch : 1);
  LOG_INFO("wifi", "scan: %s %s, connect attempt ch=%u", ssid.c_str(), found ? "seen" : "not seen", (unsigned)ch);
  WiFi.begin(ssid.c_str(), pass.c_str(), ch);
}

constexpr uint32_t kWifiStartDelayMs = 8000;

// The first join happens in wifiStaMaintainTask after kWifiStartDelayMs.
static void wifiStart() {}

// Seen in the car (v1.1.32/33): ~40-700 s after joining, the STA stays
// "connected" with a good RSSI but nothing leaves the radio any more: every
// UDP datagram to the head unit and every ESP-NOW frame is refused for lack of
// buffers (ESP_ERR_ESPNOW_NO_MEM) and ~10 KB of internal RAM stays stuck in
// the TX queue. Detect it (two checks in a row with sends refused and none
// accepted) and drop/rejoin the hotspot, which flushes the queue.
// Wi-Fi radio off and on. ESP-NOW is stopped first (loop() owns it): turning
// the driver off under it leaked internal RAM on every restart, until Wi-Fi
// could no longer allocate buffers to rejoin (v1.1.54 in the car: 8 KB free
// after 16 restarts, never rejoined).
static void radioPowerCycle() {
  espnowLinkPause();
  for (int i = 0; i < 20 && !espnowLinkIsStopped(); i++) vTaskDelay(pdMS_TO_TICKS(10));
  WiFi.disconnect(true, false);
  WiFi.mode(WIFI_OFF);
  g_wifi_on = false;
  vTaskDelay(pdMS_TO_TICKS(500));
  applyStaPolicy(true);
  espnowLinkResume();
  LOG_INFO("wifi", "radio restarted: free_int=%u largest=%u",
           (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
           (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL));
}

// Log only. v1.1.57 restarted the board here below 3 km/h, which also fires at
// a red light with the ignition on.
static void lowHeapLog() {
  static bool low = false;
  const uint32_t free_int = heap_caps_get_free_size(MALLOC_CAP_INTERNAL);
  if (free_int < 12000 && !low) {
    low = true;
    LOG_WARN("mem", "internal RAM low: free_int=%u largest=%u", (unsigned)free_int,
             (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL));
  } else if (free_int > 16000) {
    low = false;
  }
}

// Why the STA dropped. Written by the Wi-Fi event task, logged by the maintain
// task. Only drops of an established connection count, not failed joins.
static volatile bool g_sta_evt_connected = false;
static volatile uint8_t g_sta_drop_reason = 0;
static volatile int8_t g_sta_drop_rssi = 0;
static volatile uint32_t g_sta_drop_events = 0;

static void onStaEvent(arduino_event_id_t event, arduino_event_info_t info) {
  if (event == ARDUINO_EVENT_WIFI_STA_CONNECTED) {
    g_sta_evt_connected = true;
  } else if (event == ARDUINO_EVENT_WIFI_STA_DISCONNECTED && g_sta_evt_connected) {
    g_sta_evt_connected = false;
    g_sta_drop_reason = info.wifi_sta_disconnected.reason;
    g_sta_drop_rssi = info.wifi_sta_disconnected.rssi;
    g_sta_drop_events = g_sta_drop_events + 1;
  }
}

static void logStaDropReason() {
  static uint32_t logged = 0;
  const uint32_t n = g_sta_drop_events;
  if (n == logged) return;
  logged = n;
  const uint8_t reason = g_sta_drop_reason;
  // 8 = we left (rejoin or radio restart), 200 = hotspot beacons lost.
  LOG_WARN("wifi", "STA drop #%lu: reason=%u (%s) rssi=%d", (unsigned long)n, (unsigned)reason,
           WiFi.disconnectReasonName((wifi_err_reason_t)reason), (int)g_sta_drop_rssi);
}

static bool g_stall_rejoin = false;  // the current outage began with a stall rejoin

// Called every 500 ms while joined. Two triggers: every send refused for
// ~1.5 s, or the head unit silent for 6 s after having answered (once per
// silence: it also goes silent when its receiver is switched off).
// Recovery is a plain leave/rejoin with the radio left on: powering the radio
// off mid-stall lost ~9 KB of internal RAM each time (37 -> 29 -> 20 -> 12 KB
// in the car, v1.1.57), while ordinary drops gave the memory back. The radio
// restart remains for when two rejoins in a row brought no answer.
static void wifiTxStallCheck() {
  static uint32_t last_mmi_sent = 0, last_mmi_fail = 0, last_acks = 0, quiet_since_ms = 0, last_call_ms = 0;
  static uint8_t strikes = 0, tries = 0;
  const uint32_t now = millis();
  MmiLinkStats mm;
  mmiLinkGetStats(mm);
  if (now - last_call_ms > 1500) {  // just (re)joined
    quiet_since_ms = now;
    strikes = 0;
  }
  last_call_ms = now;
  if (mm.acks != last_acks) {
    last_acks = mm.acks;
    quiet_since_ms = now;
    tries = 0;
  }
  const bool refused = mm.sent == last_mmi_sent && mm.sendFail > last_mmi_fail;
  last_mmi_sent = mm.sent;
  last_mmi_fail = mm.sendFail;
  strikes = refused ? strikes + 1 : 0;
  const bool stuck = strikes >= 3;
  const bool silent = last_acks != 0 && tries == 0 && now - quiet_since_ms >= 6000;
  if (!stuck && !silent) {
    return;
  }
  strikes = 0;
  tries++;
  const bool power_cycle = stuck && tries > 2;
  g_tx_stall_recoveries++;
  g_tx_stall_last_ms = now;
  LOG_WARN("wifi", "stall #%lu (%s): %s; free_int=%u largest=%u rssi=%d ble_conn=%d mmi_acks=%lu up=%lus",
           (unsigned long)g_tx_stall_recoveries, stuck ? "sends refused" : "no answer",
           power_cycle ? "restarting the radio" : "rejoining",
           (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
           (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL), (int)WiFi.RSSI(),
           racechronoBleConnections(), (unsigned long)mm.acks, (unsigned long)(now / 1000));
  if (power_cycle) {
    tries = 0;
    g_radio_restarts++;
    g_radio_restart_last_ms = now;
    radioPowerCycle();
    return;
  }
  g_stall_rejoin = true;
  WiFi.disconnect(false, false);
  vTaskDelay(pdMS_TO_TICKS(500));  // let the driver drop its queued frames
  applyStaPolicy(true);
}

static constexpr uint32_t kRadioRestartAfterMs = 60000;
static constexpr uint32_t kRadioRestartAfterStallMs = 8000;  // a stall rejoin never got back on by itself (2026-12-17: 37 s out)
static constexpr uint32_t kRadioRestartAgainMs = 300000;      // further restarts in the same outage

static void wifiStaMaintainTask(void* arg) {
  (void)arg;
  // First join is deferred: at a car start the board boots with the ignition
  // and the starter cranks a second or two later. Keeping the Wi-Fi radio
  // (current spikes, ~45 KB of heap) out of that window leaves the supply
  // and the heap to CAN and BLE. The MMI hotspot takes far longer to come up.
  WiFi.onEvent(onStaEvent);
  vTaskDelay(pdMS_TO_TICKS(kWifiStartDelayMs));
  applyStaPolicy(true);
  bool last_connected = false;
  uint32_t down_since_ms = 0;
  bool restarted_this_outage = false;
  uint8_t tick = 0;
  for (;;) {
    logStaDropReason();
    // The stall check runs every 500 ms; the hotspot policy (NVS reads,
    // reconnects, radio restart) keeps its 2 s cadence.
    if ((tick++ & 3) != 0) {
      if (g_wifi_on && WiFi.status() == WL_CONNECTED) {
        wifiTxStallCheck();
      }
      vTaskDelay(pdMS_TO_TICKS(500));
      continue;
    }
    applyStaPolicy(false);
    lowHeapLog();
    const bool now_connected = g_wifi_on && (WiFi.status() == WL_CONNECTED);
    if (now_connected != last_connected) {
      if (now_connected) {
        LOG_INFO("wifi", "STA connected ip=%s", WiFi.localIP().toString().c_str());
      } else {
        g_sta_drops++;
        g_sta_drop_last_ms = millis();
        LOG_WARN("wifi", "STA disconnected");
      }
      last_connected = now_connected;
    }
    if (now_connected) {
      wifiTxStallCheck();
      down_since_ms = 0;
      restarted_this_outage = false;
      g_stall_rejoin = false;
    } else if (g_wifi_on && !g_scan_pending) {
      // Seen after a TX-stall rejoin (v1.1.34): the STA stayed disconnected
      // for minutes while every send failed with NO_MEM, so begin() alone
      // never got through. Off the hotspot for 60 s despite retries: power
      // the Wi-Fi radio down and up, which frees the stuck TX buffers.
      // ESP-NOW follows the radio (espnowLinkTick re-inits it). Restarts can
      // cost internal RAM, so repeat only every 5 min while the hotspot is away.
      const uint32_t now = millis();
      const uint32_t wait_ms = restarted_this_outage ? kRadioRestartAgainMs
                               : g_stall_rejoin      ? kRadioRestartAfterStallMs
                                                     : kRadioRestartAfterMs;
      if (down_since_ms == 0) {
        down_since_ms = now;
      } else if (now - down_since_ms >= wait_ms) {
        g_radio_restarts++;
        g_radio_restart_last_ms = millis();
        Serial.printf("[WIFI] not joined for %lus, restarting the radio (#%lu)\n",
                      (unsigned long)((now - down_since_ms) / 1000), (unsigned long)g_radio_restarts);
        LOG_WARN("wifi", "not joined for %lu s, restarting the radio (#%lu)",
                 (unsigned long)((now - down_since_ms) / 1000), (unsigned long)g_radio_restarts);
        radioPowerCycle();
        restarted_this_outage = true;
        down_since_ms = millis();
      }
    }
    vTaskDelay(pdMS_TO_TICKS(500));  // also completes a pending scan promptly
  }
}

// Called by /api/wifi (now reached from the app over BLE).
void wifiApplySettings() {
  // Runs on the BLE API task; applyStaPolicy is cheap and non-blocking.
  applyStaPolicy(true);
}

#endif  // OH_ENABLE_WEB

void setup() {

#if ARDUINO_USB_MODE
  // Plugged in but nobody reading: give up after 5 ms instead of 100 per print.
  // Not 0, the core's write loop would never give up then.
  Serial.setTxTimeoutMs(5);
  Serial.setTxBufferSize(1024);
#endif
  Serial.begin(115200);
  bootHistoryInit();
  // General allocations over 256 B go to the (otherwise idle) 8 MB PSRAM.
  heap_caps_malloc_extmem_enable(256);
  LOG_INFO("system", "OpenHaldex S3 starting");

  mappedInputSignalsInit();
  modeTriggerInit();
  dashboardSignalsInit();
  canviewInit();  // before anything opens CAN
  powerInitBootState();
  powerLoadBootSettings();
  if (!powerBootProbeOrSleep()) {
    return;
  }

  // Bring CAN online before filesystem, network, and web services.
  canInit();

  storageInit();
  filelogInit();
  storageLoad();
  diagUdsInit();
  diagUdsHaldexTempPollInit();
  presetsInit();  // after storageLoad: needs LittleFS and the persisted active id
  LOG_INFO("system", "Storage loaded and logger active");

  // BLE claims its controller memory before tasks and Wi-Fi fragment the heap.
  racechronoBleInit();

  tasksInit();
  powerStartMonitor();

  wifiStart();
#if OH_ENABLE_RC3
  racechronoWifiInit();
#endif
  mmiLinkInit();
  espnowLinkApplyStored();

  xTaskCreatePinnedToCore(wifiStaMaintainTask, "wifiStaMaintain", 4096, nullptr, 1, nullptr, OH_APP_TASK_CORE);
#if OH_ENABLE_WEB
  updateInit();
  xTaskCreatePinnedToCore(internetCheckTask, "internetCheck", 4096, nullptr, 1, nullptr, OH_APP_TASK_CORE);

  webInit(server);
  setupApi(server);
  server.begin();
#endif
}

#if OH_MEM_DIAG
static void memDiagTick() {
  static uint32_t last_ms = 0;
  if (millis() - last_ms < 5000) {
    return;
  }
  last_ms = millis();
  Serial.printf("[MEM] up=%lus free_internal=%u largest=%u min_ever=%u free_psram=%u\n",
                (unsigned long)(millis() / 1000),
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT),
                (unsigned)heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT),
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
  {
    EspnowLinkStats en;
    espnowLinkGetStats(en);
    Serial.printf("[WIFI] sta=%d ssid=%s rssi=%d ch=%u saved_ch=%u espnow=%d sent=%lu fail=%lu err=0x%lx restarts=%lu\n",
                  (int)WiFi.status(), WiFi.status() == WL_CONNECTED ? WiFi.SSID().c_str() : "-",
                  WiFi.status() == WL_CONNECTED ? (int)WiFi.RSSI() : 0, (unsigned)en.channel,
                  (unsigned)storageGetWifiStaChannel(), en.ready ? 1 : 0, (unsigned long)en.sent,
                  (unsigned long)en.failed, (unsigned long)en.lastError, (unsigned long)en.restarts);
    MmiLinkStats mm;
    mmiLinkGetStats(mm);
    Serial.printf("[PWR] active=%d hold=%s\n", powerLowPowerActive() ? 1 : 0, powerHoldReason());
    {
      static uint32_t last_rpm_ms = 0;
      const uint32_t now_ms = millis();
      const float secs = last_rpm_ms ? (now_ms - last_rpm_ms) / 1000.0f : 5.0f;
      last_rpm_ms = now_ms;
      CanRpmDiag rd;
      canRpmDiagTake(rd);
      Serial.printf("[RPM] id=0x%03lx bus=%s rpm=%u frames=%.1f/s changes=%.1f/s dt_ms min=%.1f avg=%.1f max=%.1f gaps>50ms=%lu\n",
                    (unsigned long)rd.id, rd.bus ? "haldex" : "chassis", (unsigned)rd.value, rd.frames / secs,
                    rd.changes / secs, rd.dtMinUs / 1000.0f, rd.dtN ? rd.dtSumUs / 1000.0f / rd.dtN : 0.0f,
                    rd.dtMaxUs / 1000.0f, (unsigned long)rd.gaps50);
      MmiTiming mt;
      mmiLinkTimingTake(mt);
      if (g_wifi_on) {
        wifi_ps_type_t ps = WIFI_PS_MIN_MODEM;
        if (esp_wifi_get_ps(&ps) == ESP_OK) g_wifi_ps = (int)ps;
        // Arduino's STA_START handler re-applies its stored sleep setting;
        // if anything ever puts modem sleep back, undo it and say so.
        if (ps != WIFI_PS_NONE) {
          esp_wifi_set_ps(WIFI_PS_NONE);
          Serial.printf("[WIFI] power save was %d, set back to NONE\n", (int)ps);
          LOG_WARN("wifi", "power save was %d, set back to NONE", (int)ps);
        }
      }
      Serial.printf("[MMITIME] ble=%d ps=%d sends=%.1f/s send_dt_ms min=%.1f avg=%.1f max=%.1f | rtt_ms n=%lu min=%.1f avg=%.1f max=%.1f\n",
                    racechronoBleConnections(), g_wifi_ps, mt.sends / secs, mt.sendDtMinUs / 1000.0f,
                    mt.sendDtN ? mt.sendDtSumUs / 1000.0f / mt.sendDtN : 0.0f, mt.sendDtMaxUs / 1000.0f,
                    (unsigned long)mt.rttN, mt.rttMinUs / 1000.0f, mt.rttN ? mt.rttSumUs / 1000.0f / mt.rttN : 0.0f,
                    mt.rttMaxUs / 1000.0f);
      CanIdWatch w[2][2];
      canIdWatchTake(w);
      Serial.printf("[RPMIDS] 0x0A8 chs=%.1f/s max=%.1fms hdx=%.1f/s max=%.1fms | 0x187 chs=%.1f/s max=%.1fms hdx=%.1f/s max=%.1fms\n",
                    w[0][0].frames / secs, w[0][0].dtMaxUs / 1000.0f, w[0][1].frames / secs, w[0][1].dtMaxUs / 1000.0f,
                    w[1][0].frames / secs, w[1][0].dtMaxUs / 1000.0f, w[1][1].frames / secs, w[1][1].dtMaxUs / 1000.0f);
    }
    Serial.printf("[MMI] stall_recoveries=%lu radio_restarts=%lu ", (unsigned long)g_tx_stall_recoveries,
                  (unsigned long)g_radio_restarts);
    Serial.printf("linked=%d gw=%s port=%u sent=%lu fail=%lu acks=%lu ack_age=%lums rtt=%lu fast=%lu\n",
                  mm.linked ? 1 : 0, IPAddress(mm.gateway).toString().c_str(), (unsigned)mm.port,
                  (unsigned long)mm.sent, (unsigned long)mm.sendFail, (unsigned long)mm.acks,
                  (unsigned long)mm.lastAckAgeMs, (unsigned long)mm.rttLastMs, (unsigned long)mm.fastSent);
  }

  // Every 30 s: unused stack (bytes) of the tasks added for BLE/app/MMI work.
  static uint32_t last_stack_ms = 0;
  if (millis() - last_stack_ms >= 30000) {
    last_stack_ms = millis();
    static const char* const kTasks[] = {"bleApi", "nimble_host", "racechronoBle", "writeEEP", "wifiStaMaintain"};
    for (const char* name : kTasks) {
      TaskHandle_t h = xTaskGetHandle(name);
      if (h) {
        Serial.printf("[STACK] %-16s unused_min=%u bytes\n", name, (unsigned)uxTaskGetStackHighWaterMark(h));
      }
    }
    Serial.printf("[STACK] %-16s unused_min=%u bytes\n", "loopTask", (unsigned)uxTaskGetStackHighWaterMark(nullptr));
  }
}
#endif

// Free internal RAM into the stored log (More > Logs), and a parked restart as
// a safety net. On 2027-01-01 a 33 min run ended with 8 KB free and Wi-Fi and
// the cockpit link down for good; a restart cured it. v1.1.65/66 drives had
// stayed at ~101 KB, so this is to catch what used it up.
static void memWatchTick() {
  constexpr uint32_t kEveryMs = 60000;
  constexpr uint32_t kDropBytes = 4096;   // log at once when it falls this much
  constexpr uint32_t kLowBytes = 30000;   // below this ...
  constexpr uint32_t kLowMs = 30000;      // ... for this long while parked: restart
  static uint32_t last_check = 0, last_log = 0, logged_free = 0, low_since = 0;
  static bool warned_moving = false;
  const uint32_t now = millis();
  if (now - last_check < 1000) return;
  last_check = now;

  const uint32_t free_b = heap_caps_get_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
  const bool drop = logged_free != 0 && free_b + kDropBytes <= logged_free;
  if (drop || logged_free == 0 || now - last_log >= kEveryMs) {
    MmiLinkStats mm;
    mmiLinkGetStats(mm);
    LOG_INFO("mem", "%sfree=%u largest=%u min=%u wifi=%d mmi=%d ble=%d stall_rec=%lu radio_restarts=%lu",
             drop ? "DROP " : "", (unsigned)free_b,
             (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT),
             (unsigned)heap_caps_get_minimum_free_size(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT),
             WiFi.status() == WL_CONNECTED ? 1 : 0, mm.linked ? 1 : 0, racechronoBleConnections(),
             (unsigned long)g_tx_stall_recoveries, (unsigned long)g_radio_restarts);
    logged_free = free_b;
    last_log = now;
  }

  // Last known speed and rpm, also when chassis CAN has gone quiet: losing CAN
  // on the move must not count as parked.
  const bool parked = received_vehicle_speed == 0 && received_vehicle_rpm < 400;
  if (free_b >= kLowBytes) {
    low_since = 0;
    warned_moving = false;
    return;
  }
  if (!parked) {
    low_since = 0;
    if (!warned_moving) LOG_WARN("mem", "only %u bytes free while driving; restart waits until parked", (unsigned)free_b);
    warned_moving = true;
    return;
  }
  if (low_since == 0) low_since = now | 1;
  if (now - low_since < kLowMs) return;
  LOG_WARN("mem", "only %u bytes free for 30 s while parked: restarting", (unsigned)free_b);
  delay(200);
  ESP.restart();
}

void loop() {
  memWatchTick();
#if OH_MEM_DIAG
  memDiagTick();
#endif
#if OH_ENABLE_WEB
  if (g_ap_dns_running) {
    g_ap_dns.processNextRequest();
  }
#endif
  mmiLinkTick();
  espnowLinkTick();
  radioTestTick();
  bleDriveTick();
  bootHistoryTick();
  delay(10);
}
