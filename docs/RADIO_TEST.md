# Parked radio test (v1.1.60)

Finds out why cockpit frames arrive in bunches about every 102 ms, by changing
only OpenHaldex's Bluetooth and ESP-NOW use in timed steps. Started over USB
serial, never by itself. Nothing is stored: any reset returns to normal. Haldex
control is not touched. Car parked, engine idling.

`python3 scripts/radio_test.py run` (or `hold`, `stop`, `watch`) sends the
command and saves everything the board prints. `run` ends by itself after
about 4.5 min; `hold` logs until Ctrl-C, which leaves the board in the hold.

| Serial line | What it does |
| --- | --- |
| `TEST RUN` | steps A1-A6, then normal. Refused unless the cockpit link is up and the app is connected |
| `TEST RUN ANY` | the same without that check |
| `TEST HOLD` | Bluetooth silent (as A4) until `TEST STOP`, a reset, or 45 min |
| `TEST STOP` | back to normal now |

| Step (ch 45) | Bluetooth | ESP-NOW | Wait, then measure |
| --- | --- | --- | --- |
| 1 A1-normal | normal, app connected | off | 3 + 40 s |
| 2 A2-adv | adverts every 100-200 ms, nobody connected | off | 3 + 40 s |
| 3 A3-slowadv | one advert a second, nobody connected | off | 3 + 40 s |
| 4 A4-silent | no adverts, no connections | off | 3 + 40 s |
| 5 A5-espnow | as A4 | 25 Hz broadcasts | 3 + 40 s |
| 6 A6-normal | as A1 (the app has to reconnect) | off | 15 + 40 s |
| 7 HOLD-silent | as A4 | off | 3 s, then 30 s windows |

In A2-A4 the adverts are non-connectable, so the app cannot reconnect. The
Bluetooth controller stays initialised throughout, also in A4.

## Output

Lines start with `[TEST]`; all but CHANGE, DONE and the replies to commands
also go to the board log (tag `radiotest`).

- `CHANGE to <step> at ms=` the radio was switched; counting starts after the wait.
- `BEGIN` / `END <step> step= seq= ms= ...`: `seq` is the last TTG1 sequence
  number sent, `ms` is board uptime, the same clock as channel 60. Frames after
  BEGIN's seq up to END's seq belong to the step.
- `STATS`: `send_dt_ms` and `rtt_ms` are min/avg/max. `acked` can be a few
  below `sends`: acks still on their way at END are not counted.
- `RTTHIST_MS`: round trips per bin, `<15` = under 15 ms, `<20` = 15-20 ms, ...
- `RTT_BY_BEACON_PHASE_MS`: average round trip (count) for frames sent in each
  eighth of the hotspot's 102.4 ms beacon period. Uneven = tied to the beacon.
  `tsf=0` = the hotspot clock was not available.

Code: `src/functions/diag/radio_test.cpp`.

## Result (car, 2026-12-16)

| Step | RTT avg ms | under 15 ms |
| --- | --- | --- |
| A1 normal, app connected | 28.8 | 45 % |
| A2 adverts 100-200 ms | 28.8 | 45 % |
| A3 one advert a second | 29.2 | 45 % |
| A4 silent | 13.9 | 84 % |
| A5 silent + ESP-NOW | 11.9 | 94 % |
| A6 normal again | 28.2 | 46 % |

With any Bluetooth activity, frames sent after the first ~38 ms of a beacon
period wait until its end. Silent, the round trip is flat across the period.
The car started moving partway through; A6 still matched A1. No drops in any
step, so this says nothing about the 4-5 s stalls.

Since v1.1.61 Bluetooth is silent while driving
(`src/functions/telemetry/ble_drive.cpp`). Since v1.1.67: off after 3 s with
the engine running or at 5 km/h or more; on only while the app's lease runs
(through TT-Engine), after 20 s standing with the engine off, or without
chassis CAN. The cockpit link plays no part (until v1.1.66 a link down for 30 s
turned it on, and it only went silent with the link up). If TT-Engine fails,
switch the engine off to reach OpenHaldex. The board log (tag
`bledrive`) has each change with its uptime, the same clock as channel 60.
