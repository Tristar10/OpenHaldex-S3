# One phone connection: OpenHaldex through TT-Engine

Plan agreed with the user on 2026-12-16. Status is at the end of this file.

## Goal

    OpenHaldex --ESP-NOW OHT1--> TT-Engine --Bluetooth--> RaceChrono and the app
    OpenHaldex <--ESP-NOW OHC1-- TT-Engine <--Bluetooth-- app: "I need OpenHaldex"
    OpenHaldex <------------ Bluetooth, only while asked ------------> app

1. OpenHaldex's Bluetooth is silent while the engine runs (v1.1.63), because any Bluetooth
   activity on that chip bunches the cockpit frames (RADIO_TEST.md).
2. The phone talks to TT-Engine only. Haldex live values reach RaceChrono and
   the app through it.
3. Changing something on OpenHaldex works at any time, also while driving: the
   app asks TT-Engine, TT-Engine wakes OpenHaldex's Bluetooth, the app connects
   to it directly, and it goes silent again afterwards.
4. TT-Engine's ECU polling and its cockpit channels and rates do not change.

## OHT1 addition (OpenHaldex to TT-Engine)

ESPNOW_LINK.md describes the packet. Every 5th packet (5 Hz) has 8 entries
instead of 4. The four extra entries have PIDs 0xFFFF0081-0084 and carry one
32-byte block, 8 bytes each, always together in one packet. Receivers before
TT-Engine v0.1.32 ignore unknown PIDs. They are never sent to RaceChrono.

| Block byte | Value |
| --- | --- |
| 0-26 | the app's live status v1, as characteristic 4f480004 (`ble_api.cpp`) |
| 27 | bit 0 OpenHaldex Bluetooth on, bit 1 wake lease running, bit 2 an app is connected directly |
| 28 | lease seconds left |
| 29 | id of the last accepted OHC1 request (0 = none since boot) |
| 30-31 | 0 |

## OHC1 (TT-Engine to OpenHaldex)

12 bytes, unicast to the MAC the last OHT1 came from (unicast is acknowledged
and repeated by the radio; a broadcast is not), on the current channel.

| Offset | Size | Field |
| --- | --- | --- |
| 0 | 4 | `OHC1` |
| 4 | 1 | version (1) |
| 5 | 1 | command: 1 = Bluetooth lease |
| 6 | 1 | request id, 1-255, random at boot, +1 per app request, skips 0 |
| 7 | 1 | lease seconds, 0 = end now, OpenHaldex caps it at 30 |
| 8 | 4 | 0 |

TT-Engine always sends at least once, at once, and repeats every 250 ms until
block byte 29 equals the id, for 3 s at most. The same id again within 3.5 s is
taken as a repeat and does not restart the lease. OpenHaldex accepts nothing else over ESP-NOW. OHC1 can only
switch its Bluetooth on for a while; it cannot change a Haldex setting.

## TT-Engine app API

- `POST /api/haldex/bluetooth` body `{"seconds":20}` (0 ends the lease). Answers
  at once: `{"ok":true,"id":7}`, or 503 `{"error":"OpenHaldex not heard"}` if no
  OHT1 arrived for 3 s.
- Live characteristic 4f480104: 64 bytes instead of 31, still layout 1, still one
  notification at 10 Hz. Bytes 0-30 unchanged. Byte 31 = age of the block in 20 ms
  steps (254 = 5.08 s or more, 255 = none since boot). Bytes 32-63 = the block.
- `openhaldex` in `/api/status` adds `relayAgeMs`, `wakeRequests`, `wakeAcked`,
  `wakeLastMs` (request to acknowledgement).

## Rules in the app

- App 0.9.18: no scan for and no link to OpenHaldex unless one of the Haldex tabs
  is open or a change is being sent. Exception: no relayed values for 20 s (10 s
  without TT-Engine). Before, it connected whenever it saw OpenHaldex advertise.
- Haldex values come from the direct link if it is there, else from the block
  while it is younger than 2 s.
- The Modes, Setup and Diagnostics tabs keep a 20 s lease, renewed every 5 s,
  while open and the phone is unlocked. Home does not: it shows relayed values,
  and a tap on a mode or preset wakes OpenHaldex, sends it, and lets go.
