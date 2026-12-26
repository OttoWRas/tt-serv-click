#!/usr/bin/env python3
"""Timing check of the self-timed control on the finished layout.

usage: click_timing.py runs/wokwi/final path/to/sg13cmos5l_stdcell/lib
           [--margin 1.20] [--paths] [--compare] [--sdf OUTDIR]

  --paths    print the slowest and the shortest path behind the main checks
  --compare  compare the gate delays with those OpenSTA wrote to the SDF files
  --sdf      write SDF files in which delays that OpenSTA left at zero are
             filled in, for scripts/sdf_sim.sh

Normal timing analysis needs to be told the clock period; here the period is a
result, and the control is a loop, which such tools cut open. This script reads
the netlist, the extracted wires (SPEF) and the cell library, calculates all
delays with the library's own tables, and follows one step of the CPU, from the
demux firing at time 0. Rising and falling edges are kept apart. Setup, hold
and minimum pulse width come from the library too, at the actual slopes.

Every check compares the earliest arrival of one signal with the latest of
another, in the same corner, and there are two targets for the margin:

  step time     1.10 at the fastest delay setting and 1.50 at the next one.
                It can still be changed on the finished chip.
  fixed races   1.20 (--margin): hold, latch, join and pulse widths, and all
                of the SPI interface. Nothing can change them later. SPICE gave
                pulses up to 9 % narrower than calculated here, which the
                margin has to cover as well.

The SPI interface has a pausible clock that waits for its own SCK edge to come
back through the pin. The checks take the shortest pin delay there can be, that
of the unloaded pads alone; anything more only adds margin.

The timer counts cycles of the clk pin. A mutex decides who has the count, a tick
that changes it or the CPU that reads it. The checks are that the count has
settled when the CPU copies it right after a tick, that it stays until then, and
that a tick which had to wait for the CPU is done before the next one. How long
the mutex takes to decide a tie is not checked here: that only makes either side
wait, and takes SPICE to see.

The exit status is 0 if all targets are met.
"""
import argparse
import math
import re
import sys
from bisect import bisect_right
from collections import defaultdict
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

RISE, FALL = 0, 1
EDGE = "^v"
EARLY, LATE = 0, 1
STEP_GOAL = [1.1, 1.5, 1.5, 1.5]  # for each delay setting
RAM = "ram256x8_r90"  # the SRAM macro; its clock is one of block SEQ
PORT_SLEW = 0.5  # ns, at the input pins of the chip
# Both ways through a pad without load, fast corner of the IHP I/O library (ns)
PIN = 1.2
# Limits of the memories (W25Q128JV and APS6404L, the stricter one), in ns
MEM_VALID, MEM_SETUP, MEM_HOLD, MEM_PERIOD, MEM_DESELECT, RAM_DESELECT = 6.0, 3.0, 3.0, 9.17, 10.0, 18.0
CLK_PERIOD = 15.0  # ns: the fastest clock that Tiny Tapeout supplies


# ------------------------------------------------------------- Cell library
class Table:
    def __init__(self, group):
        def nums(key):
            return [float(x) for x in re.findall(r"[-+.\deE]+", " ".join(group.get(key, [])))]
        self.x, self.y, v = nums("index_1"), nums("index_2"), nums("values")
        n = len(self.y) or 1
        self.v = [v[i:i + n] for i in range(0, len(v), n)]

    @staticmethod
    def _at(axis, p):
        """Interval and position in it; beyond the ends the slope continues."""
        if len(axis) < 2:
            return 0, 0.0
        i = min(max(bisect_right(axis, p) - 1, 0), len(axis) - 2)
        return i, (p - axis[i]) / (axis[i + 1] - axis[i])

    def __call__(self, x, y=0.0):
        i, a = self._at(self.x, x)
        j, b = self._at(self.y, y)
        r0, r1 = self.v[i], self.v[min(i + 1, len(self.v) - 1)]
        k = min(j + 1, len(r0) - 1)
        return (1 - a) * ((1 - b) * r0[j] + b * r0[k]) + a * ((1 - b) * r1[j] + b * r1[k])


def parse_group(tokens, pos):
    """Liberty group body -> {"attr": [values], "group": [(args, body), ...]}"""
    out = {}
    while True:
        m = tokens[pos]
        pos += 1
        if m[0] == "}":
            return out, pos
        name, args, colon, opens = m[1], m[2], m[3], m[4]
        if opens:
            body, pos = parse_group(tokens, pos)
            out.setdefault("{" + name, []).append(((args or "").strip(' "'), body))
        else:
            out.setdefault(name, []).append((colon if colon is not None else args).strip(' "'))


