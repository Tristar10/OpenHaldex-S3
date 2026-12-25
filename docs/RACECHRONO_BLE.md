# RaceChrono BLE telemetry

OpenHaldex-S3 advertises a RaceChrono DIY CAN-Bus device named
`OpenHaldex-RC`. It implements the official RaceChrono BLE service and works
alongside the normal OpenHaldex Wi-Fi access point and WebUI.

## Power the controller from 12V/VIN, not USB alone

Powering the board over USB only (e.g. a laptop port during bring-up) can
brown out the moment the BLE radio initializes, even on USB ports rated for
high wattage: the board does not negotiate USB-PD, and the one-time radio
calibration burst can exceed what the USB path delivers. Power the controller
from its 12V/VIN input (vehicle or bench supply) whenever BLE is enabled. USB
can stay connected for flashing and serial logs alongside VIN power.

## Connect RaceChrono

1. Flash the application firmware and restart the controller normally.
2. In RaceChrono, open **Settings > Add other device > Add other device >
   RaceChrono DIY**.
3. Select **Bluetooth LE** and **CAN-Bus**, then select `OpenHaldex-RC`.
4. Open the active vehicle profile and add CAN-Bus channels for the values you
   want to record.

RaceChrono Pro is required for freely typed CAN-Bus equations. The controller
does not need to be paired in the phone's system Bluetooth settings.

## Easy OpenHaldex channels

For a quick setup, add channels using PID `0xFFFF0001`. The same eight-byte
packet contains all of these values:

| Channel | Unit | RaceChrono equation |
| --- | --- | --- |
| Vehicle speed | km/h | `bytesToUint(raw, 0, 2) / 100.0` |
| Engine speed | RPM | `bytesToUint(raw, 2, 2)` |
| Accelerator | % | `E * 100.0 / 255.0` |
| Requested Haldex lock | % | `F` |
| Actual Haldex lock | % | `G` |
| OpenHaldex mode | number | `H` |

Mode numbers are: Stock `0`, FWD `1`, 50:50 `2`, 60:40 `3`, 70:30 `4`,
80:20 `5`, 90:10 `6`, Speed `7`, Throttle `8`, Map `9`, and RPM `10`.

The decoded packet is intended for convenient logging. Speed currently follows
the controller's whole-km/h internal value, even though the packet and equation
allow two decimal places.

## Chassis channels

PID `0xFFFF0002` carries values the controller decodes itself (so the steering
sign is already corrected):

| Channel | Unit | RaceChrono equation |
| --- | --- | --- |
| Steering angle | deg (right +, left −) | `bytesToInt(raw, 0, 2) / 10.0` |
| Brake pressure | kPa | `bytesToInt(raw, 2, 2) * 10` (sent as 0.1 bar) |
| Haldex clutch temp | °C | `bytesToInt(raw, 4, 2)` (32767 = not read yet) |
| Gear | number | `G` |
| ABS active | 0/1 | `bitsToUint(raw, 56, 1)` |
| ESP active | 0/1 | `bitsToUint(raw, 57, 1)` |
| EDS active | 0/1 | `bitsToUint(raw, 58, 1)` |
| Reverse | 0/1 | `bitsToUint(raw, 59, 1)` |

## Wheel speeds

PID `0xFFFF0003`, all in km/h:

| Channel | RaceChrono equation |
| --- | --- |
| Wheel speed FL | `bytesToUint(raw, 0, 2) / 100.0` |
| Wheel speed FR | `bytesToUint(raw, 2, 2) / 100.0` |
| Wheel speed RL | `bytesToUint(raw, 4, 2) / 100.0` |
| Wheel speed RR | `bytesToUint(raw, 6, 2) / 100.0` |

(Before v1.1.8 the controller stopped decoding wheel speeds whenever a speed
input was mapped in Setup, which the Gen 5 defaults do, so they read 0.)

## Engine

