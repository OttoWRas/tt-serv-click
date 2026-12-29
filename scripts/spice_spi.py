#!/usr/bin/env python3
"""SPICE of the SPI clock: a loop over the chip's own SCK pin, with the pad, a trace on the board and the memories.

usage: spice_spi.py runs/wokwi/final path/to/ihp-sg13cmos5l OUTFOLDER [--ram src/ram] [--only fast]
           [--trace 0.3 0.7 1.5] [--far 0.1 1.0] [--jobs 8]

From the layout, with its wires: the delay line, the gates of the clock, its tree,
and the flip-flops of sck, quiet, busy and served. What these four do next comes from
a counter instead of the state machine:
   ticks  1-2   quiet, as in the set-up        11     quiet: a request has come
          3-8   6 edges on SCK                 12-15  4 edges on SCK
          9-10  quiet; then the clock pauses   16     quiet; then it pauses again
The request comes 15 ns after the first pause.

Between our pin and the pad: the cells of Tiny Tapeout's multiplexer, branch
ihp-sg13cmos5l, with wires from the size of the chip. --far 1 is a tile at the end of the
row and the spine, 0 one beside the controller. The pad is the 30 mA one of the PDK.
Outside: 4 nH and 1.5 pF for the package, a trace of 60 Ohm, --trace ns long
(0.7 ns is about 10 cm), and 15 pF at its end for the flash and two RAMs.

"bounces" is how long our input sees extra edges after one edge of SCK, against the time
that the two taps of the delay line cover. A run can pass by luck when that is too long.

"left when a bit is read": the memory sends a bit when SCK falls, and it is sampled two
ticks after our flip-flop made that edge. The memory takes MEM_VALID of click_timing.py,
the way back is that of SCK, plus the trace and 1 ns to the shift register.
"""
import argparse
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from click_timing import MEM_VALID
from spice_cells import CORNERS, OSDI, Layout, nn

p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument("final", type=Path)
p.add_argument("pdk", type=Path)
p.add_argument("out", type=Path)
p.add_argument("--ram", type=Path)
p.add_argument("--only", nargs="*", default=list(CORNERS))
p.add_argument("--trace", nargs="*", type=float, default=[0.3, 0.7, 1.5])
p.add_argument("--far", nargs="*", type=float, default=[0.1, 1.0])
p.add_argument("--load", type=float, default=15)
p.add_argument("--jobs", type=int, default=8)
p.add_argument("--report", action="store_true", help="only read the results again")
a = p.parse_args()
MOVE = {*range(2, 8), *range(11, 15)}   # the next tick moves sck when this many have been
TICKS, PAUSE = 16, 10


