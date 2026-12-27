#!/usr/bin/env python3
"""Write a transistor-level ngspice netlist of the control ring of a layout.

usage: spice_ring.py runs/wokwi/final path/to/ihp-sg13cmos5l OUTFILE
           [--corner tt] [--vdd 1.2] [--temp 25] [--dly 0] [--fire 0,1,2] [--time 40]
           [--write-only] [--seed N] [--ram src/ram]

Included as transistors: everything in u_ctrl, the clock trees of the blocks,
and one byte of latches behind the write pulse. All their wires come from the
SPEF file, with coupling capacitors to ground. Every other cell input on those
wires is a capacitor from the cell library; so is the clock pin of the SRAM. Which blocks fire is fixed
by --fire; their request flip-flops toggle or keep their value accordingly. The
memory channel starts the ring with one acknowledge edge and then stays idle.

--write-only keeps just the write pulse: stage W, its tree and that register
file byte, started by a source instead of the delay line, writing 1, 0 and 1.
With --seed every transistor gets its own random mismatch; use a corner whose
name ends in _mismatch.
"""
import argparse
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from click_timing import RAM, Library, read_netlist, read_spef

p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument("final", type=Path)
p.add_argument("pdk", type=Path)
p.add_argument("out", type=Path)
p.add_argument("--corner", default="tt")
p.add_argument("--vdd", type=float, default=1.2)
p.add_argument("--temp", type=float, default=25)
p.add_argument("--dly", type=int, default=0)
p.add_argument("--fire", default="0,1,2,3,4,5")
p.add_argument("--time", type=float, default=40)
p.add_argument("--write-only", action="store_true")
p.add_argument("--seed", type=int)
p.add_argument("--ram", type=Path, help="folder with the .lib files of the SRAM macro")
a = p.parse_args()
fire = {int(x) for x in a.fire.split(",")}

inst = read_netlist(next(a.final.glob("nl/*.nl.v")))
# The latches behind the write pulse: a byte of the register file, or those of rs2 beside the SRAM
BYTE = "g_reg[9].g_byte[2]" if any("u_rf." in i for i in inst) else "u_ram"
WROOT = "g_w[2].u_w_root" if any("u_ctrl.g_w[" in i for i in inst) else "u_w_root"
spef = read_spef(next(a.final.glob("spef/nom*/*.spef")))
ref = a.pdk / "libs.ref/sg13cmos5l_stdcell"
lib = Library(ref / "lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib", {c for c, _ in inst.values()} - {RAM})
if any(c == RAM for c, _ in inst.values()):
    lib.cells |= Library(a.ram / f"{RAM}_typ_1p20V_25C.lib", {RAM}).cells
order = {}
body = {}
for m in re.finditer(r"^\.subckt\s+(\S+)\s+(.*?)$.*?^\.ends", (ref / "spice/sg13cmos5l_stdcell.spice").read_text(), re.M | re.I | re.S):
    order[m[1]], body[m[1]] = m[2].split(), m[0]

driver, loads = {}, {}
for i, (c, pins) in inst.items():
    for pin, net in pins.items():
        if pin in lib.cells[c]["out"]:
            driver[net] = i
        elif pin in lib.cells[c]["cap"]:
            loads.setdefault(net, []).append((i, pin))


def is_ff(i):
    return "_dfrb" in inst[i][0]


def simple(i):
    return re.search(r"_(inv|buf|dlygate\w*)_\d+$", inst[i][0]) is not None


real = {i for i in inst if ".u_ctrl." in i or re.search(re.escape(BYTE) + r"\.(u_gate|g_bit)", i)}
if a.write_only:
    real = {i for i in real if re.search(r"u_ctrl\.(u_w_full|u_w\.|u_w_root|g_w\[)|u_rf\.|u_ram\.", i)}
# Clock trees: buffers behind the roots
todo = [i for i in real if i.endswith("u_root")]
while todo:
    out = next(inst[todo.pop()][1][x] for x in ("X",))
    for i, pin in loads.get(out, []):
        if simple(i) and i not in real:
            real.add(i)
            todo.append(i)
# The inverter from Q back to D, where it is nothing but inverters and buffers
toggles = {}
for i in [i for i in real if is_ff(i)]:
    chain, net = [], inst[i][1]["D"]
    while net != inst[i][1]["Q"]:
        g = driver.get(net)
        if g is None or not simple(g):
            chain = None
            break
        chain.append(g)
        net = inst[g][1]["A"]
    toggles[i] = chain
    real |= set(chain or [])


def nn(s):
    return re.sub(r"\W", "_", s)


lines = [f"* control ring of {a.final}, {a.corner} {a.vdd} V {a.temp} C, dly={a.dly}, blocks {a.fire}",
         f".lib {a.pdk}/libs.tech/ngspice/models/cornerMOSlv.lib mos_{a.corner}",
         f".temp {a.temp}",
         f"Vdd VDD 0 {a.vdd}", f"Vrst rst_n 0 pwl(0 0 1n 0 1.1n {a.vdd})", f"Vack mem_ack 0 pwl(0 0 3n 0 3.1n {a.vdd})"]
if a.seed is not None:
    # The cells do not ask for mismatch, and its default is off
    body = {k: re.sub(r"^(X.*\bsg13_lv_[np]mos\b.*)$", r"\1 mm_ok=1", v, flags=re.M) for k, v in body.items()}
    lines.insert(1, f".option seed={a.seed}")
if a.write_only:
    edges = [(3, 1), (10, 0), (17, 1)]  # each edge starts one write
    lines += [f"Vreq request 0 pwl(0 0 " + " ".join(f"{t}n {a.vdd * (1 - v)} {t + 0.1}n {a.vdd * v}" for t, v in edges) + ")",
              f"Vdat wdata 0 pwl(0 {a.vdd} 8n {a.vdd} 8.1n 0 15n 0 15.1n {a.vdd})"]
