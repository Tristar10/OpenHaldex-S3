# Track: runs, camera and coaching in the iPhone app

Replaces RaceChrono at an event. Status is at the end.

## At an event

0. On the course walk, take the Dragy: Track, **Record course**. Tap at the start, tap at the
   finish, and tap **Record cone** with the Dragy on each standing cone with a pointer and each slalom cone.
1. Dragy, TT-Engine and the Osmo on. Open Track, tap **Start session**. The first time,
   accept the phone on the camera's screen.
2. Drive. The lines from the walk start and end each run. Without a walk, the first run sets them.
   The camera starts as you pull up: 20 m before the start line on the first run, then 10 m around
   where the car stood for the last run. Holding brake and gas while stopped starts it too. It stops 3 s
   after the finish, or once the car stands still there. The page says RECORDING in red, or NOT RECORDING in yellow with the reason.
3. After the run the page shows the time, one thing to change next, the map and every corner.
4. **Get videos from the Osmo** under Video fetches the small copy of each run's clip. The
   first time, the app shows the camera's Wi-Fi name and password to join in Settings. Once
   it has worked, the app fetches each run's clip by itself, as soon as the camera confirms the stop. The corner buttons jump
   to each corner in the clip.

Nothing to press between runs. Add cones by hand.

## Heat

- During a session the page goes black after 90 s without a touch (60 s warm, 30 s hot), over every tab, but not in the
  first 90 s after a run or while a clip plays. A touch, a
  finished run or pulling up to staging brings it back. Cues still show. **Dark screen when not touched** turns it off.
- When iOS reports the phone as hot (`serious`), the camera's full files wait until it is cooler and the car stands in
  grid; the small copies still come. The camera may sleep meanwhile. At `critical` no video is fetched by itself. Recording always goes on.
- Both show a warning, with the charger named if it is plugged in.
- Not measured yet: how much cooler the phone stays.

## Course record mode

- Each tap records the Dragy's position at that moment. Without a position from the last second it
  records nothing and says so.
- **Drift** shows how far the position wandered in the last second: green up to 5 cm. It is saved
  with each cone, next to the accuracy the Dragy reports. Little drift isn't the same as accurate:
  the whole position can still be off by a few feet.
- A cone has two buttons, **Left** and **Right**, for the side of the car it has to be on, also in a slalom. One tap records it. The side
  can be changed in the list.
- Each cone shows the distance from the one before. In a row of cones like a slalom, it says when
  the spacing gets 3 ft or more tighter or wider. Smaller changes are taken as GPS noise; 3 ft is
  a guess until there is data from a real Dragy.
- Staging needs no tap: it is where the car stood with brake and gas held together (at least 5 bar and
  10 %), or without car data, where it last stood before the start line. The clock starts at the
  line. The run page shows the launch from staging to the line by itself.
- Going to a cone or a wall and back isn't part of the line: turns on the spot are cut out with up to 50 m on each side and
  the line is rounded there (`Core/WalkLine.swift`). Cones and walls stay where they were recorded. Real walk of
  Jan 1, 2027: 163 m walked, 111 m of course.
- A row of cones that forms a wall takes two taps: **Start wall** at its first cone, walk along it with the
  Dragy over the cones, **End wall** at its last one. The shape comes from the walk, averaged over half a
  second. Pointer cones can be recorded in between. Each run then shows how close it came to the wall.
- The lines stand where you tapped, across the first and last 10 m of the path.
- If the first run doesn't cross both lines, it sets new ones like without a walk, unless the car
  never came near the finish. The app says so.
- Distance to a cone is measured from the side of the car: the Dragy sits in the middle, and a TT
  is 1.83 m wide. GPS drifts by up to a few feet between the walk and the runs, so runs
  compare well with each other and less well with a tape measure.
- The side a cone is on is the one you recorded. Without one it comes from the runs, once it is clearer than the GPS error. The
  ideal line, the cone list and Claude use it. A run that clearly had a cone on the other side than recorded gets a warning.
- After a run, the page lists up to three cones where it was more than 2 ft wider than the best run.

## Ideal line

- `Core/IdealLine.swift` looks for the quickest line with the grip the driver already uses. A point car with
  one limit for cornering, braking and gas together, and one for how fast it changes direction. The limits come
  from the runs and are scaled until the model takes the best run's time on the best run's own line, so what it
  gains comes from the line.