PID `0xFFFF0004` (since v1.1.12):

| Channel | Unit | RaceChrono equation | Source |
| --- | --- | --- | --- |
| Coolant temp | °C | `A - 40` | MOTOR_07 0x640 |
| Oil temp | °C | `B - 40` | MOTOR_07 0x640 |
| Intake air temp | °C | `C - 40` | MOTOR_07 0x640 |
| Gearbox temp | °C | `D - 40` | GETRIEBE_12 0x0AE |
| Boost (gauge) | kPa | `E * 2` | MOTOR_04 0x107 |
| Oil pressure | kPa | `F * 10` (sent as 0.1 bar) | MOTOR_04 0x107 |
| Gearbox input torque | Nm | `bytesToInt(raw, 6, 2)` | GETRIEBE_12 0x0AE, DSG only |

RaceChrono's pressure channels expect kPa and do the psi/bar conversion
themselves from its unit setting, so give boost in kPa (`E * 2`); an equation
that already outputs psi gets converted a second time and reads about 7x low.
The same goes for brake and oil pressure: they are sent in 0.1 bar, so `* 10`
gives kPa. The old `/ 10.0` (bar) read 100x low in a pressure channel
(18 bar of braking showed as 0.18 bar; RaceChrono log of 24 Dec).

Gear, boost and oil pressure all come from MOTOR_04 (0x107). If all three read
0 in the car, that frame is not reaching the board's chassis bus; check for
`0x107` in CAN View.

The iPhone app can stay connected at the same time; it uses its own service
and never changes RaceChrono's channel selection.

## Log raw chassis CAN

You can also add any chassis CAN identifier as its RaceChrono PID and decode its
original eight data bytes with a normal RaceChrono equation. For example, CAN
ID `0x123` uses PID `0x123`. Only PIDs requested by RaceChrono are copied to the
BLE queue, so select the small set of PT-CAN signals needed for the session.

Raw frames are captured before OpenHaldex changes any pass-through data. Haldex
module-side frames are not sent over BLE.

## Performance and failure behavior

- The CAN bridge never calls the Bluetooth stack and never waits for telemetry.
- BLE transmission runs in a separate low-priority task on the application core.
- A full telemetry queue drops telemetry packets; it cannot delay Haldex traffic.
- Each selected PID is capped at 50 Hz. RaceChrono may request a slower rate.
- Promiscuous/allow-all mode is capped at 50 packets per second total. Specific
  PID channels are preferred for an autocross session.
- One RaceChrono BLE client is the supported configuration. A second phone can
  continue to use the OpenHaldex Wi-Fi WebUI as a dash.
- BLE reserves its radio memory before Wi-Fi starts and validates every setup step. If BLE crashes
  during startup, the following boot leaves BLE disabled so the controller and
  WebUI remain recoverable. Remove power and reconnect it to retry BLE.

## Bench test without a CAN harness

1. Connect RaceChrono to `OpenHaldex-RC` and add the OpenHaldex mode channel
   above.
2. Start a RaceChrono session and confirm the channel reads `0` in Stock mode.
3. On another device connected to the OpenHaldex Wi-Fi, change to a fixed mode.
4. Confirm the recorded mode value changes to the number in the table.
5. Keep the WebUI open and switch pages while recording. It should remain
   responsive and the controller should not restart or disconnect.

Vehicle speed, RPM, accelerator and actual lock will remain zero on a bench with
no CAN harness. Test those channels at idle before the first driving session.

## Checking a log

`/usr/bin/python3 scripts/rc_log_check.py session_..._v3.csv` (RaceChrono export,
CSV v3) prints the real update rate, dropouts and delay. Six laps from October and
November 2026, over the earlier link, give the baseline: 20.0/s without dips, rpm
17.6-18.5 new values/s, no gap of 0.25 s or more while moving, device speed
240-360 ms ahead of GPS (GPS itself is late; compare logs, not with zero).