class Library:
    TOKEN = re.compile(r'(\w+)\s*(?:\(([^)]*)\)\s*(?:;|(?=\{))?|:\s*((?:"[^"]*"|[^;"])*);)\s*(\{)?|\}')

    def __init__(self, path, used, more=()):
        self.cells = {}
        self.read(path, used)
        for p in more:
            self.read(p, used)
        missing = used - set(self.cells)
        if missing:
            raise SystemExit(f"{path.name}: no cells {sorted(missing)}")

    def read(self, path, used):
        text = re.sub(r"/\*.*?\*/", "", path.read_text(), flags=re.S).replace("\\\n", " ")
        # The files of the SRAM leave out semicolons after some attributes
        text = re.sub(r'(\w+\s*:\s*"[^"\n]*")[ \t]*\n', r"\1;\n", text)
        for part in re.split(r"\n\s*cell\s*\(", text)[1:]:
            name = part[:part.index(")")].strip(' "')
            if name not in used:
                continue
            tokens = [m for m in self.TOKEN.finditer(part, part.index("{") + 1)]
            group = parse_group(tokens, 0)[0]
            self.cells[name] = self.ram(group) if name == RAM else self.cell(group)

    @classmethod
    def ram(cls, g):
        """Buses become single pins, and the tables get the order of the standard cells"""
        pins = [p for p in g["{pin"]]
        for bus, b in g["{bus"]:
            inner = {n: q for n, q in b.get("{pin", [])}
            whole = inner.get(f"{bus}[7:0]", {})
            for i in range(8):
                one = inner.get(f"{bus}[{i}]", {})
                pins.append((f"{bus}[{i}]", {"direction": b.get("direction") or whole["direction"],
                                             "capacitance": one.get("capacitance") or b["capacitance"],
                                             "{timing": b.get("{timing", []) + whole.get("{timing", [])}))
        c = cls.cell({"{pin": pins})
        c["limit"] = [(k, p, r, {w: (lambda a, b=0.0, f=f: f(b, a)) for w, f in tab.items()} if k != "min_pulse_width" else tab)
                      for k, p, r, tab in c["limit"]]
        c["arcs"] = [(*a[:5], lambda s, load, f=a[5]: f(load)) for a in c["arcs"]]
        return c

    @staticmethod
    def cell(g):
        c = {"cap": {}, "out": set(), "arcs": [], "limit": []}
        for pin, p in g.get("{pin", []):
            c["cap"][pin] = float(p.get("capacitance", ["0"])[0])
            if p["direction"][0] == "output":
                c["out"].add(pin)
            for _, t in p.get("{timing", []):
                kind = t.get("timing_type", ["combinational"])[0]
                rel = t["related_pin"][0]
                tab = {k[1:]: Table(v[0][1]) for k, v in t.items() if k[0] == "{"}
                if pin not in c["out"]:
                    c["limit"].append((kind, pin, rel, tab))
                elif kind in ("combinational", "rising_edge", "falling_edge"):
                    sense = t.get("timing_sense", ["non_unate"])[0]
                    for oe, w in ((RISE, "rise"), (FALL, "fall")):
                        if f"cell_{w}" not in tab:
                            continue
                        if kind == "rising_edge":
                            ins = [RISE]
                        elif kind == "falling_edge":
                            ins = [FALL]
                        else:
                            ins = {"positive_unate": [oe], "negative_unate": [1 - oe]}.get(sense, [RISE, FALL])
                        for ie in ins:
                            c["arcs"].append((rel, ie, pin, oe, tab[f"cell_{w}"], tab[f"{w}_transition"]))
        return c


# ------------------------------------------------------------- Netlist, wires
def clean(name):
    return name.replace("\\", "").strip()


def read_netlist(path):
    """instance -> (cell type, {pin: net})"""
    inst = {}
    text = path.read_text()
    for m in re.finditer(r"^\s*(sg13\w+|" + RAM + r")\s+(\\\S+\s|\w+)\s*\((.*?)\);", text, re.M | re.S):
        if re.search(r"_(fill|decap|antenna)", m[1]):
            continue
        pins = {p: clean(n) for p, n in re.findall(r"\.(\w+)\s*\(\s*(\\\S+\s|[^)]*?)\s*\)", m[3])}
        for p in [p for p, n in pins.items() if n.startswith("{")]:
            bits = [clean(n) for n in pins.pop(p).strip("{}").split(",")]
            pins.update({f"{p}[{i}]": n for i, n in enumerate(reversed(bits))})
        inst[clean(m[2])] = (m[1], pins)
    return inst


def read_spef(path):
    """net -> (wire capacitance, {node: capacitance}, [(node, node, kohm)])"""
    names, nets = {}, {}
    net = section = None
    ohm = 1000

    def node(tok):
        base, _, tail = tok.partition(":")
        return names.get(base, clean(base)) + (":" + tail if tail else "")

    for line in path.read_text().splitlines():
        w = line.split()
        if not w:
            continue
        if w[0] == "*R_UNIT":
            ohm = 1 if w[2] == "KOHM" else 1000
        elif w[0] == "*NAME_MAP":
            section = "names"
        elif w[0] == "*D_NET":
            net = nets[node(w[1])] = (float(w[2]), defaultdict(float), [])
            section = None
        elif w[0] in ("*CONN", "*CAP", "*RES", "*END", "*PORTS"):
            section = w[0]
        elif section == "names" and len(w) == 2:
            names[w[0]] = clean(w[1])
        elif section == "*CAP":
            # The other end of a coupling capacitor counts as a quiet neighbour
            net[1][node(w[1])] += float(w[-1])
        elif section == "*RES":
            net[2].append((node(w[1]), node(w[2]), float(w[3]) / ohm))  # kohm * pF = ns
    return nets


