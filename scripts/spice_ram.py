#!/usr/bin/env python3
"""Write a transistor-level ngspice netlist of the SRAM with its supply path.

usage: spice_ram.py path/to/ihp-sg13cmos5l src/ram OUTFILE [--corner tt] [--vdd 1.2]
           [--temp 25] [--period 6.07] [--ideal] [--wire 1.0] [--logic 24]
           [--width 0.55] [--extra 0] [--inductance 0.5]

Five accesses, one a period: write FF to F8, read it, write A5 to F8, read 07, which is
still 0, and read F8. That uses the first and the last row. All transistors
of the macro are in it, but the 30 cells of the other rows in a column are one cell of
30 times the size. The supply rises from 0, which is an easy start for ngspice, while a
small current into each cell makes it a 0. The first access is at 7 ns.

The supply path, from outside to inside (--ideal leaves all of it out):
  - 0.3 Ohm and 0.5 nH for bond wires and pads: a guess
  - the grid of the chip, for a tile in the middle: 1375 um of TopMetal1 to both sides
  - Tiny Tapeout's power switch tt_pg_1v5_ll_2: a PMOS, 3922.5 um wide
  - its three TopMetal1 straps over the tile, and the four of ground
  - our Metal4 stripes, the Metal3 stubs of the wrapper with all vias, and the
    Metal4 columns of the macro. Everything in the macro draws its current at the
    far end of the columns, which is worse than the truth.
Sheet and via resistances are the largest of the PDK, from its LEF; hot metal
has more. The decoupling cells of the tile are in, those of the macro as well.
--logic is the energy in pJ that the standard cells take at the same clock edge. The
default is what OpenSTA finds for a whole step, SPI interface included, from the
switching in the netlist simulation: too much, as it is not all at that edge.

The netlist of the macro has no wires. Capacitors stand in for them, times --wire,
from the lengths of metal in its GDS file: 50.8 mm of signal wire in all.
"""
import argparse
import re
from collections import Counter
from pathlib import Path

p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
p.add_argument("pdk", type=Path)
p.add_argument("ram", type=Path)
p.add_argument("out", type=Path)
p.add_argument("--corner", default="tt")
p.add_argument("--vdd", type=float, default=1.2)
p.add_argument("--temp", type=float, default=25)
p.add_argument("--period", type=float, default=6.07)
p.add_argument("--width", type=float, default=0.55, help="of the clock pulse, ns")
p.add_argument("--wire", type=float, default=1.0)
p.add_argument("--logic", type=float, default=24.0)
p.add_argument("--extra", type=float, default=0.0, help="Ohm more in the supply and in ground, for a margin")
p.add_argument("--inductance", type=float, default=0.5)
p.add_argument("--ideal", action="store_true")
a = p.parse_args()
MACRO = "RM_IHPSG13_1P_256x8_c3_bm_bist"

# ------------------------------------------------------------- Flat netlist
text = re.sub(r"\n\+", " ", (a.ram / "ram256x8_r90.cdl").read_text())
sub = {}
for m in re.finditer(r"^\.SUBCKT (\S+)(.*?)\n(.*?)^\.ENDS", text, re.S | re.M):
    sub[m[1]] = (m[2].split(), [l.split() for l in m[3].split("\n") if l.strip()])
parent = {}


def root(n):
    while parent.setdefault(n, n) != n:
        parent[n] = parent[parent[n]]
        n = parent[n]
    return n


mos, cells, word, bit = [], [], {}, {}


def flatten(name, path, conn):
    ports, body = sub[name]
    net = lambda n: conn[n] if n in conn else f"{path}{n}"
    for w in body:
        if w[0][0] == "R":  # joins two names of one net
            x, y = sorted((root(net(w[1])), root(net(w[2]))), key=len)
            parent[y] = x
        elif w[0][0] == "M":
            par = dict(x.split("=") for x in w[6:] if "=" in x)
            mos.append((f"{path}{w[0]}", [net(x) for x in w[1:5]], w[5], par))
        else:
            assert w[0][0] == "X", w
            k = w.index("/")
            inner = sub[w[k + 1]][0]
            assert len(inner) == k - 1, (name, w[0])
            if w[k + 1].endswith("_1P_BITKIT_CELL"):
                cells.append(c := f"{path}{w[0]}.")
                word[c], bit[c] = (net(w[1 + inner.index(q)]) for q in ("LWL", "BLT_BOT"))
            flatten(w[k + 1], f"{path}{w[0]}.", {q: net(x) for q, x in zip(inner, w[1:k])})


