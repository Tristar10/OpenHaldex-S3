#!/usr/bin/python3
"""How good is the CAN/BLE data in a RaceChrono log?

Usage: /usr/bin/python3 scripts/rc_log_check.py session_..._v3.csv [more.csv ...]
Export in RaceChrono: session -> Export -> CSV v3.

The export has one row per sensor event and fills every channel in between its
own samples with a straight line. So a real sample shows as a bend, and a
dropout as one long straight line. Per log this prints:
  rate    samples/s RaceChrono counted for the device (its own number)
  new/s   bends per second in each changing channel = values that really changed
  pause   longest time one channel stood still while moving. Normal for gear or
          temperatures; for speed and steering it means that source stopped, even
          if the other channels went on (Haldex values reach TT-Engine by ESP-NOW)
  gaps    stretches where no channel of the device bent, while moving
  delay   device speed against GPS speed (+ = device data arrives later). GPS
          has its own delay, so compare logs with the same GPS, not with zero.
  drift   the same delay, first third against last third of the log
"""
from __future__ import annotations

import csv
import sys

import numpy as np

GAP_S = 0.25          # 5 samples at 20 Hz
MOVING_MS = 5 / 3.6


def load(path):
    with open(path, newline="", encoding="utf-8-sig") as f:
        rows = csv.reader(f)
        for r in rows:
            if r and r[0] == "timestamp":
                break
        else:
            raise SystemExit(f"{path}: not a RaceChrono CSV v3 export")
        names, units, sources = r, next(rows), next(rows)
        data = [[float(v) if v else np.nan for v in r] for r in rows if len(r) == len(names)]
    a = np.array(data)
    t = a[:, 0] - a[0, 0]
    keep = np.concatenate([[True], np.diff(t) > 0])
    return names, units, sources, t[keep], a[keep]


def bends(t, v):
    """Times where the straight-line interpolation changes direction."""
    ok = np.isfinite(v)
    t, v = t[ok], v[ok]
    if len(t) < 3:
        return np.array([])
    span = np.ptp(v)
    digits = max(abs(np.max(v)), abs(np.min(v)), 1)
    eps = max(0.011 if digits > 100 else 0.0011, span * 1e-5)
    out, start, i = [], 0, 1
    lo, hi = -np.inf, np.inf  # slopes that still explain every point so far
    while i < len(t):
        dt = t[i] - t[start]
        d = v[i] - v[start]
        tol = 2 * eps + abs(d / dt) * 0.0011  # rounding of value and of the 1 ms clock
        nlo, nhi = max(lo, (d - tol) / dt), min(hi, (d + tol) / dt)
        if nlo > nhi:
            out.append(t[i - 1])
            start, lo, hi = i - 1, -np.inf, np.inf
            continue
        lo, hi, i = nlo, nhi, i + 1
    return np.array(out)


def delay(t, dev, gps, t0, t1):
    """Seconds the device speed lags GPS, best match within +-1.5 s, and r."""
    g = np.arange(t0, t1, 0.02)
    if len(g) < 500:
        return None
    a, b = np.interp(g, t, gps), np.interp(g, t, dev)
    k = np.ones(15) / 15  # GPS and whole-km/h steps: match the shape, not the noise
    a, b = np.gradient(np.convolve(a, k, "same")), np.gradient(np.convolve(b, k, "same"))
    best, n = (-2.0, 0), 75
    for s in range(-n, n + 1):
        x, y = a[n:-n], b[n + s:len(b) - n + s]
        if np.std(x) < 1e-9 or np.std(y) < 1e-9:
            return None
        r = np.corrcoef(x, y)[0, 1]
        if r > best[0]:
            best = (r, s)
    return best[1] * 0.02, best[0]


def report(path):
    names, units, sources, t, a = load(path)
    dur = t[-1]
    print(f"\n== {path.split('/')[-1]}  {dur:.0f} s")
    gps_col = next((i for i, (n, s) in enumerate(zip(names, sources)) if n == "speed" and "gps" in s), None)
    gps = a[:, gps_col] if gps_col is not None else np.full(len(t), np.nan)
    moving = np.nan_to_num(gps) > MOVING_MS
    skip = ("gps", "calc", "acc", "gyro", "magn", "baro", "")
    devices = []
    for s in sources:
        kind = s.split(":")[-1].strip()
        if kind not in skip and s not in devices:
            devices.append(s)
    if not devices:
        print("   no CAN/BLE device in this log")
    for dev in devices:
        cols = [i for i, s in enumerate(sources) if s == dev]
        print(f"-- device {dev}")
        for i in cols:
            if names[i] == "device_update_rate":
                r = a[:, i][np.isfinite(a[:, i])]
                if len(r):
                    med = np.median(r)
                    print(f"   rate   median {med:.1f}/s, lowest {np.min(r):.1f}/s, "
                          f"below 80 % of median {np.mean(r < 0.8 * med) * 100:.1f} % of the log")
        every = []
        speed = None
        for i in cols:
            v = a[:, i]
            if names[i] == "device_update_rate" or np.isfinite(v).sum() < 10 or np.nanmax(v) == np.nanmin(v):
                continue
            b = bends(t, v)
            every.append(b)
            c = np.corrcoef(np.nan_to_num(v), np.nan_to_num(gps))[0, 1] if moving.any() else 0
            if c > 0.95 and (speed is None or c > speed[1]):
                speed = (i, c)
            e = np.concatenate([[0.0], b, [dur]])
            pause = max([y - x for x, y in zip(e[:-1], e[1:]) if moving[(t >= x) & (t <= y)].mean() > 0.9], default=0)
            print(f"   {names[i]:18s} {units[i]:6s} {len(b) / dur:5.1f} new/s   longest pause {pause:5.2f} s   range {np.nanmin(v):g} to {np.nanmax(v):g}")
        if not every:
            print("   no channel ever changed")
            continue
        edges = np.unique(np.concatenate([[0.0], *every, [dur]]))
        gaps = [(x, y - x) for x, y in zip(edges[:-1], edges[1:])
                if y - x >= GAP_S and moving[(t >= x) & (t <= y)].mean() > 0.9]
        merged = []
        for x, g in gaps:  # a single stray bend does not end a dropout
            if merged and x - sum(merged[-1]) < 0.1:
                merged[-1] = (merged[-1][0], x + g - merged[-1][0])
            else:
                merged.append((x, g))
        gaps = merged
        lost = sum(g for _, g in gaps)
        print(f"   gaps >= {GAP_S} s while moving: {len(gaps)}, together {lost:.1f} s"
              f" ({lost / max(dur, 1) * 100:.2f} % of the log), longest {max([g for _, g in gaps], default=0):.2f} s")
        for x, g in sorted(gaps, key=lambda p: -p[1])[:5]:
            print(f"      at {int(x // 60)}:{x % 60:04.1f}  {g:.2f} s")
        if speed:
            v = a[:, speed[0]]
            whole = delay(t, v, gps, 0, dur)
            first, last = delay(t, v, gps, 0, dur / 3), delay(t, v, gps, dur * 2 / 3, dur)
            if whole and whole[1] > 0.6:
                print(f"   delay  {whole[0] * 1000:+.0f} ms against GPS ({names[speed[0]]}, match {whole[1]:.2f})")
                if first and last and min(first[1], last[1]) > 0.6:
                    print(f"   drift  {(last[0] - first[0]) * 1000:+.0f} ms from first to last third")
            else:
                print("   delay  not measurable (too little speed change)")
        else:
            print("   delay  no device channel matches GPS speed")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    for p in sys.argv[1:]:
        report(p)