# ------------------------------------------------------------- Delays
class Design:
    def __init__(self, inst, spef, lib):
        self.inst, self.lib = inst, lib
        self.kind = {i: c for i, (c, _) in inst.items()}
        drivers, loads = {}, defaultdict(list)
        for i, (c, pins) in inst.items():
            for p, n in pins.items():
                if p in lib.cells[c]["out"]:
                    drivers[n] = (i, p)
                elif p in lib.cells[c]["cap"]:
                    loads[n].append((i, p))
        # Arcs: from node -> [(to node, how)]; node = (pin name, edge)
        self.load, self.wire = {}, {}
        self.fwd, self.rev = defaultdict(list), defaultdict(list)

        def arc(a, b, how):
            self.fwd[a].append((b, how))
            self.rev[b].append((a, how))

        for n, (di, dp) in drivers.items():
            total, caps, res = spef.get(n, (0.0, {}, []))
            if loads[n] and n not in spef:
                raise SystemExit(f"net {n} is not in the SPEF file")
            pin_cap = {f"{i}:{p}": lib.cells[self.kind[i]]["cap"][p] for i, p in loads[n]}
            drv = f"{di}/{dp}"
            self.load[drv] = sum(caps.values()) + sum(pin_cap.values())
            elmore = self.elmore(f"{di}:{dp}", caps, pin_cap, res)
            for i, p in loads[n]:
                key = f"{i}:{p}"
                if res and key not in elmore:
                    raise SystemExit(f"net {n}: {key} is not connected in the SPEF file")
                for e in (RISE, FALL):
                    arc((drv, e), (f"{i}/{p}", e), elmore.get(key, 0.0))
        for n in set(loads) - set(drivers):  # input pins of the chip
            if n in spef:
                pin_cap = {f"{i}:{p}": lib.cells[self.kind[i]]["cap"][p] for i, p in loads[n]}
                for key, t in self.elmore(n, spef[n][1], pin_cap, spef[n][2]).items():
                    if key in pin_cap:
                        for e in (RISE, FALL):
                            arc((f"{n}/PORT", e), (key.replace(":", "/"), e), t)
        for i, (c, pins) in inst.items():
            for ip, ie, op, oe, delay, slew in lib.cells[c]["arcs"]:
                if ip in pins and op in pins:
                    arc((f"{i}/{ip}", ie), (f"{i}/{op}", oe), (delay, slew, f"{i}/{op}"))
        self.solve()

    @staticmethod
    def elmore(root, caps, pin_cap, res):
        adj = defaultdict(list)
        for a, b, r in res:
            adj[a].append((b, r))
            adj[b].append((a, r))
        order, parent = [root], {root: (None, 0.0)}
        for n in order:
            for m, r in adj[n]:
                if m not in parent:
                    parent[m] = (n, r)
                    order.append(m)
        below = {n: caps.get(n, 0.0) + pin_cap.get(n, 0.0) for n in order}
        for n in reversed(order[1:]):
            below[parent[n][0]] += below[n]
        t = {root: 0.0}
        for n in order[1:]:
            up, r = parent[n]
            t[n] = t[up] + r * below[n]
        return t

    def components(self):
        """Strongly connected components in topological order (Tarjan)."""
        index, low, on, stack, out = {}, {}, set(), [], []
        nodes = set(self.fwd) | set(self.rev)
        for root in nodes:
            if root in index:
                continue
            work = [(root, iter(self.fwd.get(root, ())))]
            index[root] = low[root] = len(index)
            stack.append(root)
            on.add(root)
            while work:
                n, it = work[-1]
                for m, _ in it:
                    if m not in index:
                        index[m] = low[m] = len(index)
                        stack.append(m)
                        on.add(m)
                        work.append((m, iter(self.fwd.get(m, ()))))
                        break
                    if m in on:
                        low[n] = min(low[n], index[m])
                else:
                    work.pop()
                    if work:
                        low[work[-1][0]] = min(low[work[-1][0]], low[n])
                    if low[n] == index[n]:
                        comp = []
                        while True:
                            m = stack.pop()
                            on.discard(m)
                            comp.append(m)
                            if m == n:
                                break
                        out.append(comp)
        return out[::-1]

    def solve(self):
        """Slopes and delays everywhere. A loop is repeated until it settles:
        the slope after a gate hardly depends on the slope before it."""
        self.slew = defaultdict(lambda: [PORT_SLEW, PORT_SLEW])
        self.loops = []
        for comp in self.components():
            comp.reverse()
            if len(comp) > 1:
                self.loops.append(comp)
                for n in comp:
                    self.slew[n] = [0.1, 0.1]
            for _ in range(100):
                change = 0.0
                for n in comp:
                    if n not in self.rev:
                        continue
                    new = [math.inf, 0.0]
                    for a, how in self.rev[n]:
                        s = self.slew[a]
                        for k in (EARLY, LATE):
                            if isinstance(how, float):
                                x = math.hypot(s[k], math.log(4) * how)  # 20-80 %
                            else:
                                x = how[1](s[k], self.load[how[2]])
                            new[k] = min(new[k], x) if k == EARLY else max(new[k], x)
                    change = max(change, *(abs(x - y) for x, y in zip(new, self.slew[n])))
                    self.slew[n] = new
                if len(comp) == 1 or change < 1e-5:
                    break
            else:
                raise SystemExit(f"slopes do not settle in the loop at {comp[0]}")

    def delay(self, a, how, late):
        if isinstance(how, float):
            return how if late else how * math.log(2)
        d = [how[0](s, self.load[how[2]]) for s in self.slew[a]]
        return max(d) if late else min(d)


# ------------------------------------------------------------- Walker
class Walk:
    """Earliest or latest arrival at every node reachable from `start`.

    start: {node: time}. The walk does not continue through nodes in `stop`
    (except the start itself) or use arcs in `cut`. Loops that remain are an
    error, reported with their pins: every loop has to be cut on purpose.
    """

    def __init__(self, design, start, late, stop=(), cut=()):
        self.d, self.start = design, start
        stop, cut = set(stop) - set(start), set(cut)

        def nexts(n):
            if n in stop:
                return
            for m, how in design.fwd.get(n, ()):
                if m not in start and (n[0], m[0]) not in cut:
                    yield m, how

        state, order = {}, []
        for s in start:
            if s in state:
                continue
            state[s] = 1
            work = [(s, nexts(s))]
            while work:
                n, it = work[-1]
                for m, _ in it:
                    if m not in state:
                        state[m] = 1
                        work.append((m, nexts(m)))
                        break
                    if state[m] == 1:
                        path = [w[0] for w in work]
                        loop = path[path.index(m):]
                        raise SystemExit("uncut loop: " + " > ".join(p + EDGE[e] for p, e in loop))
                else:
                    state[n] = 2
                    order.append(n)
                    work.pop()
        self.t, self.back = dict(start), {}
        for n in reversed(order):
            for m, how in nexts(n):
                x = self.t[n] + design.delay(n, how, late)
                if m not in self.t or (x > self.t[m] if late else x < self.t[m]):
                    self.t[m] = x
                    self.back[m] = n

    def at(self, pin, edge=None):
        """Arrival at a pin, for one edge or for the worst/first of both"""
        return self.t[(pin, edge)]

    def nodes(self, node):
        out = [node]
        while node in self.back:
            node = self.back[node]
            out.append(node)
        return out

    def path(self, node):
        out = self.nodes(node)
        return "\n".join(f"        {self.t[(p, e)]:7.3f} {EDGE[e]} {p}  ({self.d.kind.get(p.rsplit('/', 1)[0], '')[11:]})"
                         for p, e in reversed(out) if p.rsplit("/", 1)[1] in ("X", "Y", "Q") or (p, e) in (out[0], out[-1]))


