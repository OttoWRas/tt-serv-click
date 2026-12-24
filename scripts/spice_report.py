#!/usr/bin/env python3
"""Summarise the waveforms of spice_ring.py: spice_report.py FILE.dat VDD"""
import sys

rows = [l.split() for l in open(sys.argv[1])]
vdd = float(sys.argv[2])
names = [n[4:-1] if n.startswith("v(p_") else n for n in rows[0]]
data = [[float(x) for x in r] for r in rows[1:]]
t = [r[0] * 1e9 for r in data]


def crossings(k, level):
    v = [r[k] for r in data]
    return [(t[i - 1] + (level - v[i - 1]) / (v[i] - v[i - 1]) * (t[i] - t[i - 1]), v[i] > v[i - 1])
            for i in range(1, len(v)) if (v[i - 1] < level) != (v[i] < level)]


for k, n in enumerate(names):
    if k == 0:
        continue
    c = crossings(k, vdd / 2)
    ups = [x for x, up in c if up]
    out = []
    for i, (x, up) in enumerate(c):
        if up and i + 1 < len(c):
            y = c[i + 1][0]
            top = max(r[k] for r, s in zip(data, t) if x <= s <= y)
            high = crossings(k, 0.9 * vdd)
            full = sum(b - a for (a, u), (b, _) in zip(high, high[1:]) if u and x <= a <= y)
            out.append(f"{x:.3f}: {y - x:.3f} wide, peak {top / vdd * 100:.0f}%, {full:.3f} above 90%")
        elif up:
            out.append(f"{x:.3f}: up")
    period = " ".join(f"{b - a:.3f}" for a, b in zip(ups, ups[1:]))
    print(f"{n:9s} periods [{period}]  " + "; ".join(out[:2]) + (f"; ... {out[-1]}" if len(out) > 2 else ""))