- The line starts from the best run and may move up to 1 m outside the strip all runs have covered, 0.3 m without
  recorded cones. Next to a recorded cone or wall it may go up to 3 m outside, but stays clear of it by 0.3 m or
  the GPS error, whichever is more, unless a run was already closer.
- It knows no gates but the recorded ones, no bumps, no slope, no tire temperature and no Haldex. Its time is a
  calculation, not a promise.
- Without cones it needs two runs. A run with a GPS hole of more than a second is left out.
- **Ideal line** under a run lists up to three corners where the line cost 0.05 s or more and was 2 ft or more off,
  with a picture of each: the run in white, the ideal line in green, walls and cones in orange.
- The overlay shows the ideal speed at that spot and how far left or right of the line the car was (**Overlay** >
  **Ideal line**).
- It takes one to two seconds in an optimized build and far longer in a debug build, so install the Release one.

## Cues during the run

- Off until switched on under **Next run**. The Solo rules let data systems only display and record
  during a run (13.2.B), and it isn't clear that cues count. Ask the chief steward first.
- At most three, from the last run: where it lost 0.1 s or more to the best go at that section, and a
  pedal is the fix. The rest stays advice on the page. Needs two runs on the course.
- Brake (red, three fast beeps), wait (yellow, one long tone), off the brake (blue, two rising
  tones), gas (green, a sweep up). No words are spoken.
- Given about 1.5 s before the spot, from the last run's time to it and the speed now, plus the delay of
  the sound output. None when the car is more than 12 m off the line.
- The phone must be unlocked with the app open; the color covers whatever page is on.
- Each saved run lists the cues it was given.

## Test connections

Track, **Test the Dragy and the Osmo** (when no session is running) tries each device by itself,
standing still. The Osmo test records one short clip, downloads it, plays it, checks whether the phone
is online on the camera's Wi-Fi. Leaving the page deletes the
clip from the phone, never from the camera. The log it can share has every message from the devices, but no positions and no Wi-Fi password.

## Data

| Source | Link | Rate |
| --- | --- | --- |
| Dragy (DRGLT) | Bluetooth, Dragy's open protocol v0.1, u-blox NAV-PVT | 25 Hz in performance mode, else 10 Hz |
| TT-Engine | its RaceChrono service 0x1FF8, PIDs 0xFFFF0001-0006 ([RACECHRONO_BLE.md](RACECHRONO_BLE.md)) | about 16/s each |
| Osmo Action 4, 5 Pro, 6 | Bluetooth, DJI R SDK | start, stop, status |
| Osmo clips | the camera's own Wi-Fi, as worked out by [Osmosis](https://github.com/KonradIT/osmosis) | 720p copies (.LRF) |

- GPS samples carry the receiver's own time. Car packets get GPS time through the smallest
  delay seen in the last 30 s. The coach then lines up car speed and GPS speed.
- The app only ever adds PIDs to TT-Engine's list, never clears it, so RaceChrono can run
  at the same time for comparison.
- Performance mode on the Dragy is checked, not switched on. That command (06 41) writes
  permanent memory in the GPS chip. Dragy's own app does it.
- The app never changes Haldex settings from this page.

## Videos

- DJI doesn't document this part. `Core/DJIMedia.swift` follows Osmosis' notes.
- The steps: Bluetooth for the Wi-Fi name and password, join, UDP 9004 for the list of clips,
  HTTP for the file, then back to filming.
- A clip is matched to its run by length, and by the time in its name.
- After a run its 720p copy is fetched, and then the camera's full file, unless **Full quality after each run** is
  off. Videos to share use the full file when it is here. The app keeps 2 GB of the phone free.
- After a run only that run's clip is fetched. **Get videos from the Osmo** also fetches older ones.
- A corner button plays this run and, underneath, the run that was fastest in that corner, from the same
  spot on the course.
- The next run comes first: a download stops when the car leaves grid or nears the start line, so the
  camera can record again. The missing clip comes with the next fetch.
- The app asks iOS to join the camera's Wi-Fi. That only works with Apple's Hotspot Configuration entitlement
  (`com.apple.developer.networking.HotspotConfiguration`), which needs a paid team, so this project doesn't
  set it. Without it the person joins once in Settings.
- There is no known command that turns the camera's Wi-Fi off. As soon as the last file is here the app closes
  the file link, the UDP link and Bluetooth. An Action 5 then puts its Wi-Fi to sleep (Osmosis). On the first
  try with a real Action 6 the phone stayed connected.