# ------------------------------------------------------------- Checks
class Checker:
    def __init__(self, d, margin, paths):
        self.d, self.margin, self.paths, self.ok = d, margin, paths, True
        self.ff = {i for i, c in d.kind.items() if "_dfrb" in c}
        self.latch = {i for i, c in d.kind.items() if "_dlhrq" in c and i.endswith("u_latch")}
        self.gates = {i for i in d.kind if re.search(r"u_(rf|ram)\..*u_gate$", i)}
        # Data pins and clock pin of everything that has a clock
        self.data = {i: ("D",) for i in self.ff}
        self.ck = {i: "CLK" for i in self.ff}
        for i, c in d.kind.items():
            if c == RAM:
                self.ck[i] = "A_CLK"
                self.data[i] = sorted({p for _, p, _, _ in d.lib.cells[c]["limit"] if p != "A_CLK" and "BIST" not in p})
        self.regs = {(f"{i}/{p}", e) for i in d.kind if re.search("_df|_dl[hl]", d.kind[i])
                     for p in ("D", "CLK", "GATE", "GATE_N") for e in (RISE, FALL)}
        self.regs |= {(f"{i}/{p}", e) for i, c in d.kind.items() if c == RAM for p in (*self.data[i], "A_CLK") for e in (RISE, FALL)}
        self.lines = []

    def say(self, s):
        self.lines.append(s)

    def inst(self, tail):
        hits = [i for i in self.d.kind if ("." + i).endswith("." + tail)]
        if len(hits) != 1:
            raise SystemExit(f"{tail}: expected one cell, found {hits}")
        return hits[0]

    def limit(self, inst, kind, pin, edge, ref_edge=None, ref=None):
        """Library limit at the slopes of this layout, the worst of early/late"""
        w = "rise_constraint" if edge == RISE else "fall_constraint"
        found = [t[w] for k, p, _, t in self.d.lib.cells[self.d.kind[inst]]["limit"] if k == kind and p == pin and w in t]
        if not found:
            raise SystemExit(f"{self.d.kind[inst]}: no {kind} for {pin} in the library")
        s = self.d.slew[(f"{inst}/{pin}", edge)]
        r = self.d.slew[(f"{inst}/{ref}", ref_edge)] if ref else [0.0]
        return max(t(a, b) for t in found for a in s for b in r)

    def after(self, name, early, late, note="", margin=None):
        """early must come after late, with the margin on the late side"""
        good = early > late + ((margin or self.margin) - 1) * abs(late)
        self.ok &= good
        self.say(f"  {name:7s} {early:6.2f} after {late:6.2f}  slack {early - late:5.2f} ns  {'ok' if good else 'TOO SHORT'}  {note}")

    def run(self):
        d, regs = self.d, self.regs
        both = (RISE, FALL)
        x = {k: self.inst(v) for k, v in dict(
            droot="u_ctrl.u_d_root.u_root", d="u_ctrl.u_d.u_ff", r="u_ctrl.u_r.u_ff", w="u_ctrl.u_w.u_ff",
            join="u_ctrl.u_join.u_and", tap="u_ctrl.u_delay.u_tap.u_mux", dfull="u_ctrl.u_d_full.u_full",
            wfull="u_ctrl.u_w_full.u_full").items()}
        blocks = sorted(int(m[1]) for i in d.kind if (m := re.search(r"u_ctrl\.g_ch\[(\d+)\]\.u_go\.", i)))
        root = {b: self.inst(f"u_ctrl.g_ch[{b}].u_blk_root.u_root") for b in blocks}
        ack = {b: self.inst(f"u_ctrl.g_ch[{b}].u_ack.u_ff") for b in blocks}
        go = {b: self.inst(f"u_ctrl.g_ch[{b}].u_go.u_full") for b in blocks}
        d0 = (f"{x['droot']}/X", RISE)
        control = {i for i in self.ff if ".u_ctrl." in i}
        # The two gates of the timer's mutex drive each other
        mutex = {(f"{i}/B", f"{i}/Y") for i in d.kind if re.search(r"u_timer\.u_mutex\.u_nand\d$", i)}

        def walk(start, late, stop=(), cut=()):
            return Walk(d, start, late, regs | set(stop), mutex | set(cut))

        def clocks(w):
            return {n: t for n, t in w.t.items() if n[0].endswith(("/CLK", "/A_CLK")) and n[1] == RISE}

        # The demux fires; its requests fire the blocks. Clocks inside a block
        # are kept relative to the root of that block.
        dem = {k: clocks(walk({d0: 0.0}, k)) for k in both}
        fire = {k: walk(dem[k], k, stop=[(f"{root[b]}/X", e) for b in blocks for e in both]) for k in both}
        t_root = {k: {b: fire[k].t[(f"{root[b]}/X", RISE)] for b in blocks} for k in both}
        local = {k: {b: clocks(walk({(f"{root[b]}/X", RISE): 0.0}, k)) for b in blocks} for k in both}
        clk = {k: {n: t_root[k][b] + t for b in blocks for n, t in local[k][b].items()} for k in both}
        # Data of all blocks. The acknowledges only count in the control ring.
        ack_q = {(f"{ack[b]}/CLK", RISE) for b in blocks}
        go_b = [(f"{g}/{p}", f"{g}/X") for g in go.values() for p in ("A", "B")]
        slow = walk({n: t for n, t in clk[LATE].items() if n not in ack_q}, LATE)

        def setup(ff_clk, worst=True):
            """[(time needed between two firings, D node)]"""
            out = []
            for (pin, _), early in ff_clk.items():
                i = pin.rpartition("/")[0]
                for p in self.data.get(i, ()):
                    for e in both:
                        if (f"{i}/{p}", e) in slow.t:
                            out.append((slow.t[(f"{i}/{p}", e)] + self.limit(i, "setup_rising", p, e, RISE, self.ck[i]) - early, (f"{i}/{p}", e)))
            return max(out)

        need, need_at = setup({n: t for n, t in clk[EARLY].items() if n not in ack_q})
        self.slowest = slow.nodes(need_at)[::-1], slow.t  # for spice_path.py
        dneed, dneed_at = setup(dem[EARLY])
        enable = {(f"{g}/B", e) for g in self.gates for e in both} & set(slow.t)
        lat_d = {(f"{i}/D", e) for i in self.latch for e in both} & set(slow.t)
        wneed, wneed_at = max((slow.t[n], n) for n in enable | lat_d)
        self.say(f"  blocks fire {min(t_root[EARLY].values()):.2f}-{max(clk[LATE].values()):.2f} ns after the demux; "
                 f"needed: step {need:.2f}, block select {dneed:.2f}, register file input {wneed:.2f} ns")
        for m in (i for i, c in d.kind.items() if c == RAM):
            at = f"{m}/A_CLK"
            sneed, sneed_at = setup({(at, RISE): clk[EARLY][(at, RISE)]})
            dout = max(t for (pin, _), t in slow.t.items() if pin.startswith(f"{m}/A_DOUT"))
            self.say(f"  SRAM: clock {clk[EARLY][(at, RISE)]:.2f}-{clk[LATE][(at, RISE)]:.2f}, output by {dout:.2f} ns; "
                     f"its own inputs need a step of {sneed:.2f} ({sneed_at[0].rpartition('/')[2]})")
        if self.paths:
            self.say("      slowest path to a block:\n" + slow.path(need_at))

        # The control ring, one flip-flop at a time, for each tap of the delay.
        # Rising and falling phases alternate, so the faster one counts.
        aq = walk({(f"{ack[0]}/CLK", RISE): clk[EARLY][(f"{ack[0]}/CLK", RISE)]}, EARLY, cut=go_b)
        r0 = aq.t[(f"{x['r']}/CLK", RISE)]
        taps = [f"{x['tap']}/A{i}" for i in range(4)]
        selects = [(f"{x['tap']}/S{i}", f"{x['tap']}/X") for i in (0, 1)]
        after_w = walk({(f"{x['w']}/CLK", RISE): 0.0}, EARLY, stop=[d0], cut=[(f"{x['wfull']}/{p}", f"{x['wfull']}/X") for p in "AB"])
        gate_a = [(f"{g}/A", RISE) for g in self.gates]

        def lap(i, late):
            """From the join flip-flop to the demux, at delay setting i"""
            ring = walk({(f"{x['r']}/CLK", RISE): 0.0}, late, stop=[(f"{x['join']}/X", e) for e in both],
                        cut=selects + [(p, f"{x['tap']}/X") for p in taps if p != taps[i]])
            rest = walk({(f"{x['w']}/CLK", RISE): 0.0}, late, stop=[d0], cut=[(f"{x['wfull']}/{p}", f"{x['wfull']}/X") for p in "AB"])
            return ring.t[(f"{x['w']}/CLK", RISE)] + rest.t[d0]

        for i in range(4):
            ring = walk({(f"{x['r']}/CLK", RISE): r0}, EARLY, stop=[(f"{x['join']}/X", e) for e in both],
                        cut=selects + [(p, f"{x['tap']}/X") for p in taps if p != taps[i]])
            pulse = min(ring.t[n] for n in gate_a)
            period = ring.t[(f"{x['w']}/CLK", RISE)] + after_w.t[d0]
            first_period = period if i == 0 else first_period
            goal = STEP_GOAL[i]
            good = period > need * goal and period > dneed * goal and pulse > wneed * goal
            self.ok &= good
            self.say(f"  dly={i}   period {period:6.2f} ns ({1000 / period:3.0f} MHz)  period/needed: step {period / need:4.2f}  "
                     f"block select {period / dneed:4.2f}  write {pulse / wneed:4.2f}   {'ok' if good else 'TOO SHORT'}")

        # Hold. Within a block both sides start at its root, else at the demux.
        worst = {}
        for b in blocks:
            start = {n: t for n, t in local[EARLY][b].items() if n not in ack_q}
            if not start:
                continue
            fast = walk(start, EARLY)
            for (pin, e), t in fast.t.items():
                i, _, p = pin.rpartition("/")
                if p not in self.data.get(i, ()) or i in control:
                    continue
                c = (f"{i}/{self.ck[i]}", RISE)
                h = self.limit(i, "hold_rising", p, e, RISE, self.ck[i])
                if d.kind[i] == RAM and c in clk[LATE]:
                    kind, early, late = "hold-m", t_root[EARLY][b] + t, clk[LATE][c] + h
                    if c in local[LATE][b]:
                        early, late = t, local[LATE][b][c] + h
                elif c in local[LATE][b]:
                    kind, early, late = "hold", t, local[LATE][b][c] + h
                elif c in clk[LATE]:
                    kind, early, late = "hold-x", t_root[EARLY][b] + t, clk[LATE][c] + h
                else:
                    continue
                slack = early - late - (self.margin - 1) * abs(late)
                if kind not in worst or slack < worst[kind][0]:
                    worst[kind] = (slack, early, late, (pin, e), fast)
        for kind, text in (("hold", "inside a block"), ("hold-x", "between blocks"), ("hold-m", "at the SRAM")):
            if kind not in worst:
                continue
            _, early, late, n, fast = worst[kind]
            self.after(kind, early, late, f"{text}: {n[0]}")
            if self.paths:
                self.say(fast.path(n))

        # Register file latches: closed before the next step changes anything
        wq = {(f"{x['w']}/Q", e): 0.0 for e in both}
        shut = walk(wq, LATE, stop=[(f"{x['dfull']}/A", e) for e in both])
        close = max(shut.t[(f"{i}/GATE", FALL)] + max(self.limit(i, "hold_falling", "D", e, FALL, "GATE") for e in both)
                    for i in self.latch)
        reopen = walk(wq, EARLY, stop=[(f"{x['wfull']}/B", e) for e in both]).t[d0]
        fast = walk({n: t for n, t in clk[EARLY].items() if n not in ack_q}, EARLY)
        self.after("latch", reopen + min(fast.t[n] for n in enable | lat_d), close, "write pulse over, against new data")

        # Join: every other block looks busy before block 0 says it is done
        # The end of a grant does not make the timer look busy, see "let go"
        busy = walk(dem[LATE], LATE, stop=[(f"{root[b]}/X", e) for b in blocks for e in both],
                    cut=[(f"{i}/A_N", f"{i}/Y") for i in d.kind if i.endswith("u_ctrl.u_tim_ok.u_orn")])
        late, pin = max((busy.t[(f"{x['join']}/{p}", FALL)], p) for p in "BCD" if (f"{x['join']}/{p}", FALL) in busy.t)
        self.after("join", aq.t[(f"{x['join']}/A", RISE)], late, f"block 0 done, against the others busy: input {pin}")

        # Pulse widths at the registers: the pulse ends when its flip-flop has toggled
        def width(src, ff, gate, regs_at):
            """Worst of (width - limit) for a pulse that starts at src (rising)"""
            up = walk({(src, RISE): 0.0}, LATE)
            on = walk({(src, RISE): 0.0}, EARLY).t[(f"{ff}/CLK", RISE)]
            q = walk({(f"{ff}/CLK", RISE): on}, EARLY, stop=[(f"{gate}/A", e) for e in both])
            out = []
            for i, p in regs_at(up):
                if (f"{i}/{p}", FALL) in q.t:
                    out.append((q.t[(f"{i}/{p}", FALL)] - up.t[(f"{i}/{p}", RISE)], self.limit(i, "min_pulse_width", p, RISE), i))
            return min(out, key=lambda o: o[0] - o[1] * self.margin)

        def ff_pins(w):
            return [tuple(n[0].rsplit("/", 1)) for n in w.t if n[0].endswith(("/CLK", "/A_CLK")) and n[1] == RISE]

        res = [width(f"{go[b]}/X", ack[b], go[b], ff_pins) + (f"block {b}",) for b in blocks]
        res.append(width(f"{x['dfull']}/X", x["d"], x["dfull"], ff_pins) + ("demux",))
        res.append(width(f"{x['wfull']}/X", x["w"], x["wfull"], lambda w: [(i, "GATE") for i in self.latch]) + ("register file",))
        w, lim, i, name = min(res, key=lambda o: o[0] - o[1] * self.margin)
        self.after("pulse", w, lim, f"narrowest, {name}: {i}")
        if any(".u_spi_root." in i for i in d.kind):
            self.spi(walk, clocks, width, ff_pins, clk, dem, slow, lap, first_period)
        if any("u_timer." in i for i in d.kind):
            # The longest step that does not wait for memory
            end = {n: clk[LATE][n] for n in ack_q}
            asks = (f"{self.inst('u_ctrl.u_tim_req.u_ff')}/CLK", RISE)
            step = walk(end | {asks: dem[LATE][asks]}, LATE, cut=go_b).t[(f"{x['r']}/CLK", RISE)] + lap(3, LATE)
            self.timer(width, ff_pins, clk, {k: {asks: dem[k][asks]} for k in both}, lap, first_period, step)
        return self.ok

    def source(self, pin):
        """The flip-flop behind a pin, through buffers and inverters"""
        while not pin.endswith("/Q"):
            before = {a[0] for e in (RISE, FALL) for a, _ in self.d.rev[(pin, e)]}
            if len(before) != 1:
                raise SystemExit(f"{pin}: expected one source, found {before}")
            pin = before.pop()
        return pin[:-2]

    def spi(self, walk, clocks, width, ff_pins, clk, dem, slow, lap, period):
        """The pausible clock of the SPI interface. Time 0 is a tick, at its root."""
        d, both = self.d, (RISE, FALL)
        cell = {k: self.inst(v) for k, v in dict(
            root="u_spi_root.u_root", tick="u_tick.u_and", ready="u_ready.u_empty", early="u_early.u_empty",
            sent="u_sent.u_full", back="u_back.u_full", pend="u_pend.u_full", busy="u_busy.u_dly",
            join="u_ctrl.u_mem_empty.u_full", req="u_ctrl.u_mem_req.u_ff", r="u_ctrl.u_r.u_ff").items()}
        tick = (f"{cell['root']}/X", RISE)
        ck = {k: clocks(walk({tick: 0.0}, k)) for k in both}
        ffs = {pin[:-4] for pin, _ in ck[LATE]}  # no SRAM here
        sck, quiet = self.source(f"{cell['sent']}/A"), self.source(f"{cell['sent']}/B")
        busy, done = self.source(f"{cell['busy']}/A"), self.source(f"{cell['join']}/B")
        assert {sck, quiet, busy, done} <= ffs
        driver = {n: f"{i}/{p}" for i, (c, pins) in d.inst.items() for p, n in pins.items() if p in d.lib.cells[c]["out"]}
        sck_pin = driver["uio_out[3]"]
        outputs = {driver[f"uio_out[{i}]"] for i in (0, 1, 2, 4, 5, 6, 7)} | {driver[f"uio_oe[{i}]"] for i in (1, 2, 4, 5)}

        # An edge starts the next tick when it reaches the end of the delay line
        line_only = [(f"{cell[c]}/B", f"{cell[c]}/Y") for c in ("ready", "early")] + [(f"{cell['tick']}/{p}", f"{cell['tick']}/X") for p in "BC"]

        def to_tick(start, cut=line_only):
            return walk(start, EARLY, stop=[tick], cut=cut).t[tick]

        def one(ff, k):
            return {(f"{ff}/CLK", RISE): ck[k][(f"{ff}/CLK", RISE)]}

        slow_s, fast_s = walk(ck[LATE], LATE), walk(ck[EARLY], EARLY)
        out = {k: [walk(one(sck, k), k).t[(sck_pin, e)] for e in both] for k in both}
        t_quiet = to_tick(one(quiet, EARLY))
        t_sck = min(out[EARLY]) + PIN + to_tick({("uio_in[3]/PORT", e): 0.0 for e in both})
        tmin = min(t_quiet, t_sck)
        self.say(f"  SPI: a tick takes {t_quiet:.2f} ns, SCK at most {500 / t_sck:.0f} MHz (half a period {t_sck:.2f} ns; more pin delay adds to it)")

        def setup(w, ff_clk):
            return max((w.t[(f"{pin[:-4]}/D", e)] + self.limit(pin[:-4], "setup_rising", "D", e, RISE, "CLK") - t, f"{pin[:-4]}/D")
                       for (pin, _), t in ff_clk.items() for e in both if (f"{pin[:-4]}/D", e) in w.t)

        def hold(w, ff_clk, shift=0.0):
            """(new data, needed until, pin) with the least margin"""
            return min(((w.t[(f"{pin[:-4]}/D", e)] + shift, t + self.limit(pin[:-4], "hold_rising", "D", e, RISE, "CLK"), f"{pin[:-4]}/D")
                        for (pin, _), t in ff_clk.items() for e in both if (f"{pin[:-4]}/D", e) in w.t),
                       key=lambda h: h[0] - h[1] - (self.margin - 1) * abs(h[1]))

        need, at = setup(slow_s, ck[EARLY])
        self.after("tick", tmin, need, f"against the slowest path: {at}")
        early, late, at = hold(fast_s, ck[LATE])
        self.after("hold", early, late, at)
        w, lim, i = min((width(tick[0], f, cell["back"], ff_pins) for f in (sck, quiet, busy)), key=lambda o: o[0] - o[1] * self.margin)
        self.after("pulse", w, lim, f"narrowest: {i}")

        # Reset ends everywhere before the first tick
        first = to_tick({("rst_n/PORT", RISE): 0.0})
        up = walk({("rst_n/PORT", RISE): 0.0}, LATE)
        need, at = max((up.t[(f"{i}/RESET_B", RISE)] + self.limit(i, "recovery_rising", "RESET_B", RISE, RISE, "CLK"), i) for i in ffs)
        self.after("reset", first, need, f"first tick, against the end of reset at {at}")

        # CPU to SPI: the address was launched one step before the request
        req = {(f"{cell['req']}/CLK", RISE): dem[EARLY][(f"{cell['req']}/CLK", RISE)]}
        asked = to_tick(req, cut=[(f"{cell['tick']}/{p}", f"{cell['tick']}/X") for p in "AB"])
        need, at = setup(slow, ck[EARLY])
        self.after("ask", period + asked, need, f"request, against the address: {at}", STEP_GOAL[0])
        # SPI to CPU: done has to travel through the matched delay, the data does not
        need, at = setup(slow_s, clk[EARLY])
        joined = {k: walk(one(done, k), k).t[(f"{cell['r']}/CLK", RISE)] for k in both}
        for i in (0, 1):
            self.after("answer", joined[EARLY] + lap(i, EARLY), need, f"dly={i}, done against the data: {at}", STEP_GOAL[i])
        # The word stays until the CPU has it: four ticks, of which one is an SCK edge
        copied = {n: joined[LATE] + lap(3, LATE) + t for n, t in clk[LATE].items()}
        early, late, at = hold(fast_s, copied, tmin + 2 * t_quiet + t_sck)
        self.after("copy", early, late, f"next word shifts in, against the CPU at dly=3: {at}")

        # The memories. Data is sampled two ticks after SCK fell.
        data = walk({(f"uio_in[{i}]/PORT", e): 0.0 for i in (1, 2, 4, 5) for e in both}, LATE)
        need, at = setup(data, ck[EARLY])
        self.after("read", 2 * t_sck, max(out[LATE]) + PIN + MEM_VALID + need, f"sampled, against the memory's data: {at}")
        self.after("send", tmin + out[EARLY][RISE], max(slow_s.t[(p, e)] for p in outputs for e in both if (p, e) in slow_s.t) + MEM_SETUP,
                   "SCK rises, against data and selects")
        self.after("keep", tmin + min(fast_s.t[(p, e)] for p in outputs for e in both if (p, e) in fast_s.t), out[LATE][RISE] + MEM_HOLD,
                   "data and selects change, against SCK rising")
        self.after("close", 3 * t_quiet, MEM_DESELECT, "flash deselected")
        self.after("set-up", 5 * t_quiet, RAM_DESELECT, "RAM deselected between two set-up commands")
        self.after("rate", 2 * t_sck, MEM_PERIOD, "SCK period, against the fastest the RAM takes", 1.0)

    def timer(self, width, ff_pins, clk, asks, lap, period, step):
        """The CPU asks for the count when the demux fires, copies it when the
        demux fires next, and lets go one step later. Time 0 is a tick that the
        mutex has let through, at the first flip-flop of the count."""
        d, both = self.d, (RISE, FALL)
        cell = {k: self.inst(v) for k, v in dict(
            tick="u_timer.u_tick.u_full", cpu="u_timer.u_mutex.u_nand1", count="u_timer.u_mutex.u_nand2",
            go="u_timer.u_mutex.u_nor2", ok="u_ctrl.u_tim_ok.u_orn", r="u_ctrl.u_r.u_ff").items()}
        first = self.source(f"{cell['tick']}/B")
        go = (f"{first}/CLK", RISE)
        # Along the counter, every flip-flop is the clock of the next
        stop = self.regs - {(f"{i}/CLK", RISE) for i in self.ff if re.search(r"u_timer\.g_div\[", i)}
        # The loop in the mutex is cut on the side that waits: in `tick` the CPU
        # waits for a tick, in `free` a tick waits for the CPU
        tick = {k: Walk(d, {go: 0.0}, k, stop, [(f"{cell['count']}/B", f"{cell['count']}/Y")]) for k in both}
        free = {k: Walk(d, asks[k], k, self.regs, [(f"{cell['cpu']}/B", f"{cell['cpu']}/Y")]).t[go] for k in both}
        copies = [((f"{pin[:-4]}/D", e), pin[:-4], (pin, c)) for pin, c in clk[LATE] for e in both
                  if ".u_ctrl." not in pin and (f"{pin[:-4]}/D", e) in tick[LATE].t]

        need, at = max((tick[LATE].t[n] + self.limit(i, "setup_rising", "D", n[1], RISE, "CLK") - clk[EARLY][c], n) for n, i, c in copies)
        told = tick[EARLY].t[(f"{cell['r']}/CLK", RISE)]
        for i in (0, 1):
            self.after("count", told + lap(i, EARLY), need, f"dly={i}, CPU may read after a tick, against the count settling: {at[0]}", STEP_GOAL[i])
        if self.paths:
            self.say(tick[LATE].path(at))
        early, late, at = min(((period + free[EARLY] + tick[EARLY].t[n], clk[LATE][c] + self.limit(i, "hold_rising", "D", n[1], RISE, "CLK"), n[0])
                               for n, i, c in copies), key=lambda h: h[0] - h[1] * self.margin)
        self.after("still", early, late, f"next tick let through, against the CPU copying the count: {at}")
        w, lim, i = width(f"{cell['go']}/Y", first, cell["tick"], ff_pins)
        self.after("pulse", w, lim, f"a tick, at the count: {i}")
        # The join must see the request go first, or the timer looks busy for a moment
        ends = {k: Walk(d, asks[k], k, self.regs, [(f"{cell[c]}/B", f"{cell[c]}/Y") for c in ("cpu", "count")]) for k in both}
        self.after("let go", ends[EARLY].t[(f"{cell['ok']}/A_N", FALL)], ends[LATE].t[(f"{cell['ok']}/B", FALL)], "grant ends, against the request, at the join")
        # A tick can come just after the CPU has asked, and then waits two steps.
        # It is done when the mutex has seen it go and the clock of the count is low.
        done = 2 * step + free[LATE] + tick[LATE].t[(f"{first}/CLK", FALL)]
        self.after("late", 8 * CLK_PERIOD, done, "next tick, against one that waits for the CPU at dly=3")
        self.say(f"  timer: clk up to {8000 / (self.margin * done):.0f} MHz")


