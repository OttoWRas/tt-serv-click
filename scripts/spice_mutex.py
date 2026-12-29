#!/usr/bin/env python3
"""SPICE of the timer's mutex in a layout: near-ties between the CPU and a tick, down to where it cannot decide.

usage: spice_mutex.py runs/wokwi/final path/to/ihp-sg13cmos5l OUTFOLDER [--ram src/ram] [--jobs 14] [--seeds 0]

From the layout, with its wires: the XOR that makes the tick, the mutex, the first
flip-flop of the count, which ends the tick again, and the gate that tells the
join. The tick comes from a source as a change of the divider; the CPU's request
is another source. Bisection moves the request until the mutex hangs longest. In every run
the script checks that
  - never both grants are there: the lower of the two stays below 20 % of the supply,
  - the grant that loses does not show a pulse,
  - the count makes exactly one step, before the request or after it has gone,
  - the clock pulse of the count is full, also after a near-tie,
  - the join sees no dip when the request goes: it must not wait again.
With --seeds N, N chips with random mismatch in three corners, with fewer steps each.
"""
import argparse
import math
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from spice_cells import OSDI, Layout, nn

p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument("final", type=Path)
p.add_argument("pdk", type=Path)
p.add_argument("out", type=Path)
p.add_argument("--ram", type=Path)
p.add_argument("--jobs", type=int, default=14)
p.add_argument("--seeds", type=int, default=0)
a = p.parse_args()
T0, OFF, END = 5.0, 30.0, 45.0  # the tick; the request goes away; end (ns)

g = Layout(a.final, a.pdk, a.ram)
U = "u_timer."
g.real = {i for i in g.inst if i.startswith((U + "u_tick", U + "u_mutex", U + "g_div[4]")) or i.endswith("u_ctrl.u_tim_ok.u_orn")}
div = f"{U}g_div[4].u_div.u_ff"
g.fixed = {f"{div}:RESET_B": "rst", "tim_req": "req", g.net(U + "u_tick.u_full", "A"): "tock"}
N = {k: nn(v) for k, v in dict(n1=U + "u_mutex.u_nand1:Y", n2=U + "u_mutex.u_nand2:Y", gnt=U + "u_mutex.u_nor1:Y", go=f"{div}:CLK",
                               q=f"{div}:Q", tick=U + "u_tick.u_full:X", join=next(i for i in g.real if i.endswith("u_tim_ok.u_orn")) + ":Y").items()}
cells = g.netlist()


