#pragma once

#include <stdint.h>

// ESP-NOW broadcast of the decoded telemetry (RaceChrono pseudo-PIDs
// 0xFFFF0001-0004) to the powertrain logger board, which merges them with its
// own engine values and is the RaceChrono device. Every 5th packet also carries
// the app's live status. Receives one thing: "OHC1", a request to keep Bluetooth
// on for a while (docs/HALDEX_RELAY.md). It cannot change a Haldex setting.
//
// Packet "OHT1", little-endian header:
//   0 char[4] "OHT1"   4 u8 version (1)   5 u8 entry count N (<= 8)
//   6 u16 seq          8 u32 sender uptime ms
//   12 + 13*i: u32 PID (LE), u8 length, u8 data[8] (RaceChrono payload bytes)
// Broadcast to FF:FF:FF:FF:FF:FF on the current Wi-Fi channel (the MMI
// hotspot's while joined) at 25 Hz. Needs the Wi-Fi radio on (a hotspot
// configured); starts itself once it is. While the hotspot is away, reconnect
// attempts probe only its last channel (saved in NVS), so OHT1 keeps going out
// there (channel 1 until a channel has been saved); a full scan runs about
// once a minute in case the hotspot moved.
void espnowLinkTick();  // from loop()
// Radio restarts: tear ESP-NOW down (from loop(), where it is sent) before
// the Wi-Fi driver goes off, and let it start again afterwards. Stopping Wi-Fi
// under an initialised ESP-NOW leaks its internal-RAM buffers.
void espnowLinkPause();
bool espnowLinkIsStopped();
void espnowLinkResume();
// On/off at run time, not stored (parked radio test). espnowLinkApplyStored()
// goes back to the app's switch, OH_ENABLE_ESPNOW if it was never touched; call
// it once at boot after the storage is up.
void espnowLinkSetEnabled(bool on);
void espnowLinkApplyStored();
bool espnowLinkEnabled();

struct EspnowLinkStats {
  bool ready;          // esp_now initialised
  uint8_t channel;     // radio channel the broadcast goes out on (0 = radio off)
  uint32_t sent;       // esp_now_send accepted
  uint32_t failed;     // esp_now_send refused
  int32_t lastError;   // last esp_err_t from esp_now_send (0 = none)
  uint32_t restarts;   // re-inits after repeated send errors
  uint32_t requests;   // OHC1 Bluetooth requests accepted
};
void espnowLinkGetStats(EspnowLinkStats& out);