def deck(name, corner, trace, far):
    mos, res, vdd, vio, temp = CORNERS[corner]
    g = Layout(a.final, a.pdk, a.ram)
    g.real = {i for i in g.inst if "u_spi.u_" in i or "u_spi.g_dly" in i}
    S = "u_spi."
    ff = {"sck": g.back(S + "u_sent.u_full", "A"), "quiet": g.back(S + "u_sent.u_full", "B"),
          "busy": g.back(S + "u_busy.u_dly", "A"), "served": g.back(S + "u_pend.u_full", "B")}
    for f in set(ff.values()):
        i = g.driver[g.net(f, "CLK")]
        while i != S + "u_spi_root.u_root":
            g.real.add(i)
            i = g.driver[g.net(i, "A")]
    obuf = g.driver["uio_out[3]"]
    g.real.add(obuf)
    assert g.back(obuf, "A") == ff["sck"]
    # Which way round do busy and served sit in their flip-flops?
    def level(net, f):
        d, inv = g.driver[net], False
        while d != f:
            inv ^= "_inv_" in g.inst[d][0]
            d = g.driver[g.net(d, "A")]
        return inv
    inverted = {k: level(n, ff[k]) for k, n in (("busy", g.net(S + "u_busy.u_dly", "A")), ("served", g.net(S + "u_pend.u_full", "B")))}
    assert inverted == {"busy": True, "served": True}, "both are 1 after reset"
    for k, f in ff.items():
        g.fixed[f"{f}:D"] = f"d_{k}"
        g.fixed[f"{f}:RESET_B"] = "rst"
    g.fixed |= {f"{S}u_start.u_orn:B": "rst", "req": "req", "uio_in[3]": "u_in"}
    q = {k: nn(f"{f}:Q") for k, f in ff.items()}
    ck = nn(f"{ff['sck']}:CLK")
    lines = g.netlist()

    # The counter: th<k> is 1 after k ticks. Ideal, so that it adds no load.
    h = vdd / 2
    lines += [f".model adc adc_bridge(in_low={h} in_high={h})", f".model dac dac_bridge(out_low=0 out_high=1 t_rise=0.1n t_fall=0.1n)",
              ".model dff d_dff(clk_delay=0.1n)", ".model pd d_pulldown(load=1p)", ".model pu d_pullup(load=1p)",
              f"Aadc [{ck} nrst] [dck drst] adc", "Apd dlo pd", "Apu th_0 pu", f"Bnrst nrst 0 V={vdd}-V(rst)"]
    for k in range(TICKS):
        lines.append(f"Ad{k} th_{k} dck dlo drst th_{k + 1} nq_{k + 1} dff")
    lines.append("Adac [" + " ".join(f"th_{k + 1}" for k in range(TICKS)) + "] [" + " ".join(f"a_{k + 1}" for k in range(TICKS)) + "] dac")
    at = lambda k: (f"V(a_{k})" if k else "1") + (f"-V(a_{k + 1})" if k < TICKS else "")   # 1 after exactly k ticks
    is_in = lambda ks: "(" + "+".join(f"({at(k)})" for k in sorted(ks)) + ")"
    move = is_in(MOVE)
    lines += [f"Bm mv 0 V={move}",
              f"Bs1 x_sck 0 V={vdd}*(V(mv)>0.5 ? (V({q['sck']})<{h}) : (V({q['sck']})>{h}))",
              f"Bs2 x_quiet 0 V={vdd}*(V(mv)>0.5 ? (V({q['quiet']})>{h}) : (V({q['quiet']})<{h}))",
              f"Bs3 x_busy 0 V={vdd}*({is_in({PAUSE - 1, TICKS - 1, TICKS})}>0.5)",      # stored inverted
              f"Bs4 x_served 0 V={vdd}*(V(a_{PAUSE + 1})>0.5)",                  # 1 before, then as req is: 0
              f"Breq0 rq0 0 V=V(a_{PAUSE})", "Treq rq0 0 rq1 0 Z0=50 TD=15n", "Rreq rq1 0 50",
              f"Breq rqi 0 V={vdd}*(V(rq1)<0.5)", "Rrq rqi req 200", "Crq req 0 0.05p"]
    for k in ff:
        lines += [f"Rx{k} x_{k} d_{k} 2k", f"Cx{k} d_{k} 0 0.3p"]     # about a nanosecond of logic

    # Tiny Tapeout's multiplexer
    def wire(n, x, y, um):
        um = max(um, 20)
        out, last = [], x
        for k in range(4):
            to = y if k == 3 else f"{n}_{k}"
            out += [f"R{n}{k} {last} {to} {um / 4 * 0.45:.4g}", f"C{n}{k} {to} 0 {um / 4 * 0.2:.4g}f"]
            last = to
        return out
    row, spine, edge = 1300 * far, 2000 * far, 1500
    c = g.cell
    lines += wire("wpin", nn("uio_out[3]"), "m0", 40)
    lines += [c("ma", "mux4_1", A0="m0", A1="0", A2="0", A3="0", S0="0", S1="0", X="m1"), c("mb", "ebufn_8", A="m1", TE_B="0", Z="m2")]
    lines += wire("wrow", "m2", "m3", row) + [c(f"mr{k}", "ebufn_8", A="0", TE_B="vdd", Z="m3") for k in range(3)]
    lines += [c("mrp", "ebufn_4", A="0", TE_B="vdd", Z="m3"), c("mc", "buf_2", A="m3", X="m4"), c("md", "ebufn_8", A="m4", TE_B="0", Z="m5")]
    lines += wire("wsp", "m5", "m6", spine) + [c(f"ms{k}", "ebufn_8", A="0", TE_B="vdd", Z="m6") for k in range(9)]
    lines += [c("me", "inv_2", A="m6", Y="m7"), c("mf", "mux2_1", A0="m7", A1="0", S="0", X="m8"), c("mg", "inv_8", A="m8", Y="m9")]
    lines += wire("wpo", "m9", "c2p", edge) + wire("wpi", "p2c", "n0", edge)
    lines += [c("na", "and2_2", A="n0", B="vdd", X="n1"), c("nz", "and2_2", A="n0", B="0", X="nz"), c("nb", "buf_8", A="n1", X="n2")]
    lines += wire("wsi", "n2", "n3", spine) + [c(f"ns{k}", "and2_2", A="n3", B="0", X=f"ns{k}") for k in range(9)]
    lines += [c("nc", "and2_2", A="n3", B="vdd", X="n4"), c("nd", "buf_8", A="n4", X="n5")]
    lines += wire("wri", "n5", "n6", row) + [c(f"nr{k}", "and2_2", A="n6", B="0", X=f"nr{k}") for k in range(11)]
    lines += [c("ne", "and2_2", A="n6", B="vdd", X="n7")] + wire("wui", "n7", "u_in", 40)
    M = a.pdk / "libs.tech/ngspice/models"
    head = [f"* SPI clock of {a.final}: {corner}, trace {trace} ns, tile at {far}",
            f".lib {M}/cornerMOSlv.lib mos_{mos}", f".lib {M}/cornerMOShv.lib mos_{mos}", f".lib {M}/cornerDIO.lib dio_tt",
            f".lib {M}/cornerRES.lib res_{res}", f".include {a.pdk}/libs.ref/sg13cmos5l_io/spice/sg13cmos5l_io.spice",
            ".global sub!", "Vsub sub! 0 0", f".temp {temp}", f"Vdd vdd 0 {vdd}", f"Vio iovdd 0 {vio}", f"Vrst rst 0 pwl(0 0 12n 0 12.1n {vdd})",
            "Xpad pad c2p p2c vdd vdd 0 iovdd 0 sg13cmos5l_IOPadInOut30mA", "Cbond pad 0 1.5p", "Lbond pad b 4n",
            f"Tline b 0 mem 0 Z0=60 TD={trace}n", f"Cmem mem 0 {a.load}p"]
    probe = {"ck": ck, "tick": nn(S + "u_tick.u_and:X"), "go": nn(S + "u_go.u_or:X"), "sck": q["sck"], "quiet": q["quiet"], "mem": "mem",
             "pad": "pad", "back": nn(S + "u_back.u_full:A"), "ready": nn(S + "u_ready.u_empty:Y"), "early": nn(S + "u_early.u_empty:Y")}
    lines += [f"E_{k} p_{k} 0 {v} 0 1" for k, v in probe.items()]
    save = " ".join(f"v(p_{k})" for k in probe)
    stop = {"fast": 170, "typ": 230, "slow": 370}[corner] + 22 * trace
    tail = [f".tran 40p {stop:.0f}n", ".option method=gear reltol=3e-3 rshunt=1e12", ".control", f"pre_osdi {OSDI}/psp103.osdi", f"pre_osdi {OSDI}/r3_cmc.osdi",
            f"save {save}", "run", "set wr_singlescale", "set wr_vecnames", f"wrdata {name}.dat {save}", "quit", ".endc", ".end"]
    (a.out / f"{name}.sp").write_text("\n".join(head + g.models() + lines + tail) + "\n")
    return len(g.real)


