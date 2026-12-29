"""Cells of a finished layout as an ngspice netlist: transistors from the PDK, wires from the SPEF file.
Used by spice_spi.py and spice_mutex.py."""
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from click_timing import RAM, Library, read_netlist, read_spef

OSDI = Path("build/osdi").resolve()


def nn(s):
    return re.sub(r"\W", "_", s)


class Layout:
    def __init__(self, final, pdk, ram=None):
        self.inst = read_netlist(next(final.glob("nl/*.nl.v")))
        self.spef = read_spef(next(final.glob("spef/nom*/*.spef")))
        ref = pdk / "libs.ref/sg13cmos5l_stdcell"
        self.lib = Library(ref / "lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib", {c for c, _ in self.inst.values()} - {RAM})
        if any(c == RAM for c, _ in self.inst.values()):
            self.lib.cells |= Library(ram / f"{RAM}_typ_1p20V_25C.lib", {RAM}).cells
        self.order, self.body = {}, {}
        for m in re.finditer(r"^\.subckt\s+(\S+)\s+(.*?)$.*?^\.ends", (ref / "spice/sg13cmos5l_stdcell.spice").read_text(), re.M | re.I | re.S):
            self.order[m[1]], self.body[m[1]] = m[2].split(), m[0]
        self.driver, self.loads = {}, {}
        for i, (c, pins) in self.inst.items():
            for pin, net in pins.items():
                if pin in self.lib.cells[c]["out"]:
                    self.driver[net] = i
                elif pin in self.lib.cells[c]["cap"]:
                    self.loads.setdefault(net, []).append((i, pin))
        self.used, self.real, self.fixed = set(), set(), {}

    def is_ff(self, i):
        return "_dfrb" in self.inst[i][0]

    def simple(self, i):
        return re.search(r"_(inv|buf|dlygate\w*)_\d+$", self.inst[i][0]) is not None

    def net(self, i, pin):
        return self.inst[i][1][pin]

    def out(self, i):
        return next(n for p, n in self.inst[i][1].items() if p in self.lib.cells[self.inst[i][0]]["out"])

    def back(self, i, pin):
        """Everything between a flip-flop and this input, if it is only buffers and inverters. Returns the flip-flop."""
        d = self.driver[self.net(i, pin)]
        self.real.add(d)
        return d if not self.simple(d) else self.back(d, "A")

    def netlist(self):
        """Lines for the cells in self.real. self.fixed: node for an input pin '<cell>:<pin>' or for a net."""
        lines, nets = [], set()
        for i in sorted(self.real):
            c, pins = self.inst[i]
            self.used.add(c)
            nodes = []
            for p in self.order[c]:
                if p in ("VDD", "VSS"):
                    nodes.append("vdd" if p == "VDD" else "0")
                elif f"{i}:{p}" in self.fixed:
                    nodes.append(self.fixed[f"{i}:{p}"])
                elif p in pins:
                    nodes.append(nn(f"{i}:{p}"))
                    nets.add(pins[p])
                else:
                    nodes.append(nn(f"open {i}:{p}"))
            lines.append(f"X{nn(i)} {' '.join(nodes)} {c}")
        k = 0
        for net in sorted(nets):
            _, caps, res = self.spef.get(net, (0, {}, []))
            for node, c in caps.items():
                if c > 0:
                    lines.append(f"Cw{k} {nn(node)} 0 {c}p")
                    k += 1
            for x, y, r in res:
                lines.append(f"Rw{k} {nn(x)} {nn(y)} {max(r * 1000, 0.01)}")
                k += 1
            for i, pin in self.loads.get(net, []):
                if i not in self.real or f"{i}:{pin}" in self.fixed:
                    lines.append(f"Cp{k} {nn(f'{i}:{pin}')} 0 {self.lib.cells[self.inst[i][0]]['cap'][pin]}p")
                    k += 1
            d = self.driver.get(net)
            if d not in self.real:
                if net not in self.fixed:
                    raise SystemExit(f"net {net}, driven by {d}, needs a source")
                port = nn(net) if d is None else nn(f"{d}:" + next(p for p, n in self.inst[d][1].items() if n == net))
                if d is None and not any(nn(x) == port for r in res for x in r[:2]):
                    port = next(nn(x) for r in res for x in r[:2] if nn(x).startswith(port))
                lines.append(f"Ro{k} {self.fixed[net]} {port} 50")
                k += 1
        return lines

    def cell(self, name, kind, **pins):
        """An extra cell that is not in this layout"""
        kind = "sg13cmos5l_" + kind
        self.used.add(kind)
        pins = {"VDD": "vdd", "VSS": "0", **pins}
        return f"X{name} {' '.join(pins[p] for p in self.order[kind])} {kind}"

    def models(self, mismatch=False):
        b = [self.body[c] for c in sorted(self.used)]
        return [re.sub(r"^(X.*\bsg13_lv_[np]mos\b.*)$", r"\1 mm_ok=1", x, flags=re.M) for x in b] if mismatch else b


CORNERS = {"fast": ("ff", "bcs", 1.32, 3.6, -40), "typ": ("tt", "typ", 1.2, 3.3, 25), "slow": ("ss", "wcs", 1.08, 3.0, 125)}
