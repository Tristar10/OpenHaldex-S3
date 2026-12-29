# Track: runs, camera and coaching in the iPhone app

Replaces RaceChrono at an event. Status is at the end.

## At an event

1. Dragy, TT-Engine and the Osmo on. Open Track, tap **Start session**. The first time,
   accept the phone on the camera's screen.
2. Drive. The first run sets the start and finish lines. After that, the lines start and
   end each run. The camera records from the start line to 3 s after the finish.
3. After the run the page shows the time, one thing to change next, the map and every corner.

Nothing to press between runs. Add cones by hand.

## Data

| Source | Link | Rate |
| --- | --- | --- |
| Dragy (DRGLT) | Bluetooth, Dragy's open protocol v0.1, u-blox NAV-PVT | 25 Hz in performance mode, else 10 Hz |
| TT-Engine | its RaceChrono service 0x1FF8, PIDs 0xFFFF0001-0006 ([RACECHRONO_BLE.md](RACECHRONO_BLE.md)) | about 16/s each |
| Osmo Action 4, 5 Pro, 6 | Bluetooth, DJI R SDK | start, stop, status |

- GPS samples carry the receiver's own time. Car packets get GPS time through the smallest
  delay seen in the last 30 s. The coach then lines up car speed and GPS speed.
- The app only ever adds PIDs to TT-Engine's list, never clears it, so RaceChrono can run
  at the same time for comparison.
- Performance mode on the Dragy is checked, not switched on. That command (06 41) writes
  permanent memory in the GPS chip. Dragy's own app does it.
- The app never changes Haldex settings from this page.

## Files

`Documents/Track/<day>/` (Files app, On My iPhone, OpenHaldex): `r<ms>.json` per run with the raw
samples, `course.json` with the lines, `log_<time>.txt` with everything received, in case a run
is missed. Sharing a run gives RaceChrono's CSV v3 layout.

## Code

`ios/OpenHaldex/Track/`. `Core/` has no iOS code and is tested by `ios/CoreTests`:

    cd ios/CoreTests && TRACK_OUT=/tmp/track swift test && TRACK_OUT=/tmp/track node --test coach.test.mjs

`TRACK_CSV_DIR=<folder>` replays RaceChrono exports and prints both times. `coach.js` is the same
file as in RaceChronoTelemetryComp `coach/`; change it there and copy it.

After adding files: `cd ios && xcodegen generate`.

## Status (2026-12-29)

- Timing: seven solo runs exported from RaceChrono, with its lines, agree within 0.024 s.
- Not tried yet: a real Dragy, TT-Engine's fast feed in this app, a real Osmo, a real event.
- Not built yet: downloading clips from the camera.
- A sleeping camera can't be woken: iOS doesn't allow the broadcast DJI's remotes use.
