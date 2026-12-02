# OpenHaldex for Android

Native Android app (Kotlin + Jetpack Compose, Android 8.0 / API 26 and up) for the
OpenHaldex-S3 controller and the TT-Engine powertrain board. It mirrors the core
of the iOS app in `../ios/OpenHaldex/`:

| Tab    | What it does |
|--------|--------------|
| Home   | Mode and effective mode, lock target and actual, speed, throttle, rpm, clutch temp, brake, steering, CAN status, presets (tap to apply) and a mode picker (`POST /api/mode {"mode":…}`). Shows the TT-Engine card when that board is connected. |
| Engine | TT-Engine live data: rpm, boost, torque (actual and requested), estimated hp (Nm × rpm / 7121), gear, temperatures, ignition timing, and knock retard for each cylinder. |
| Wi-Fi  | Sets the MMI hotspot on OpenHaldex (`/api/wifi`). The "Also set on TT-Engine" switch posts `{"ssid","pass","target":""}` to the engine board's `/api/wifi`. Also shows hotspot and MMI gauge-link status, and the bench-test target. |
| Logger | Drive logger: one CSV per session over both boards, with the same columns as `ios/OpenHaldex/DriveLogger.swift`. A foreground service keeps it recording with the screen off. Logs can be shared or deleted. |

## Build

You need:

- **JDK 17.** AGP 8.7 needs Java 17 or newer, and JDK 17 is the safe choice.
- **The Android SDK** with platform 35 and build-tools. Android Studio installs it.
  You can also install only the command-line tools and run
  `sdkmanager "platforms;android-35" "build-tools;35.0.0" "platform-tools"`.
- **`local.properties`** in this folder pointing at the SDK (Android Studio writes it for you):

  ```
  sdk.dir=/Users/<you>/Library/Android/sdk
  ```

  Or export `ANDROID_HOME` instead.

The Gradle wrapper is set to Gradle 8.10.2. If `gradle/wrapper/gradle-wrapper.jar`
is missing, either open the folder in Android Studio once, or run
`gradle wrapper --gradle-version 8.10.2` with a locally installed Gradle.

```bash
cd android
```

```bash
JAVA_HOME=$(/usr/libexec/java_home -v 17) ./gradlew assembleDebug
```

The APK is written to `app/build/outputs/apk/debug/app-debug.apk`.

Unit tests cover the BLE framing, the live-status decoders, and the CSV column count:

```bash
JAVA_HOME=$(/usr/libexec/java_home -v 17) ./gradlew testDebugUnitTest
```

## Install on a phone

1. On the phone, turn on Developer options (tap Settings → About phone → Build number seven times), then turn on **USB debugging**.
2. Plug the phone in and accept the "Allow USB debugging" prompt.
3. Install:

```bash
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

`adb` is in `<sdk>/platform-tools/`. To build and install in one step, run
`./gradlew installDebug`.

On first launch, allow **Nearby devices** (Bluetooth). On Android 8–11 the app asks
for **Location** instead, because those versions need it for BLE scanning. Also allow
**Notifications**, which the logger's ongoing notification needs. The app connects to
both boards on its own.

## How it talks to the boards

- **OpenHaldex**: service `4f480001-…-4f70656e4844`. Requests are written to `…0002`,
  replies come as notifications on `…0003`, and the live status arrives on `…0004` at 5 Hz.
  The app scans for the API service or the legacy `0x1FF8` advertisement. A
  `0x1FF8`-only device is accepted only if its name starts with `OpenHaldex`.
- **TT-Engine**: service `4f480101-…`. Requests go to `…0102`, replies come on `…0103`,
  and the live packet arrives on `…0104` at 10 Hz. If another app (for example
  RaceChrono) already holds a link to a device named `TT-Engine…`, the app connects
  to that device instead of scanning.
- **Framing** is the same as the firmware's `src/functions/net/ble_api.cpp`. Each
  packet is `[flags][bytes]`, where flags bit0 marks the first packet and bit1 the
  last. A request is `"<id> <METHOD> <path>\n<body>"` and a reply is
  `"<id> <code> <type>\n<body>"`. Writes are chunked to (ATT MTU − 3) − 1 bytes. The
  app asks for a 517-byte MTU. Only one request is in flight at a time.
- Android allows only one GATT operation at a time, so `GattLink` queues reads,
  writes and descriptor writes.

## Source map

```
app/src/main/java/com/openhaldex/app/
  ble/JsonPipe.kt       request/response framing
  ble/LiveStatus.kt     OpenHaldex live status decoder (+ mode labels)
  ble/EngineStatus.kt   TT-Engine live packet decoder (+ gear text, est. hp)
  ble/GattLink.kt       scan / connect / MTU / subscribe / op queue / reconnect
  ble/Links.kt          OpenHaldexLink and EngineLink (UUIDs, JSON helpers)
  AppModel.kt           app-wide state: links, presets, toasts
  log/DriveLogger.kt    CSV writer
  log/LoggerService.kt  foreground service + wake lock while recording
  ui/                   Compose screens and the livery theme
```

Logs are stored in the app's private `files/Logs/` folder. Use the share button to
export them.