# ------------------------------------------------------------- SDF
def sdf_arcs(text):
    """Yield (match, instance, from pin, to pin) of every IOPATH"""
    inst = ""
    for m in re.finditer(r"\(INSTANCE\s*([^)\s]*)\s*\)|\(IOPATH\s+(\([^)]*\)|\S+)\s+(\S+)\s+((?:\([^)]*\)\s*)+)\)", text):
        if m[1] is not None:
            inst = clean(m[1])
        else:
            yield m, inst, m[2].strip("()").split()[-1], m[3]


def gate_delays(d, i, a, b):
    """[rise (min, max), fall (min, max)] of one gate input to its output"""
    out = []
    for oe in (RISE, FALL):
        v = [d.delay(n, how, late) for n, how in d.rev.get((f"{i}/{b}", oe), ()) if n[0] == f"{i}/{a}" for late in (0, 1)]
        out.append((min(v), max(v)) if v else None)
    return out


def compare(d, text):
    ratio, zero = [], 0
    for m, i, a, b in sdf_arcs(text):
        if a == "RESET_B" or i not in d.kind:
            continue
        v = [float(x) for x in re.findall(r":([\d.]+)\)", m[4])]
        mine = [x[1] for x in gate_delays(d, i, a, b) if x]
        if not v or not mine:
            continue
        if max(v) == 0:
            zero += 1
        elif max(v) > 0.03:
            ratio.append(max(mine) / max(v))
    ratio.sort()
    n = len(ratio)
    return (f"  against OpenSTA, {n} gate delays: median {ratio[n // 2]:.3f}, 1 % {ratio[n // 100]:.3f}, "
            f"99 % {ratio[-n // 100]:.3f}, extremes {ratio[0]:.2f}-{ratio[-1]:.2f}; OpenSTA has zero for {zero} more")