top = sub[MACRO][0]
flatten(MACRO, "", {x: x for x in top})


def nn(n):
    n = root(n)
    return "0" if n == "0" else re.sub(r"[^\w]", "_", n.replace("!", "")).lower()


# ------------------------------------------------------------- Models, one for each size
num = lambda s: float(s[:-1]) * {"n": 1e-9, "u": 1e-6}[s[-1]] if s[-1] in "nu" else float(s)
lib = (a.pdk / "libs.tech/ngspice/models/sg13g2_moslv_parm.lib").read_text()
card = {t: re.search(rf"^\.model sg13g2_lv_{t}_psp psp103va.*?(?=^\s*$|^\.|^\*)", lib, re.S | re.M)[0] for t in ("nmos", "pmos")}
sizes, dev = {}, []


def size(kind, w, l, ng):
    if (kind, w, l, ng) not in sizes:
        val = {"w": w, "l": l, "ng": ng, "rfmode": 0, "pre_layout": 1}
        name = f"{kind}{len(sizes)}"
        fill = lambda m: re.sub(r"\b(w|l|ng|rfmode|pre_layout)\b(?!\s*=[^=])", lambda x: f"({val[x[1]]:.6g})", m[0])
        sizes[kind, w, l, ng] = name, re.sub(r"'[^']*'", fill, card[kind].replace(f"sg13g2_lv_{kind}_psp", name))
    return sizes[kind, w, l, ng][0]


def mosfet(name, nodes, kind, w, l, ng, m=1):
    z1, z2 = 0.34e-6, 0.38e-6
    f = max(w / ng, 0.15e-6)
    if ng % 2:
        ad = as_ = f * (z1 + (ng - 1) / 2 * z2)
        pd = ps = 2 * (f * ((ng - 1) / 2 + 1) + z1 + (ng - 1) / 2 * z2)
    else:
        as_, ad = f * (2 * z1 + max(0, (ng - 2) / 2) * z2), f * z2 / 2 * ng
        ps, pd = 2 * (f * (2 + max(ng - 2, 0) / 2) + 2 * z1 + max(ng - 2, 0) / 2 * z2), (f + z2) * ng
    dev.append(f"N{name} {' '.join(nodes)} {size(kind, w, l, ng)} w={w:.5g} l={l:.5g} nf={ng} mult={m} as={as_:.5g} ad={ad:.5g} "
               f"ps={ps:.5g} pd={pd:.5g} dta=0 ngcon=2 delvto=0 factuo=1")


assert len(mos) == 16740 and len(cells) == 2048
row = {c: int(re.search(r"_(\d+)_$", nn(word[c]))[1]) for c in cells}
assert Counter(row.values()) == {r: 64 for r in range(32)}
column = {c: (nn(bit[c]), "abc"[(row[c] in (0, 31)) + (row[c] == 31)]) for c in cells}
first, used = {}, 0
for c in cells:
    first.setdefault(column[c], c)
for k, (name, nodes, kind, par) in enumerate(mos):
    c = name.rsplit(".", 1)[0] + "."
    many = 1
    if c in row and row[c] not in (0, 31):
        if first[column[c]] != c:
            continue
        many = 30
    used += 1
    mosfet(f"m{k}", [nn(x) for x in nodes], kind[8:], num(par["w"]), num(par["l"]), int(par.get("ng", 1)), many * int(par.get("m", 1)))
cells = list(first.values())
assert len(cells) == 3 * 64

# ------------------------------------------------------------- Wires of the macro
deg = Counter(nn(x) for _, nodes, _, _ in mos for x in nodes)
wires, pins = [], {nn(x) for x in top}
for n in deg:
    if re.match(r"v(dd|ss)", n) or n in pins:  # an input has 3 to 4 fF in all, says the .lib file
        continue
    if re.match(r"a_bl[ct]_[lr]_\d+_$", n):
        um = 68     # a bit line
    elif re.match(r"a_wl_[lr]_\d+_$", n):
        um = 164    # a word line, over half the array
    elif re.match(r"a_addr_(dec|col)_[lr]_\d+_$", n):
        um = 125    # along the four columns of one side
    elif re.match(r"a_[drw]clk_[np]_[lr]_\d+_$", n):
        um = 30     # from column to column
    elif re.match(r"a_\w+$", n) and "xc" not in n:
        um = 70     # address, clocks, enables in the middle
    else:
        um = 0 if re.search(r"xcell_\d+__n[ct]$", n) else 6
    c = 0.18 * um   # fF, the average of our own layout
    if c:
        wires.append((n, c * a.wire))

