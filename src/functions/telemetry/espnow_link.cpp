#include "functions/telemetry/espnow_link.h"

#include <Arduino.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include <string.h>

#include "functions/config/config.h"
#include "functions/net/ble_api.h"
#include "functions/storage/filelog.h"
#include "functions/storage/storage.h"
#include "functions/telemetry/ble_drive.h"
#include "functions/telemetry/racechrono_ble.h"

#ifndef OH_ENABLE_ESPNOW
#define OH_ENABLE_ESPNOW 1
#endif

namespace {

constexpr uint32_t kIntervalMs = 40;  // 25 Hz (TT-Engine forwards at up to 20 Hz anyway)
constexpr uint8_t kLiveEvery = 5;      // packets: live status at 5 Hz, like the app's own link
constexpr uint32_t kLivePid = 0xFFFF0081UL;  // ..0084, 8 bytes each
constexpr size_t kLiveBlock = 32;
constexpr uint32_t kRepeatMs = 3500;   // same OHC1 id within this: a repeat
constexpr uint8_t kBroadcast[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
bool g_ready = false;
volatile bool g_pause = false;
volatile bool g_enabled = false;  // espnowLinkApplyStored() at boot
uint16_t g_seq = 0;
uint32_t g_sent = 0;
uint32_t g_failed = 0;
int32_t g_last_err = 0;
uint32_t g_restarts = 0;
uint32_t g_fail_streak = 0;
// One frame in flight at a time: the next send waits for the driver's send
// callback (or 200 ms), so a busy radio cannot pile frames into the Wi-Fi
// TX buffers in internal RAM (that ran the heap out: ESP_ERR_ESPNOW_NO_MEM).
volatile bool g_in_flight = false;
volatile uint32_t g_in_flight_ms = 0;

// OHC1 as received on the Wi-Fi task, taken over in loop(). id 0 = none.
portMUX_TYPE g_rx_lock = portMUX_INITIALIZER_UNLOCKED;
uint8_t g_rx_id = 0;
uint8_t g_rx_seconds = 0;
uint8_t g_last_id = 0;
uint32_t g_last_id_ms = 0;
uint32_t g_requests = 0;

void onReceive(const esp_now_recv_info_t*, const uint8_t* d, int len) {
  if (len < 12 || memcmp(d, "OHC1", 4) != 0 || d[4] != 1 || d[5] != 1 || d[6] == 0) return;
  portENTER_CRITICAL(&g_rx_lock);
  g_rx_id = d[6];
  g_rx_seconds = d[7];
  portEXIT_CRITICAL(&g_rx_lock);
}

void handleRequest(uint32_t now) {
  portENTER_CRITICAL(&g_rx_lock);
  const uint8_t id = g_rx_id, seconds = g_rx_seconds;
  g_rx_id = 0;
  portEXIT_CRITICAL(&g_rx_lock);
  if (id == 0 || (id == g_last_id && now - g_last_id_ms < kRepeatMs)) return;
  g_last_id = id;
  g_last_id_ms = now;
  g_requests++;
  bleDriveLease(seconds);
}

void onSent(const esp_now_send_info_t*, esp_now_send_status_t) { g_in_flight = false; }

void put16(uint8_t* p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
void put32(uint8_t* p, uint32_t v) {
  for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i));
}

bool start() {
  if (esp_now_init() != ESP_OK) {
    LOG_ERROR("espnow", "esp_now_init failed");
    return false;
  }
  esp_now_register_send_cb(onSent);
  esp_now_register_recv_cb(onReceive);
  g_in_flight = false;
  esp_now_peer_info_t peer = {};
  memcpy(peer.peer_addr, kBroadcast, 6);
  peer.channel = 0;  // follow the current Wi-Fi channel
  peer.ifidx = WIFI_IF_STA;
  peer.encrypt = false;
  if (esp_now_add_peer(&peer) != ESP_OK) {
    LOG_ERROR("espnow", "broadcast peer add failed");
    esp_now_deinit();
    return false;
  }
  LOG_INFO("espnow", "OHT1 broadcast ready");
  return true;
}

}  // namespace