def crossings(t, v, level):
    return [(t[i - 1] + (level - v[i - 1]) / (v[i] - v[i - 1]) * (t[i] - t[i - 1]), v[i] > v[i - 1]) for i in range(1, len(v)) if (v[i - 1] < level) != (v[i] < level)]


def report(name, corner):
    _, _, vdd, vio, _ = CORNERS[corner]
    f = a.out / f"{name}.dat"
    if not f.exists():
        return f"{name}: no result"
    rows = [l.split() for l in f.open()]
    cols = {n[4:-1]: k for k, n in enumerate(rows[0]) if k}
    data = [[float(x) for x in r] for r in rows[1:]]
    t = [r[0] * 1e9 for r in data]
    w = {n: [r[k] for r in data] for n, k in cols.items()}
    pulses = {}
    for n in ("ck", "tick"):
        c = crossings(t, w[n], vdd / 2)
        pulses[n] = [(x, y - x) for (x, up), (y, _) in zip(c, c[1:]) if up]
    runts = {n: len([1 for x, up in crossings(t, w[n], 0.2 * vdd) if up]) - len(pulses[n]) for n in pulses}
    ticks = [x for x, _ in pulses["ck"]]
    sck = crossings(t, w["sck"], vdd / 2)
    out = [next((x for x, up in crossings(t, w["mem"], vio / 2) if x > s and up == u), None) for s, u in sck]
    back = [next((x for x, up in crossings(t, w["back"], vdd / 2) if x > s and up == u), None) for s, u in sck]
    ok = len(ticks) == TICKS and len(sck) == len(MOVE) and None not in out + back and not any(runts.values())
    # At the memory: does an edge turn back between the levels where it could count twice?
    extra = {lv: len(crossings(t, w["mem"], lv * vio)) - len(MOVE) for lv in (0.3, 0.5, 0.7)}
    if len(ticks) < TICKS:
        return f"{name}: WRONG, {len(ticks)} ticks, {len(sck)} edges on SCK, runts {runts}"
    step = [y - x for x, y in zip(ticks, ticks[1:])]
    moving = [step[k] for k in range(len(step)) if k + 1 in MOVE | {m + 1 for m in MOVE} and k in MOVE]
    quiet = [step[0], step[PAUSE - 2]]
    way_out = max(x - s for x, (s, _) in zip(out, sck))
    there = max(x - s for x, (s, _) in zip(back, sck))
    pad = [next((x for x, up in crossings(t, w["pad"], vio / 2) if x > s and up == u), None) for s, u in sck]
    inward = max(x - y for x, y in zip(back, pad))
    bounce = 0
    seen = [x for x, _ in crossings(t, w["back"], vdd / 2)]
    for (s, _), nxt in zip(sck, [x for x, _ in sck[1:]] + [t[-1]]):
        z = [x for x in seen if s + 0.5 < x < nxt + 0.5]
        bounce = max(bounce, z[-1] - z[0] if z else 0)
    ready = next(x for x, up in crossings(t, w["ready"], vdd / 2) if up)   # the first tick: a clean edge
    covers = ready - max(x for x, up in crossings(t, w["early"], vdd / 2) if up and x < ready)
    ok &= bounce < covers
    left = []
    for m, (s, up) in zip(out, sck):
        k = max(i for i, x in enumerate(ticks) if x < s)       # the tick that made this edge
        if not up and k + 2 in MOVE | {j + 1 for j in MOVE} and k + 2 < len(ticks):
            left.append(ticks[k + 2] - (m + MEM_VALID + float(name.split('_')[1]) + inward + 1.0))
    return (f"{name:18} {'ok   ' if ok else 'BAD  '} ticks {len(ticks)}, SCK edges {len(sck)}, extra crossings at the memory {list(extra.values())}; "
            f"tick with SCK {min(moving):.2f}-{max(moving):.2f} ns = {500 / (sum(moving) / len(moving)):.0f} MHz, quiet {min(quiet):.2f}; "
            f"to the memory {way_out:.2f}, back at our gate {there:.2f}; clock pulse {min(b for _, b in pulses['ck']):.2f}-{max(b for _, b in pulses['ck']):.2f}, "
            f"tick {min(b for _, b in pulses['tick']):.2f}; left when a bit is read {min(left):.1f}; "
            f"bounces for {bounce:.2f}, the taps cover {covers:.2f}")


runs = [(f"{c}_{tr}_{far}", c, tr, far) for c in a.only for tr in a.trace for far in a.far]
if not a.report:
    a.out.mkdir(parents=True, exist_ok=True)
    (a.out / ".spiceinit").write_text("set num_threads=1\n")
    print(max(deck(*r) for r in runs), "cells of the layout")

    def go(r):
        (a.out / f"{r[0]}.dat").unlink(missing_ok=True)
        with open(a.out / f"{r[0]}.log", "w") as log:
            subprocess.run(["ngspice", "-b", f"{r[0]}.sp"], cwd=a.out, stdout=log, stderr=log)
        print(report(r[0], r[1]), flush=True)
    with ThreadPoolExecutor(a.jobs) as e:
        list(e.map(go, runs))
else:
    for r in runs:
        print(report(r[0], r[1]))