def run(tag, corner, vdd, temp, off, seed=None):
    M = a.pdk / "libs.tech/ngspice/models/cornerMOSlv.lib"
    t = T0 + off / 1000
    lines = [f"* mutex, {tag}, request {off} ps after the tick"] + ([f".option seed={seed}"] if seed is not None else [])
    lines += [f".lib {M} mos_{corner}{'_mismatch' if seed is not None else ''}", f".temp {temp}", f"Vdd vdd 0 {vdd}", f"Vrst rst 0 pwl(0 0 1n 0 1.1n {vdd})",
              f"Vtock tock 0 pwl(0 0 {T0}n 0 {T0 + 0.1}n {vdd})", f"Vreq req 0 pwl(0 0 {t:.8f}n 0 {t + 0.1:.8f}n {vdd} {OFF}n {vdd} {OFF + 0.1}n 0)"]
    lines += g.models(seed is not None) + cells + [f"E_{k} p_{k} 0 {v} 0 1" for k, v in N.items()]
    save = " ".join(f"v(p_{k})" for k in N)
    for tol, ramp in (("2e-4", 0), ("5e-4", 0), ("2e-4", 1)):   # if a run does not converge: another tolerance, a rising supply
        body = [f"Vdd vdd 0 pwl(0 0 0.8n {vdd})" if ramp and x.startswith("Vdd ") else x for x in lines] + [f".tran 5p {END}n 0 20p", f".option reltol={tol} vntol=1e-7 abstol=1e-13", ".control", f"pre_osdi {OSDI}/psp103.osdi",
                        f"save {save}", "run", "set wr_singlescale", f"wrdata {tag}.dat {save}", "quit", ".endc", ".end"]
        (a.out / f"{tag}.sp").write_text("\n".join(body) + "\n")
        (a.out / f"{tag}.dat").unlink(missing_ok=True)
        subprocess.run(["ngspice", "-b", f"{tag}.sp"], cwd=a.out, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        f = a.out / f"{tag}.dat"
        if f.exists():
            d = [[float(x) for x in l.split()] for l in f.open()]
            if d and d[-1][0] > (END - 0.1) * 1e-9:
                return [[r[0] * 1e9] + r[1:] for r in d]
    raise SystemExit(f"{tag}: ngspice does not finish at {off} ps")


K = {k: n + 1 for n, k in enumerate(N)}


def look(d, vdd):
    def cross(k, level, up=True, after=0.0):
        c = K[k]
        for x, y in zip(d, d[1:]):
            if y[0] > after and (x[c] < level <= y[c] if up else x[c] > level >= y[c]):
                return x[0] + (level - x[c]) / (y[c] - x[c]) * (y[0] - x[0])
        return None
    h = vdd / 2
    gnt, go = cross("gnt", h, after=2), cross("go", h, after=2)
    first = "tick" if go is not None and (gnt is None or go < gnt) else "cpu"
    win = go if first == "tick" else gnt
    r = dict(first=first, decide=win - T0 if win else 99)
    r["both"] = max(min(x[K["gnt"]], x[K["go"]]) for x in d if x[0] > 2) / vdd
    # Until the winner is through, or the request has gone, the loser's grant must stay down
    until = cross("go", h, up=False, after=go) if first == "tick" else OFF
    r["loser"] = max(x[K["gnt" if first == "tick" else "go"]] for x in d if 2 < x[0] < until) / vdd
    n = sum(1 for x, y in zip(d, d[1:]) if x[0] > 2 and x[K["go"]] < h <= y[K["go"]])
    low = sum(1 for x, y in zip(d, d[1:]) if x[0] > 2 and x[K["go"]] < 0.2 * vdd <= y[K["go"]])
    toggles = sum(1 for x, y in zip(d, d[1:]) if x[0] > 2 and (x[K["q"]] < h) != (y[K["q"]] < h))
    r["one"] = n == 1 and low == 1 and toggles == 1
    end = cross("go", h, up=False, after=go) if go else None
    r["pulse"] = end - go if end else 0
    r["peak"] = max(x[K["go"]] for x in d) / vdd
    r["rise"] = cross("go", 0.8 * vdd, after=2) - cross("go", 0.2 * vdd, after=2) if go else 99
    r["granted"] = gnt is not None
    r["dip"] = 1 - min(x[K["join"]] for x in d if x[0] > OFF - 0.5) / vdd
    return r


def corner(k):
    name, c, vdd, temp, seed, steps = k
    tag = name if seed is None else f"{name}_{seed}"
    lo, hi, res = -400.0, 400.0, []       # request earlier: the CPU wins
    for off in (-1000.0, 1000.0):
        res.append((off, look(run(tag, c, vdd, temp, off, seed), vdd)))
    assert res[0][1]["first"] == "cpu" and res[1][1]["first"] == "tick", (tag, res)
    for _ in range(steps):
        m = (lo + hi) / 2
        r = look(run(tag, c, vdd, temp, m, seed), vdd)
        res.append((m, r))
        lo, hi = (m, hi) if r["first"] == "cpu" else (lo, m)
    tie = (lo + hi) / 2
    pts = [(math.log(abs(m - tie)), r["decide"]) for m, r in res[2:-3] if abs(m - tie) < 5]
    tau = None
    if len(pts) > 3:
        mx, my = (sum(z[i] for z in pts) / len(pts) for i in (0, 1))
        tau = -sum((x - mx) * (y - my) for x, y in pts) / sum((x - mx) ** 2 for x, _ in pts)
    rs = [r for _, r in res]
    ok = all(r["one"] and r["granted"] and r["both"] < 0.2 and r["loser"] < 0.2 and r["peak"] > 0.95 and r["dip"] < 0.2 for r in rs)
    return k, dict(ok=ok, tie=tie, cpu=rs[0]["decide"] + 1, tick=rs[1]["decide"], slowest=max(r["decide"] for r in rs), tau=tau, both=max(r["both"] for r in rs),
                   loser=max(r["loser"] for r in rs), pulse=rs[1]["pulse"], narrow=min(r["pulse"] for r in rs), dip=max(r["dip"] for r in rs), rise=max(r["rise"] for r in rs), n=len(rs))


def main():
    a.out.mkdir(parents=True, exist_ok=True)
    (a.out / ".spiceinit").write_text("set num_threads=1\n")
    print(f"{len(g.real)} cells of the layout")
    print("corner            runs  all right  CPU alone  tick alone  longest wait  tau      both grants  loser   count's clock: alone, narrowest  slowest rise  dip at the join")
    ks = [("typ", "tt", 1.2, 25, None, 26), ("fast", "ff", 1.32, -40, None, 26), ("slow", "ss", 1.08, 125, None, 26), ("ss_cold", "ss", 1.08, -40, None, 26),
          ("ff_hot", "ff", 1.32, 125, None, 26), ("sf", "sf", 1.2, 25, None, 26), ("fs", "fs", 1.2, 25, None, 26)]
    if a.seeds:
        ks = [(n, c, v, t, s, 14) for s in range(1, a.seeds + 1) for n, c, v, t in (("typ", "tt", 1.2, 25), ("fast", "ff", 1.32, -40), ("slow", "ss", 1.08, 125))]
    all_ = {}
    with ThreadPoolExecutor(a.jobs) as e:
        for k, r in e.map(corner, ks):
            all_.setdefault(k[0], []).append(r)
            if not a.seeds:
                print(f"{k[0]:16} {r['n']:5}  {str(r['ok']):9} {r['cpu']:7.2f} ns {r['tick']:8.2f} ns {r['slowest']:10.2f} ns {(r['tau'] or 0) * 1000:5.0f} ps "
                      f"{r['both'] * 100:9.1f} % {r['loser'] * 100:7.1f} % {r['pulse']:14.3f} {r['narrow']:10.3f} ns {r['rise']:14.3f} ns {r['dip'] * 100:9.1f} %", flush=True)
    if a.seeds:
        for n, rs in all_.items():
            print(f"{n:6} {len(rs)} chips, {sum(r['ok'] for r in rs)} right; tie at {min(r['tie'] for r in rs):.0f} to {max(r['tie'] for r in rs):.0f} ps; both grants at most "
                  f"{max(r['both'] for r in rs) * 100:.1f} %, loser {max(r['loser'] for r in rs) * 100:.1f} %; count's clock at least {min(r['narrow'] for r in rs):.3f} ns, "
                  f"dip at the join {max(r['dip'] for r in rs) * 100:.1f} %; longest wait {max(r['slowest'] for r in rs):.2f} ns")


main()
