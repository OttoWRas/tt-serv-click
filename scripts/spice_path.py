#!/usr/bin/env python3
"""Write a transistor-level netlist of the slowest logic path of a layout.

usage: spice_path.py runs/wokwi/final path/to/ihp-sg13cmos5l OUTFILE CORNER VDD TEMP

The path is the one click_timing.py finds in the slow corner. Its cells and
wires are real; other loads are capacitors, and the other inputs of its cells
are tied so that the edge passes through. Prints the measured time from the
clock of the first flip-flop to the data input of the last as "path".
"""
import itertools
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from click_timing import RISE, Checker, Design, Library, read_netlist, read_spef

final, pdk, out = map(Path, sys.argv[1:4])
corner, vdd, temp = sys.argv[4], float(sys.argv[5]), sys.argv[6]
ref = pdk / "libs.ref/sg13cmos5l_stdcell"
libfile = ref / "lib/sg13cmos5l_stdcell_slow_1p08V_125C.lib"
inst, spef = read_netlist(next(final.glob("nl/*.nl.v"))), read_spef(next(final.glob("spef/nom*/*.spef")))
lib = Library(libfile, {c for c, _ in inst.values()})
check = Checker(Design(inst, spef, lib), 1.1, False)
check.run()
path, when = check.slowest
sub = {m[1]: (m[2].split(), m[0]) for m in re.finditer(
    r"^\.subckt\s+(\S+)\s+(.*?)$.*?^\.ends", (ref / "spice/sg13cmos5l_stdcell.spice").read_text(), re.M | re.I | re.S)}
text = libfile.read_text()


def function(cell, pin):
    body = text[re.search(rf"\n\s*cell\s*\(\s*\"?{cell}\"?\s*\)", text).end():]
    f = re.search(rf"\n\s*pin\s*\(\s*\"?{pin}\"?\s*\).*?function\s*:\s*\"([^\"]*)\"", body, re.S)[1]
    f = re.sub(r"!", " not ", f).replace("*", " and ").replace("&", " and ").replace("+", " or ").replace("|", " or ")
    if "^" in f:
        raise SystemExit(f"{cell}: XOR in the function is not handled")
    return f


def nn(s):
    return re.sub(r"\W", "_", s)


step = [(p.rsplit("/", 1) + [e]) for p, e in path]  # [instance, pin, edge]
lines = [f"* slowest path, {corner} {vdd} V {temp} C", f".lib {pdk}/libs.tech/ngspice/models/cornerMOSlv.lib mos_{corner}", f".temp {temp}"]
cells = {inst[i][0] for i, _, _ in step[:-1]}
lines += [sub[c][1] for c in sorted(cells)] + [f"Vdd VDD 0 {vdd}", f"Vrst rst_n 0 pwl(0 0 1n 0 1.1n {vdd})"]
first, last = step[0][0], step[-1]
q = step[1][2]
lines += [f"Vc clk 0 pulse(0 {vdd} 2n 0.1n 0.1n 2n 14n)",
          f"Vd d0 0 pwl(0 {0 if q == RISE else vdd} 8n {0 if q == RISE else vdd} 8.1n {vdd if q == RISE else 0})"]
for k in range(0, len(step) - 1, 2):
    (i, a, ea), (_, y, ey) = step[k], step[k + 1]
    cell, pins = inst[i]
    if k == 0:
        val = {"CLK": "clk", "D": "d0", "RESET_B": "rst_n"}
    else:
        f = function(cell, y)
        side = [p for p in pins if p not in (a, y)]
        good = [dict(zip(side, v)) for v in itertools.product((0, 1), repeat=len(side))
                if bool(eval(f, {}, {**dict(zip(side, v)), a: ea != RISE})) == (ey != RISE)
                and bool(eval(f, {}, {**dict(zip(side, v)), a: ea == RISE})) == (ey == RISE)]
        val = {p: "VDD" if v else "0" for p, v in good[0].items()}
        val[a] = nn(f"{i}:{a}")
    val.update({y: nn(f"{i}:{y}"), "VDD": "VDD", "VSS": "0"})
    lines.append(f"X{k} {' '.join(val.get(p, 'nc' + str(k)) for p in sub[cell][0])} {cell}")
    net = pins[y]
    _, caps, res = spef[net]
    for n, (node, c) in enumerate(caps.items()):
        lines.append(f"Cw{k}_{n} {nn(node)} 0 {c}p")
    for n, (x, z, r) in enumerate(res):
        lines.append(f"Rw{k}_{n} {nn(x)} {nn(z)} {max(r * 1000, 0.01)}")
    for n, (j, (c, p)) in enumerate((j, x) for j, x in inst.items() if net in x[1].values()):
        for pin, m in p.items():
            if m == net and pin not in lib.cells[c]["out"] and (j, pin) != tuple(step[k + 2][:2]):
                lines.append(f"Cp{k}_{n}_{pin} {nn(f'{j}:{pin}')} 0 {lib.cells[c]['cap'][pin]}p")
end = nn(f"{last[0]}:{last[1]}")
lines += [f"Cend {end} 0 {lib.cells[inst[last[0]][0]]['cap'][last[1]]}p", ".option method=gear reltol=2e-3 rshunt=1e12", ".tran 5p 28n",
          ".control", f"pre_osdi {Path('build/osdi/psp103.osdi').resolve()}", "run",
          f"meas tran path trig v(clk) val={vdd / 2} rise=2 targ v({end}) val={vdd / 2} {'rise' if last[2] == RISE else 'fall'}=last", "quit", ".endc", ".end"]
out.write_text("\n".join(lines) + "\n")
print(f"{out}: {len(step) // 2} cells from {path[0][0]} to {path[-1][0]}; calculated in the slow corner {when[path[-1]] - when[path[0]]:.3f} ns")