- Fallback without TT-Engine: OpenHaldex turns Bluetooth on by itself after 20 s
  standing with the engine off (until v1.1.62: at idle). Nothing else turns it
  on: since v1.1.67 the cockpit link no longer does (until v1.1.66 a link down
  for 30 s turned it on with the engine running). If TT-Engine fails, switch
  the engine off to reach OpenHaldex.

## Decisions and reasons

| Question | Decision | Why |
| --- | --- | --- |
| Relay every setting over ESP-NOW, or wake Bluetooth? | Wake Bluetooth | Every page already works over the direct link. A relay needs fragments, retries and its own error handling, and settings replies are several kB. |
| Does Home keep Bluetooth awake? | No | It is the default page. With the phone in a mount the cockpit would be choppy for the whole drive. |
| Longer live packet or a second characteristic? | Longer packet | Same number of notifications, so no extra radio slots or task wake-ups on TT-Engine. |
| May Bluetooth slow the ECU polling? | `udsPoll` gets priority 3, above `rcBle` (2) | Polling always goes first. TT-Engine counts answers/s with and without the app, so this can be checked. |
| What if ESP-NOW brings the 4-5 s stalls back? | Switch in the app (stored on the board) | On and off can be compared on one drive, without a laptop. |
| First an hour of driving with ESP-NOW off? | No, straight to on | The radio test showed no loss of smoothness with it (94 % under 15 ms), and the switch gives the comparison later without an extra drive. |
| How does the app know a request arrived? | It waits for OpenHaldex to connect, 12 s at most | A connection is the proof that counts. TT-Engine's acknowledgement is only for its own repeats and for the status page. |
| Phone locked or app killed while Bluetooth is awake? | The lease runs out after 20 s | OpenHaldex goes silent by itself; nobody has to switch it off. |
| Edit presets from the app's saved list? | No, only apply them | Saving an old list could overwrite newer presets on the board. |
| Who decides when to install? | Claude, as soon as the board and phone are plugged in and the car is parked | The user said on 2026-12-16 to decide and document instead of asking. Parked is checked first because flashing stops Haldex control for a moment. |
| Flash everything or only the firmware? | Only the firmware (`flash.py --firmware-only`) | Done 2026-12-17 11:10, engine off. The stored files had not changed since v1.1.60, so this kept the maps and logs. The flasher now follows a board by its serial number because both boards were plugged in. |
| Silent only on the move, or whenever the engine runs? | Whenever it runs (v1.1.63) | Drive of 2026-12-17: OpenHaldex's radio jammed three times (one 37 s cockpit outage), each time with Bluetooth on next to ESP-NOW and the cockpit link, none in about 9 min with it silent. Too few to prove the cause, but parked silence costs nothing because the app can wake Bluetooth through TT-Engine. |
| How long to wait after a jam before restarting the radio? | 8 s instead of 30 s (v1.1.63) | Rejoining did not cure the jam that was seen through to the end; the restart did within about 2 s. Each jam costs about 9 KB of internal RAM for good (36, 27, 17 KB), still unsolved. |
| Free internal RAM for the radio? | Yes, v1.1.64 and v1.1.65 | CAN viewer history to PSRAM (15 KB), chip's own USB port instead of TinyUSB (22 KB), NimBLE host buffers really in PSRAM (the setting had been overridden by the framework, see `include/oh_sdkconfig.h`). Margin for recovering from a jam; not shown to prevent one. |
| Should a lost cockpit link wake Bluetooth? | No (v1.1.67) | Agreed by the user on 2027-01-01 via TT-Engine's chat: Bluetooth wakes only on request. With the link down for 30 s it came on while driving, and without the link it never went silent. Cost: if TT-Engine fails, the engine must be off to reach OpenHaldex. |
| Encrypt OHC1? | No | The worst a stranger in radio range can do is keep Bluetooth on. Settings still need the paired link. |

## Known limits

- The cockpit is less smooth while OpenHaldex's Bluetooth is awake.
- TT-Engine uses one radio for Bluetooth, the cockpit and ESP-NOW. Broadcast OHT1
  frames can be lost while its Bluetooth is busy; `lost` in its status counts them.

## Status (2026-12-16, night)

| Part | Version | State |
| --- | --- | --- |
| OpenHaldex | v1.1.62 | Built and pushed. Simulated on the Mac: driving rule, leases, lost phone, clock rollover. |
| TT-Engine | v0.1.32 (38690b2) | Built and pushed by its session. Its packet code is checked against ours. |
| App | 0.9.17 | Built and pushed. Wake and release logic run against a fake car; pages checked in the simulator. |

