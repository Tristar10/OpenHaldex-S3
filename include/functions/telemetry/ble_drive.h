#pragma once

#include <stdint.h>

// Bluetooth silent while driving. Any Bluetooth activity on this chip, even
// one advert a second, holds the cockpit's Wi-Fi frames back for over half of
// every 102.4 ms beacon period (docs/RADIO_TEST.md, car test 2026-12-16).
//   silent: moving (>= 5 km/h for 3 s) while the cockpit link is up
//   on:     standing at idle for 20 s (<= 1 km/h, < 1300 rpm, so not at most
//           traffic lights or while staging a launch), no chassis CAN, or the
//           cockpit link (acks from the head unit) down for 30 s, long enough
//           to leave a Wi-Fi stall alone
// The app can ask for Bluetooth while driving, through TT-Engine and ESP-NOW
// (docs/HALDEX_RELAY.md): it stays on for the length of that lease.
// In between the state is kept. Mode, lock and presets still work from the
// cockpit. OH_BLE_SILENT_DRIVING=0 turns the rule off.
void bleDriveTick();  // from loop()
bool bleDriveSilent();
// From loop(). 0 ends the lease; capped at 30 s.
void bleDriveLease(uint8_t seconds);
uint8_t bleDriveLeaseLeft();  // seconds, rounded up