# ------------------------------------------------------------- Supply path
V, T = a.vdd, a.period
hot = 1 + 0.0033 * (a.temp - 25)
M34, TM, CUT, TOPCUT = 0.103 * hot, 0.021 * hot, 20 * hot, 4.0 * hot
net, count = [], 0
RISE = f"pwl(0 0 2n {V})"


def res(x, y, r):
    global count
    count += 1
    net.append(f"Rs{count} {x} {y} {r:.6g}")


tt_mid, pitch = 313.74 / 2, 79.38
strap = {"p": ([tt_mid + k * pitch for k in (-1, 0, 1)], 31.72), "g": ([tt_mid + k * pitch for k in (-1.5, -0.5, 0.5, 1.5)], 13.36)}
stripes = {"p": (82.68, 121.20, 163.20), "g": (79.58, 124.30, 166.30)}
if a.ideal:
    net += [f"Vsup vdd 0 {RISE}", "Vj vddarray vdd 0", "Vg vss 0 0", "Vt tile_p vdd 0", "Vu tile_g 0 0"]
else:
    lef = (a.ram / "ram256x8_r90.lef").read_text()
    stub = {}
    for k, n in (("p", "VPWR"), ("g", "VGND")):
        r = re.findall(r"RECT ([\d. ]+);", re.search(rf"PIN {n}\n(.*?)END {n}\n", lef, re.S)[1])
        stub[k] = [3.78 + (float(x.split()[1]) + float(x.split()[3])) / 2 for x in r]
        assert len(stub[k]) == 20
    net += [f"Vsup chip 0 {RISE}", f"Lp chip up1 {a.inductance}n", f"Lg 0 gnd1 {a.inductance}n"]
    grid = 1375 / 13.36 * TM / 2  # one strap of the chip, reached from two sides
    res("up1", "up", 0.3 + a.extra + grid / 4)
    res("gnd1", "gnd2", 0.3 + a.extra)
    for k in range(3):  # the switch, a third at each strap; its gate is at ground
        mosfet(f"sw{k}", [f"sw{k}", "gnd2", "up", "up"], "pmos", 7.5e-6 * 174, 0.2e-6, 174)
    for k in "pg":
        ys, wide = strap[k]
        for s, y in enumerate(ys):
            last, x0 = (f"sw{s}", -5) if k == "p" else ("gnd2", None)
            for i, x in enumerate(stripes[k]):
                here = f"tm_{k}{i}_{s}"
                res(last, here, grid if x0 is None else (x - x0) / wide * TM)
                last, x0 = here, x
                cuts = 2 * int(wide / 0.84)
                for j in range(3):
                    res(here, f"m4_{k}{i}_{s}_{j}", TOPCUT / (cuts / 3))
        for i in range(3):  # the Metal4 stripes, with a node wherever something is connected
            at = [(y + (j - 1) * wide / 3, f"m4_{k}{i}_{s}_{j}") for s, y in enumerate(ys) for j in range(3)]
            if i == 0:
                at += [(y, f"st_{k}{j}") for j, y in enumerate(stub[k])]
            at.sort()
            for (y1, n1), (y2, n2) in zip(at, at[1:]):
                res(n1, n2, max(y2 - y1, 0.05) / 2.1 * M34)
        middle = 1 if k == "p" else 1
        net.append(f"Vtile_{k} tile_{k} m4_{k}1_{middle}_1 0")
        res(f"m4_{k}1_{middle}_1", f"m4_{k}2_{middle}_1", 12.9 * hot / 40)  # Metal1 rails between the stripes
        for j in range(20):
            # stripe - 24 cuts - Metal3 stub - 10 cuts or more - Metal4 column
            res(f"st_{k}{j}", f"col_{k}{j}", CUT / 24 + 7.0 / 2.81 * M34 + CUT / 10)
            if k == "g":
                res(f"col_g{j}", "vss", 74.1 / 2.81 * M34)
            elif 8 <= j < 12:  # the four in the middle, for the decoders
                res(f"col_p{j}", "vdd", 74.1 / 2.81 * M34)
            else:
                res(f"col_p{j}", "vdd", 30.4 / 2.81 * M34)
                res(f"col_p{j}", "vddarray", 74.1 / 2.81 * M34)
    # Decoupling cells of the tile
    mosfet("dn", ["tile_g", "tile_p", "tile_g", "tile_g"], "nmos", 0.42e-6, 1e-6, 1, 95 + 2 * 154)
    mosfet("dp", ["tile_p", "tile_g", "tile_p", "tile_p"], "pmos", 1.0e-6, 1e-6, 1, 95 + 2 * 154)