- Sleep and wake: DJI's sleep command works on a real Action 6, and the phone was off its Wi-Fi 12 s later. An
  iPhone alone couldn't wake it. The camera listens for a broadcast ("WKP" and its own address) from a fixed
  Bluetooth address, and iOS can send neither. The same was found on an Action 5 Pro, where an ESP32 did wake it
  (github.com/retweakeverything/osmo-action-remote, docs/PROTOCOL.md; camera firmware 01.04.08.10 or later).
  So the app asks TT-Engine (`src/osmo_wake.cpp`) to send it. On Jan 1, 2027 the Action 6 ignored six broadcasts.
  DJI's Q&A says the sender must have been connected to the camera recently, and only the iPhone had been. So
  since firmware 0.1.39 the iPhone disconnects, the board connects as a remote and puts the camera to sleep, then
  sends the broadcast: twice with its connection kept, twice without. The iPhone connects again once it is awake.
- **Test sleep and wake** on the test page does this with the board. Without the board it tries the iPhone's last
  idea (the wake message for an Osmo Nano), which never worked. Only once one of them has worked does a session let the camera sleep: 20 s after the car
  stopped with the run's videos on the phone. It is woken when the ignition comes back on, when the car moves, or
  after 25 minutes, because DJI allows 30. TT-Engine sleeps about a minute after the ignition goes off and can't
  wake it then: after 25 minutes the page asks for the ignition or a tap on the Osmo's screen. If the
  camera stays asleep, the page says to tap its screen.
- The camera can stay awake between runs: on the camera's Wi-Fi, every app was online over mobile data (checked right
  after a download on iOS, with Apple's own test page).
- The camera's own storage is asked first, or the card if the last clip was on it. The other one is only
  asked when a clip is missing, because a camera without a card takes 9 s to answer.
- "Record" in photo mode takes a photo, so the app switches photo, timelapse and hyperlapse to video first.

## Video coach

- Asks Claude about up to 24 pictures from the 720p videos: the three corners that lost the most time, four pictures
  each, next to the fastest go at that corner if that run has a video. The first run on a course shows its four
  slowest corners. The run's numbers and the phone's own advice go along, but no position. So do the recorded
  cones and walls: the side of the car each is on, the corner it belongs to, and how close this run and the best one came. Claude is told that a
  recorded side is a rule of the course.
- **With an API key** it happens by itself once a new run's video is on the phone, and the advice is saved with the run.
  Model `claude-opus-5-6`, answer as JSON, about $0.20 to 0.25 a run by estimate. The page shows what each answer cost. The key is
  in the iPhone's keychain, never in the repo. Anthropic requires 30 days of data retention for this model.
- A Claude Max plan includes $100 of API credits a month, claimed under Settings > Billing on claude.ai
  (platform.claude.com/docs/en/about-claude/api-credits-for-subscribers). Apps may not sign in with a Claude plan.
- **Share with the Claude app** needs no key: one PDF with the question, the numbers and the pictures. The answer
  stays in the Claude app.
- Without signal the phone's own advice still works.
- `Core/VideoAdvice.swift` builds the request and reads the answer, `VideoCoach.swift` takes the pictures and sends it.

## Overlay

- `Core/Overlay.swift` turns a run into frames of data and those into shapes. `OverlayPainter` draws the
  shapes, the same way on the player and in exported videos. The tests write them as SVG with
  `OVERLAY_OUT=<folder>`.
- Three layouts: wide (1920 x 1080), small (the same with larger gauges, for the player on the phone) and
  vertical (1080 x 1920, video on top and gauges below it, clear of the buttons of Reels, Shorts and TikTok).
- Time and gap to the best other run at the same place on the course, rpm, gear, speed, steering, brake, gas,
  ABS, ESP, how much the Haldex locks, g-force and course map. A channel the car didn't send isn't drawn.
  The brake bar is full at the run's own highest pressure. Pink rpm starts at 6300, a guess to check.
- **Overlay** next to the player switches it off or moves it in time, for all runs: how long the camera takes
  to start after the command isn't known yet.
- **Share video** makes an MP4 from 3 s before the start to 3 s after the finish, with sound, from the 720p copy or
  from the camera's full file, which it can fetch first.

## Live page