void espnowLinkPause() { g_pause = true; }
bool espnowLinkIsStopped() { return !g_ready; }
void espnowLinkResume() { g_pause = false; }
void espnowLinkSetEnabled(bool on) { g_enabled = on; }
void espnowLinkApplyStored() { g_enabled = storageGetEspnowEnabled(OH_ENABLE_ESPNOW != 0); }
bool espnowLinkEnabled() { return g_enabled; }

void espnowLinkTick() {
  if (g_pause || !g_enabled) {
    if (g_ready) {
      esp_now_deinit();
      g_ready = false;
      g_in_flight = false;
    }
    return;
  }
  static uint32_t next_ms = 0;
  const uint32_t now = millis();
  handleRequest(now);
  if ((int32_t)(now - next_ms) < 0) return;
  next_ms = now + kIntervalMs;

  // ESP-NOW rides on the Wi-Fi radio, which is only on with a hotspot set.
  if ((WiFi.getMode() & WIFI_MODE_STA) == 0) {
    if (g_ready) {
      esp_now_deinit();
      g_ready = false;
    }
    next_ms = now + 1000;
    return;
  }
  if (!g_ready) {
    g_ready = start();
    if (!g_ready) {
      next_ms = now + 5000;
      return;
    }
  }

  if (g_in_flight && (now - g_in_flight_ms) < 200) {
    return;  // previous frame still queued in the driver
  }

  uint32_t pids[4];
  uint8_t data[4][8];
  racechronoBuildDecoded(pids, data);

  static uint8_t live_in = 0;
  const bool with_live = live_in == 0;
  const uint8_t entries = with_live ? 8 : 4;

  uint8_t pkt[12 + 13 * 8];
  const size_t pkt_len = 12 + 13 * entries;
  memcpy(pkt, "OHT1", 4);
  pkt[4] = 1;
  pkt[5] = entries;
  put16(pkt + 6, g_seq++);
  put32(pkt + 8, now);
  for (int i = 0; i < 4; i++) {
    uint8_t* e = pkt + 12 + 13 * i;
    put32(e, pids[i]);
    e[4] = 8;
    memcpy(e + 5, data[i], 8);
  }
  if (with_live) {
    uint8_t block[kLiveBlock] = {};
    bleApiBuildLive(block);
    const uint8_t lease = bleDriveLeaseLeft();
    block[27] = (bleDriveSilent() ? 0 : 0x01) | (lease ? 0x02 : 0) | (bleApiLiveSubscribers() > 0 ? 0x04 : 0);
    block[28] = lease;
    block[29] = g_last_id;
    for (int i = 0; i < 4; i++) {
      uint8_t* e = pkt + 12 + 13 * (4 + i);
      put32(e, kLivePid + i);
      e[4] = 8;
      memcpy(e + 5, block + 8 * i, 8);
    }
  }
  // Best effort, no retries. A long run of refusals (e.g. ESP-NOW torn down
  // under us by a Wi-Fi restart) re-initialises it.
  g_in_flight = true;
  g_in_flight_ms = now;
  const esp_err_t err = esp_now_send(kBroadcast, pkt, pkt_len);
  if (err == ESP_OK) {
    live_in = with_live ? kLiveEvery - 1 : live_in - 1;  // a refused one is tried again
    g_sent++;
    g_fail_streak = 0;
  } else {
    g_in_flight = false;
    g_failed++;
    g_last_err = (int32_t)err;
    // Out of memory is the heap, not ESP-NOW: a re-init would not help.
    if (err != ESP_ERR_ESPNOW_NO_MEM && ++g_fail_streak >= 50) {  // ~2 s
      LOG_WARN("espnow", "send failing (err=0x%x), restarting ESP-NOW", (unsigned)err);
      esp_now_deinit();
      g_ready = false;
      g_fail_streak = 0;
      g_restarts++;
    }
  }
}

void espnowLinkGetStats(EspnowLinkStats& out) {
  out.ready = g_ready;
  uint8_t ch = 0;
  wifi_second_chan_t second;
  if ((WiFi.getMode() & WIFI_MODE_STA) != 0 && esp_wifi_get_channel(&ch, &second) != ESP_OK) ch = 0;
  out.channel = ch;
  out.sent = g_sent;
  out.failed = g_failed;
  out.lastError = g_last_err;
  out.restarts = g_restarts;
  out.requests = g_requests;
}
