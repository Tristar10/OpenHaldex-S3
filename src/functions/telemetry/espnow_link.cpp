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

constexpr uint32_t kIntervalMs = 20;  // 50 Hz
constexpr uint8_t kBroadcast[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
bool g_ready = false;
uint16_t g_seq = 0;

void put16(uint8_t* p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
void put32(uint8_t* p, uint32_t v) {
  for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> (8 * i));
}

bool start() {
  if (esp_now_init() != ESP_OK) {
    LOG_ERROR("espnow", "esp_now_init failed");
    return false;
  }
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

void espnowLinkTick() {
#if OH_ENABLE_ESPNOW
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
  (void)esp_now_send(kBroadcast, pkt, sizeof(pkt));  // best effort, no retries
#endif
}