# ------------------------------------------------------------- Accesses
ops = [("w", 0xF8, 0xFF), ("r", 0xF8, 0xFF), ("w", 0xF8, 0xA5), ("r", 0x07, 0x00), ("r", 0xF8, 0xA5)]
START, sl = 7.0, 0.08 * T / 6.07
wave = lambda pts: "pwl(" + " ".join(f"{t:.4f}n {v}" for t, v in pts) + ")"


def data(bits):
    """a new value half a period before each edge"""
    pts, old = [(0, bits[0])], bits[0]
    for k, b in enumerate(bits):
        if b != old:
            t = START + (k - 0.5) * T
            pts += [(t, old), (t + sl, b)]
            old = b
    return pts


sig = {"a_clk": [(0, 0)], "a_men": data([1] * 5), "a_wen": data([o[0] == "w" for o in ops]), "a_ren": data([o[0] == "r" for o in ops])}
for k in range(5):
    t = START + k * T
    sig["a_clk"] += [(t - sl / 2, 0), (t + sl / 2, 1), (t + a.width - sl / 2, 1), (t + a.width + sl / 2, 0)]
for b in range(8):
    sig[f"a_addr_{b}_"] = data([o[1] >> b & 1 for o in ops])
    sig[f"a_din_{b}_"] = data([o[2] >> b & 1 if o[0] == "w" else 0 for o in ops])
drive = []
for n, pts in sig.items():  # levels follow the supply of the standard cells that drive them
    drive += [f"V{n} x_{n} 0 {wave([(t, int(v)) for t, v in pts])}", f"B{n} y_{n} tile_g V=V(x_{n})*(V(tile_p)-V(tile_g))", f"R{n} y_{n} {n} 300"]
for x in top:
    n = nn(x)
    if n.startswith("a_bist"):
        drive.append(f"R{n} {n} tile_g 100")
    elif n == "a_dly" or n.startswith("a_bm"):
        drive.append(f"R{n} {n} tile_p 100")
    elif n.startswith("a_dout"):
        drive.append(f"C{n} {n} 0 15f")
if a.logic:  # a triangle, 0.3 ns up and 1.5 ns down
    q, up, down = a.logic / V, 0.3 * T / 6.07, 1.5 * T / 6.07
    peak = q / ((up + down) / 2)  # pC / ns = mA
    pts = [(0, 0)]
    for k in range(5):
        t = START + k * T
        pts += [(t, 0), (t + up, f"{peak:.4g}m"), (t + up + down, 0)]
    drive.append(f"Ilogic tile_p tile_g {wave(pts)}")

save = ["a_clk", "vdd", "vddarray", "vss", "tile_p", "tile_g"] + ([] if a.ideal else ["up", "gnd2", "sw1", "m4_p0_1_1", "m4_g0_1_1"]) + [f"a_dout_{b}_" for b in range(8)] + ["a_wl_l_0_", "a_wl_l_31_", "a_wl_l_1_"]
vec = " ".join(f"v({n})" for n in save) + " i(vsup)"
lines = [f"* SRAM {'on an ideal supply' if a.ideal else 'with its supply path'}, {a.corner} {V} V {a.temp} C, period {T} ns, start {START}",
         f".lib {a.pdk}/libs.tech/ngspice/models/cornerMOSlv.lib mos_{a.corner}", f".temp {a.temp}"]
lines += [c for _, c in sizes.values()] + dev + [f"Cw{k} {n} 0 {c:.4g}f" for k, (n, c) in enumerate(wires)] + net + drive
for k, c in enumerate(cells):
    i = 5 if row[c] in (0, 31) else 150
    lines.append(f"Iset{k} 0 {nn(c + 'NC')} pwl(0 0 2n {i}u 3n {i}u 3.5n 0)")
lines += [f".tran 10p {START + 5 * T:.3f}n", ".option method=gear reltol=2e-3 rshunt=1e12 klu", ".control",
          f"pre_osdi {Path('build/osdi/psp103.osdi').resolve()}", f"save {vec}", "run", "set wr_singlescale", "set wr_vecnames",
          f"wrdata {a.out.with_suffix('.dat').resolve()} {vec}", "quit", ".endc", ".end"]
a.out.write_text("\n".join(lines) + "\n")
print(f"{a.out}: {used} transistors for {len(mos)}, {len(sizes)} sizes, {len(wires)} wires with {sum(c for _, c in wires) / 1000:.2f} pF, "
      f"{count} resistors in the supply")
