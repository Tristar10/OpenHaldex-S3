#include "functions/telemetry/espnow_link.h"

#include <Arduino.h>
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include <string.h>

#include "functions/config/config.h"
#include "functions/storage/filelog.h"
#include "functions/telemetry/racechrono_ble.h"

#ifndef OH_ENABLE_ESPNOW
#define OH_ENABLE_ESPNOW 1
#endif

namespace {

constexpr uint32_t kIntervalMs = 40;  // 25 Hz (TT-Engine forwards at up to 20 Hz anyway)
constexpr uint8_t kBroadcast[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
bool g_ready = false;
volatile bool g_pause = false;
volatile bool g_enabled = OH_ENABLE_ESPNOW != 0;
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

  uint8_t pkt[12 + 13 * 4];
  memcpy(pkt, "OHT1", 4);
  pkt[4] = 1;
  pkt[5] = 4;
  put16(pkt + 6, g_seq++);
  put32(pkt + 8, now);
  for (int i = 0; i < 4; i++) {
    uint8_t* e = pkt + 12 + 13 * i;
    put32(e, pids[i]);
    e[4] = 8;
    memcpy(e + 5, data[i], 8);
  }
  // Best effort, no retries. A long run of refusals (e.g. ESP-NOW torn down
  // under us by a Wi-Fi restart) re-initialises it.
  g_in_flight = true;
  g_in_flight_ms = now;
  const esp_err_t err = esp_now_send(kBroadcast, pkt, sizeof(pkt));
  if (err == ESP_OK) {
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
}
