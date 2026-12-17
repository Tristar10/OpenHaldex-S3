#pragma once

#include <driver/twai.h>

// Starts the RaceChrono BLE DIY service. BLE telemetry runs independently from
// the CAN bridge and is intentionally best-effort: a full telemetry queue drops
// data instead of delaying chassis-to-Haldex traffic.
void racechronoBleInit();
// True while RaceChrono frames are queued; the app API yields to them.
bool racechronoBleBacklog();
// BLE centrals connected now (app, RaceChrono). Diagnostics only.
int racechronoBleConnections();
// Connection interval of the first central in ms, 0 if none.
float racechronoBleConnIntervalMs();

// Radio test only (functions/diag/radio_test.h); not stored. All but Normal
// drop the connected centrals and accept none. The adverts are then
// non-connectable, so the app cannot keep reconnecting during a step.
enum class BleRadioMode : uint8_t {
  Normal = 0,     // connectable adverts every 100-200 ms, none while connected
  AdvertiseOnly,  // same interval, nobody connected
  AdvertiseSlow,  // one advert a second, nobody connected
  Silent,         // no adverts, no connections; the controller stays up
};
bool racechronoBleSetRadioMode(BleRadioMode mode);

// Offers an unmodified chassis CAN frame to the RaceChrono filter. This call is
// non-blocking and performs no BLE work on the CAN task/core.
void racechronoBleSubmitChassisFrame(const twai_message_t& frame);

// The four decoded packets (0xFFFF0001-0004, layouts in docs/RACECHRONO_BLE.md)
// as RaceChrono would get them. Used by the ESP-NOW forwarder.
void racechronoBuildDecoded(uint32_t pids[4], uint8_t data[4][8]);