Nothing of this has run on the boards or in the car yet.

Install all three together. Any mix still works, without the new parts: an
old TT-Engine ignores the extra entries, and an old app ignores the longer
live packet.

## Car test results (2026-12-17, v1.1.62 and TT-Engine v0.1.32)

- Works: silent on the move every time, round trip about 28 -> 11 ms; OHC1
  accepted in about 80 ms; no effect on ECU polling seen.
- ESP-NOW loss about 5 % outside the outage.
- Opening the app while parked connected it to both boards at once. TT-Engine
  restarted within seconds of that, and OpenHaldex jammed about 15 s after the app
  had left. Cause of both unproven; 0.9.18 removes the direct connection.
- Not tested: changing settings on the move; RaceChrono never connected.

## Car test

Parked, ignition on:

1. Home says "Live via TT-Engine", not "OpenHaldex". TT-Engine status in the app:
   `openhaldex` has `linked` = yes and a small `relayAgeMs`.
2. Change a mode, a preset and the lock once each from the cockpit's wheel
   pop-up, so the board log and the head unit log can be compared.

Driving (a passenger uses the phone, or stop first):

3. About 5 s after moving off, Home says "Live via TT-Engine" and the values
   keep moving. The cockpit should be as smooth as on 2026-12-16.
4. Tap a preset on Home. Expected: "Waking OpenHaldex...", done in about 2-4 s.
   The cockpit may be choppy for about 10 s.
5. Open Modes for 30 s, then go back to Home. Choppy while open, smooth after.
6. Drive normally for as long as possible, with RaceChrono connected for part of
   it. Note the time of any dropout.

If 4-5 s dropouts come back: More, Wi-Fi, "Send to TT-Engine" off, and keep
driving for a while to compare.

Afterwards, before switching off: the app's Engine, "ECU over OBD" page (answers/s by
Bluetooth use) and TT-Engine status (`lost`, `wakeRequests`, `wakeAcked`).

### Decision 2026-12-17: Bluetooth on the 1M PHY only (v1.1.66)

- **Cause found on TT-Engine:** its step log showed the iPhone switching the link to the 2M PHY, then about 0.6 s later an interrupt watchdog reset on CPU0 with the BT controller task running. The panic handler froze while writing the core dump, which is why both boards' dumps stayed empty.
- **Why it applies here:** OpenHaldex uses the same chip, framework and NimBLE version, and asked for 2M explicitly. Its 3 December interrupt-watchdog reset happened as the app connected.
- **Decision:** allow 1M only (`setDefaultPhy(1M, 1M)` in `racechrono_ble.cpp`). The app needs a few hundred bytes/s, and RaceChrono now reads TT-Engine, so the slower PHY costs nothing that matters. Built before TT-Engine's phone test finished, so it can be flashed at the next park; the 2M preference was only for throughput we no longer use.
- **Check:** at least 10 direct app connections while parked with no reset (boot history), then a drive.

### Drive 2026-12-17 16:44-16:55 (OpenHaldex v1.1.65, TT-Engine v0.1.36, app 0.9.18)

- **OpenHaldex:** no restart, no radio stall (ESP-NOW 0 failed sends all drive, including during cockpit drops), free internal RAM about 101 KB throughout, no BLE notify errors. Bluetooth silent while the engine ran.
- **TT-Engine:** no restart; ESP-NOW from OpenHaldex linked throughout, longest gap 186 ms, loss about 11 % (5 % earlier today); relay age over 1 s once (1321 ms at 16:55:38).
- **Cockpit drops, seen on both boards at the same moments:** 16:46:56 as the engine stopped (head unit stopped acking, both STAs stayed joined, about 5-10 s); 16:47:38 as the engine restarted (OpenHaldex's STA dropped, TT-Engine's stayed joined; about 18-20 s); 16:55:35 after engine off when parked (both STAs dropped, about 6-15 s). Conclusion: car side (head unit / hotspot reacting to engine stop and start), not the boards' radio.
- **Not covered:** repeated app connects while moving (the app stayed connected all drive), RaceChrono, a drive over 20 minutes, the 1M-only Bluetooth build on OpenHaldex (v1.1.66, not yet flashed).
