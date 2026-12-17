#!/usr/bin/env python3
"""Start the parked radio test (docs/RADIO_TEST.md) and log the board's output.

  radio_test.py run|runany|hold|stop|watch [--port /dev/cu...] [--out file]

Needs pyserial (PlatformIO's python has it). Opening the port does not reset
the board.
"""
import argparse
import datetime
import sys
import time

import serial
import serial.tools.list_ports

CMD = {"run": "TEST RUN", "runany": "TEST RUN ANY", "hold": "TEST HOLD", "stop": "TEST STOP", "watch": None}

ap = argparse.ArgumentParser()
ap.add_argument("what", choices=CMD)
ap.add_argument("--port")
ap.add_argument("--out")
a = ap.parse_args()

# Found by serial number, the port name differs between firmware versions.
ports = [a.port] if a.port else [p.device for p in serial.tools.list_ports.comports()
                                  if (p.serial_number or "").replace(":", "").upper() == "E8F60A8DC7A0"]
if len(ports) != 1:
    sys.exit(f"OpenHaldex port not found (saw {ports or 'none'}); give --port")
out = a.out or f"radio_test_{datetime.datetime.now():%Y%m%d_%H%M%S}_{a.what}.log"

s = serial.Serial()
s.port, s.baudrate, s.timeout = ports[0], 115200, 0.2
s.dtr, s.rts = True, True  # both on: never the pattern that resets the chip
s.open()
print(f"logging to {out}")
if CMD[a.what]:
    s.write(("\n" + CMD[a.what] + "\n").encode())

stop_at = time.time() + 5 if a.what == "stop" else None
buf = b""
code = 0
try:
    with open(out, "w") as f:
        done = False
        while not done and (stop_at is None or time.time() < stop_at):
            buf += s.read(4096)
            *lines, buf = buf.split(b"\n")
            for raw in lines:
                line = raw.decode("utf-8", "replace").rstrip("\r")
                f.write(f"{datetime.datetime.now():%H:%M:%S.%f} {line}\n")
                if "[TEST]" in line:
                    print(line, flush=True)
                if line.startswith("[TEST] REFUSED") and CMD[a.what]:
                    done, code = True, 1
                if line.startswith("[TEST] DONE") and a.what != "watch":
                    done = True
            f.flush()
except KeyboardInterrupt:
    pass
except serial.SerialException as e:
    sys.exit(f"board disconnected: {e}")
sys.exit(code)
