# ESP-NOW forwarder to the powertrain logger (v1.1.25)

**On again since v1.1.62**, with a switch in the app (More, Wi-Fi, "Send to
TT-Engine"; stored on the board). It was off in v1.1.58-61 as a suspect in the
cockpit Wi-Fi stalls; that is still open, so the switch is there to compare.
v1.1.62 adds the app's live status to every 5th packet and receives one request:
[HALDEX_RELAY.md](HALDEX_RELAY.md).

Plan agreed with the user (2026-11-29): the powertrain logger board
(repo mqbtelemetryreader) becomes the single RaceChrono DIY device, because
RaceChrono accepts only one. OpenHaldex keeps Haldex control, the app API over
BLE and the MMI link, and forwards its decoded values over ESP-NOW.

- Code: `src/functions/telemetry/espnow_link.cpp`, ticked from `loop()`.
- One-way broadcast to FF:FF:FF:FF:FF:FF on the current Wi-Fi channel (the
  MMI hotspot's while joined), 25 Hz. The only thing received is the OHC1 request.
- Starts once the Wi-Fi radio is on (a hotspot is configured); stops if it goes off.
- Packet "OHT1", little-endian header:

| Offset | Size | Field |
| --- | --- | --- |
| 0 | 4 | `OHT1` |
| 4 | 1 | version (1) |
| 5 | 1 | entry count N (4, every 5th packet 8; max 8) |
| 6 | 2 | seq, +1 per packet |
| 8 | 4 | sender uptime ms |
| 12 + 13*i | 4 | PID (LE) |
| 16 + 13*i | 1 | data length (8) |
| 17 + 13*i | 8 | RaceChrono payload, as notified today |

  PIDs 0xFFFF0001-0004, layouts in [RACECHRONO_BLE.md](RACECHRONO_BLE.md).

## Switches

- `OH_ENABLE_RC_BLE` (default 1): 0 removes the RaceChrono DIY service
  (0x1FF8) and its telemetry task. Flip it once the powertrain board forwards
  to RaceChrono. The app API and advertising stay.
- `OH_ENABLE_ESPNOW` (default 1): used until the app's switch is touched. The
  parked radio test ([RADIO_TEST.md](RADIO_TEST.md)) sets its own state and
  returns to the stored one.

The board now advertises the API service UUID
(4f480001-0000-4c44-8000-4f70656e4844), with the name in the scan response.
The app (0.7.0+) scans for that service, and accepts a 0x1FF8-only device
only if its name starts with "OpenHaldex" (older firmware).