def fill(d, text):
    out, pos = [], 0
    for m, i, a, b in sdf_arcs(text):
        if a == "RESET_B" or i not in d.kind or re.search(r"[1-9]", m[4]):
            continue
        v = gate_delays(d, i, a, b)
        if all(v):
            out += [text[pos:m.start(4)], " ".join(f"({lo:.3f}:{(lo + hi) / 2:.3f}:{hi:.3f})" for lo, hi in v)]
            pos = m.end(4)
    return "".join(out) + text[pos:]


def corner(job):
    name, lib, more, final, args = job
    inst = read_netlist(next(final.glob("nl/*.nl.v")))
    d = Design(inst, read_spef(next(final.glob("spef/nom*/*.spef"))), Library(lib, {c for c, _ in inst.values()}, more))
    c = Checker(d, args.margin, args.paths)
    ok = c.run()
    lines = [f"\n{name}"] + c.lines
    if args.compare or args.sdf:
        text = next(final.glob(f"sdf/{name}/*.sdf")).read_text()
        if args.compare:
            lines.append(compare(d, text))
        if args.sdf:
            out = args.sdf / "sdf" / name
            out.mkdir(parents=True, exist_ok=True)
            (out / "filled.sdf").write_text(fill(d, text))
    return ok, "\n".join(lines)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("final", type=Path)
    p.add_argument("lib", type=Path)
    p.add_argument("--ram", type=Path, help="folder with the .lib files of the SRAM macro")
    p.add_argument("--margin", type=float, default=1.20)
    p.add_argument("--paths", action="store_true")
    p.add_argument("--compare", action="store_true")
    p.add_argument("--sdf", type=Path)
    args = p.parse_args()
    jobs = []
    for f in sorted(args.final.glob("sdf/*/*.sdf")):
        name = f.parent.name
        libs = list(args.lib.glob(f"*_{name.split('_', 1)[1]}.lib"))
        if len(libs) != 1:
            raise SystemExit(f"{name}: expected one library file, found {libs}")
        # IHP characterised the SRAM at -55 instead of -40 degrees
        corner_ram = name.split("_", 1)[1].replace("m40C", "m55C")
        more = list(args.ram.glob(f"{RAM}_{corner_ram}.lib")) if args.ram else []
        jobs.append((name, libs[0], more, args.final, args))
    if not jobs:
        raise SystemExit(f"no corners under {args.final}/sdf")
    with ProcessPoolExecutor() as pool:
        results = list(pool.map(corner, jobs))
    for _, text in results:
        print(text)
    sys.exit(not all(ok for ok, _ in results))


if __name__ == "__main__":
    main()