- Opens by itself with **Start session** and covers the app (`LiveView.swift`). **Runs and coach** goes back to the Track page, **Live page** returns.
- What it shows depends on the moment. **On course:** the gap to the best run at the same place fills the screen, green ahead and red
  behind, with a bar that is full at 1 s. Smaller: the clock, the predicted time, the best run, speed. GPS, car and Osmo (filming or not) are small lights, and turn into yellow words when something is wrong.
  The best run is the one with the lowest time including 2 s per cone. The gap while driving compares the driving only; after the finish it includes the cones.
  Without an earlier run the clock takes the gap's place. **After the finish:** the time, the gap, and the cones hit, for a minute.
  **Before a run:** a sign says ready, not started (with the distance to the start line), waiting for GPS, or not counted and why, above
  the time to beat. It also says when the car passed the start line the wrong way, beside it, or too slowly.
- The map is small on purpose. A tap before a run makes it large, with cones and walls.
- A run starts when the car crosses the start line at more than 5 mph, or sets off while waiting on the line or up to
  16 ft past it. On Jan 1, 2027 a car on the line rolled over it too slowly and the whole drive was missed.
- On a short walked course a run may take as little as 5 s (walked length at 45 mph), else at least 15 s.
- The page stays lit while the car moves. **Show the live page with an example** plays a made-up run.
- `Core/LiveRun.swift` decides what to show and is tested with replayed drives. `TRACK_DAY=<unpacked Logs zip> swift test --filter RealDayTests`
  replays a real day.

## Files

`Documents/Track/<day>/` (Files app, On My iPhone, OpenHaldex): `r<ms>.json` per run with the raw
samples, `course.json` with the lines, the walked path and every cone (position, GPS accuracy, the side it
was passed on), `course_<id>.json` for an earlier course that day, `walk_course_<id>.json` with every
position from the walk, `log_<time>.txt` with everything received, in case a run
is missed. `r<ms>.csv` is written with every saved run, and `runs.csv` has one line per run of that day: time, cones,
top speed, peak g, temperatures, launch, video name. `r<ms>.mp4` is the run's 720p video, `r<ms>_full.mp4` the camera's own file.

- `log_<time>.txt` has a line per position (`G`), car packet (`C`) and event (`E`): receivers connecting, where the car data comes from,
  why a run started, ended or didn't count, what the Osmo did. The zip has a READ ME with all of this.
- The app logs every value in the six packets RaceChrono gets (`RaceChronoSetupView.swift` lists them), and `C` lines end with
  the raw bytes. Only the two coarse copies of the boost (0004 byte 4, 0005 byte 6) have no column of their own.
- The CSV has RaceChrono's v3 layout, 25 rows a second, with every channel the car sent (`Core/RunTable.swift`). Rows
  before the start line (up to 20 s, so with the launch) and after the finish have no lap number. An empty cell
  means no data at that moment.
- **Logs** on the Track page lists every day and shares one as a zip, for example with AirDrop to a Mac. The zip
  has everything but the videos. Nothing leaves the phone by itself.

## Code

`ios/OpenHaldex/Track/`. `Core/` has no iOS code and is tested by `ios/CoreTests`:

    cd ios/CoreTests && TRACK_OUT=/tmp/track swift test && TRACK_OUT=/tmp/track node --test coach.test.mjs

`TRACK_CSV_DIR=<folder>` replays RaceChrono exports and prints both times. `coach.js` is the same
file as in RaceChronoTelemetryComp `coach/`; change it there and copy it.

After adding files: `cd ios && xcodegen generate`.

## Status (2026-12-29)

- Timing: seven solo runs exported from RaceChrono, with its lines, agree within 0.024 s.
- Real Osmo Action 6 and iPhone 15 Pro Max: recording, stopping, the small copy and the full file work
  (41 MB in under 1 s, 15 s from stop to the full file), and
  sleep works. Nothing to tap once the phone had been accepted and had joined the Wi-Fi before.
- Waking a real Action 6 works on the test page since TT-Engine 0.1.39, where the board connects to the camera first
  (log of Jan 1, 2027): on the first broadcast, 4.4 s from the request until the iPhone was connected again. It had
  slept 13 s. The broadcast alone (0.1.38) didn't. Not tried yet: waking after a longer sleep, and in a session.
- A real Dragy passed the test page (same day): 24 to 29 positions a second once settled.
- Not tried yet: the video coach with a real key, a real run, or the Claude app's share menu.
- Ideal line on four solo runs of one course (RaceChrono data, no cones recorded): 1.7 s quicker than the best run, by
  the model. Not checked by driving it.
- First real course walk and drive (Jan 1, 2027): 10 cones and 4 walls recorded, car data complete, but the drive started no run
  (see Live page). Its log replayed with the start rule since then gives 39.84 s. Not driven again yet.
- Not tried yet: a run timed with the real Dragy, TT-Engine's fast feed in this app, a real event.