lines += [body[c] for c in sorted({inst[i][0] for i in real})]
nets, synthetic = set(), 0
for n, i in enumerate(sorted(real)):
    c, pins = inst[i]
    nodes = []
    for pin in order[c]:
        if pin in ("VDD", "VSS"):
            nodes.append("VDD" if pin == "VDD" else "0")
        elif pin == "RESET_B":
            nodes.append("rst_n")
        elif pin == "D" and is_ff(i) and toggles[i] is None:
            # Selected channels toggle, others hold. Delayed, like the real logic.
            m = re.search(r"g_ch\[(\d+)\]\.u_req", i)
            on = m is not None and int(m[1]) in fire
            q = nn(f"{i}:Q")
            synthetic += 1
            lines += [f"Bs{n} s{n} 0 V={a.vdd}-V({q})" if on else f"Es{n} s{n} 0 {q} 0 1", f"Rs{n} s{n} d{n} 2k", f"Cs{n} d{n} 0 0.2p"]
            nodes.append(f"d{n}")
        elif "g_bit" in i and pin == "D" or "u_gate" in i and pin == "B":
            nodes.append("wdata" if a.write_only and pin == "D" else "VDD")
        else:
            nodes.append(nn(f"{i}:{pin}"))
            nets.add(pins[pin])
    lines.append(f"X{nn(i)} {' '.join(nodes)} {c}")

lumped = r = 0
for net in sorted(nets):
    d = driver.get(net)
    if net in spef:
        _, caps, res = spef[net]
        for node, c in caps.items():
            if c > 0:
                lines.append(f"Cw{r} {nn(node)} 0 {c}p")
                r += 1
        for x, y, k in res:
            lines.append(f"Rw{r} {nn(x)} {nn(y)} {max(k * 1000, 0.01)}")
            r += 1
    for i, pin in loads.get(net, []):
        if i not in real:
            lumped += 1
            lines.append(f"Cp{lumped} {nn(f'{i}:{pin}')} 0 {lib.cells[inst[i][0]]['cap'][pin]}p")
    if d not in real:
        src = nn(f"{d}:" + next(x for x in ("X", "Y", "Q", "L_HI", "L_LO") if inst[d][1].get(x) == net))
        if net in ("dly_sel[0]", "dly_sel[1]"):
            v = a.vdd * (a.dly >> int(net[-2]) & 1)
        elif "_tiehi" in inst[d][0] or "_tielo" in inst[d][0]:
            v = a.vdd * ("_tiehi" in inst[d][0])
        elif any("u_mem_empty" in i for i, _ in loads[net] if i in real):
            v = None
        elif net == "tim_gnt":
            v = 0  # not asked for, so the join does not wait for it
        elif a.write_only and ".u_tap." in d:
            lines.append(f"Ro{r} {src} request 100")
            r += 1
            continue
        else:
            raise SystemExit(f"net {net}, driven by {d} ({inst[d][0]}), needs a source")
        lines.append(f"Ro{r} {src} mem_ack 500" if v is None else f"Vo{r} {src} 0 {v}")
        r += 1

ctl = next(i for i in inst if i.endswith("u_ctrl.u_d_root.u_root")).rsplit("u_d_root", 1)[0]
byte = next(i for i in inst if BYTE + ".u_gate" in i).split(".u_gate")[0]
probe = {"demux": f"{ctl}u_d_root.u_root:X", "join": f"{ctl}u_join.u_and:X", "delayed": f"{ctl}u_delay.u_tap.u_mux:X",
         "wroot": f"{ctl}{WROOT}.u_root:X", "latch_g": f"{byte}.g_bit[2].u_bit.u_latch:GATE",
         "latch_q": f"{byte}.g_bit[2].u_bit.u_latch:Q", "demux_ff": f"{ctl}u_d.u_ff:CLK"}
for b in range(6):
    probe[f"ck{b}"] = f"{ctl}g_ch[{b}].u_ack.u_ff:CLK"
if a.write_only:
    probe = {k: v for k, v in probe.items() if k in ("wroot", "latch_g", "latch_q")}
for k, v in probe.items():
    i, pin = v.split(":")
    if i not in real or pin not in inst[i][1]:
        raise SystemExit(f"probe {k}: {v} is not in the netlist")  # ngspice would read 0 V
    lines.append(f"E_{k} p_{k} 0 {nn(v)} 0 1")
save = " ".join(f"v(p_{k})" for k in probe)
osdi = Path("build/osdi/psp103.osdi").resolve()
lines += [f".tran 5p {a.time}n", ".option method=gear reltol=2e-3 rshunt=1e12", ".control", f"pre_osdi {osdi}", f"save {save}", "run",
          "set wr_singlescale", "set wr_vecnames", f"wrdata {a.out.with_suffix('.dat').resolve()} {save}", "quit", ".endc", ".end"]
if a.write_only:
    h = a.vdd / 2
    meas = [f"meas tran w{n} trig v(p_latch_g) val={h} rise={n} targ v(p_latch_g) val={h} fall={n}" for n in (1, 2, 3)]
    meas += [f"meas tran q{n} find v(p_latch_q) at={t}n" for n, t in ((1, 7), (2, 14), (3, 21))]
    k = next(n for n, x in enumerate(lines) if x.startswith("wrdata"))
    lines[k:k + 1] = meas
a.out.write_text("\n".join(lines) + "\n")
print(f"{a.out}: {len(real)} cells, {len(nets)} nets, {lumped} other inputs as capacitors, {synthetic} replaced D inputs")
