#!/usr/bin/env python3
"""Check the matched delay after layout, using the SDF files from LibreLane.

usage: ring_timing.py runs/wokwi/final [margin]

The normal timing report treats the ring as an ordinary clock and cannot tell
how long its period is. For every corner and delay setting this script compares

  ring    FASTEST trip round the ring             (one clk_o period)
  core    SLOWEST register-to-register path + setup allowance
  token   FASTEST time from clk_o to the delayed request reaching stage B
  pause   SLOWEST time from clk_o to pause reaching stage B
  write   SLOWEST time from clk_o to a register file latch or its enable,
          against the FASTEST time from clk_o to the write pulse

ring > core, token > pause and the write check must hold, with a margin for
on-chip variation (default 1.15). Two hold checks do not depend on the delay
setting: the latches must have closed before the next step changes their data,
on the ring and on the external clock. Both sides of a comparison come from the
same corner.
"""
import heapq
import re
import sys
from collections import defaultdict
from pathlib import Path

SETUP = 0.25  # ns, setup allowance for dfrbpq (0.22 in the slow corner)
TAPS = [2, 4, 6, 8, 12, 16, 24, 32]
MUX_IN = [("u_m0", "A0"), ("u_m0", "A1"), ("u_m1", "A0"), ("u_m1", "A1"),
          ("u_m2", "A0"), ("u_m2", "A1"), ("u_m3", "A0"), ("u_m3", "A1")]


def load(path):
    """Return fwd[pin] = [(pin, min, max)] and the set of flip-flops."""
    text = path.read_text().replace("\\", "")
    fwd, ffs, latches = defaultdict(list), set(), set()
    div = re.search(r"\(DIVIDER\s+(\S)\)", text)[1]
    num = r"\(([-\d.]*):[-\d.]*:([-\d.]*)\)"

    def add(a, b, rest):
        vals = [(float(x), float(y)) for x, y in re.findall(num, rest) if x and y]
        if vals:
            fwd[a].append((b, min(v[0] for v in vals), max(v[1] for v in vals)))

    for block in re.split(r"\(CELL\b", text)[1:]:
        ctype = re.search(r'\(CELLTYPE\s+"([^"]*)"', block)[1]
        m = re.search(r"\(INSTANCE\s*([^)\s]*)\s*\)", block)
        inst = m[1] if m else ""
        if "_dfrb" in ctype:
            ffs.add(inst)
        if "_dlh" in ctype:
            latches.add(inst)
        for a, b, rest in re.findall(r"\(INTERCONNECT\s+(\S+)\s+(\S+)\s+(.*)\)", block):
            add(a, b, rest)
        for a, b, rest in re.findall(
                r"\(IOPATH\s+(\([^)]*\)|\S+)\s+(\S+)\s+(.*)\)", block):
            a = a.strip("()").split()[-1]
            if a != "RESET_B":
                add(f"{inst}{div}{a}", f"{inst}{div}{b}", rest)
    return fwd, ffs, latches, div


def fastest(fwd, src, dst):
    seen, heap = {}, [(0.0, src)]
    while heap:
        d, n = heapq.heappop(heap)
        if n in seen:
            continue
        seen[n] = d
        if n == dst:
            return d
        for m, lo, _ in fwd[n]:
            heapq.heappush(heap, (d + max(lo, 0), m))
    raise SystemExit(f"no path {src} -> {dst}")


def fastest_all(fwd, src, stop):
    seen, heap = {}, [(0.0, src)]
    while heap:
        d, n = heapq.heappop(heap)
        if n in seen:
            continue
        seen[n] = d
        if n in stop:
            continue
        for m, lo, _ in fwd[n]:
            heapq.heappush(heap, (d + max(lo, 0), m))
    return seen


def slowest(fwd, src, stop):
    """Longest path from src to every pin; does not continue through `stop`."""
    def topo():
        order, state, stack = [], {}, [(src, iter(fwd[src]))]
        state[src] = 1
        while stack:
            n, it = stack[-1]
            for m, _, _ in it:
                if m in stop:
                    state[m] = 2
                    if m not in order:
                        order.append(m)
                elif m not in state:
                    state[m] = 1
                    stack.append((m, iter(fwd[m])))
                    break
                elif state[m] == 1:
                    raise SystemExit(f"loop through {m}")
            else:
                state[n] = 2
                order.append(n)
                stack.pop()
        return order[::-1]

    order = topo()
    dist = defaultdict(lambda: float("-inf"))
    dist[src] = 0.0
    for n in order:
        if n in stop:
            continue
        for m, _, hi in fwd[n]:
            dist[m] = max(dist[m], dist[n] + hi)
    return dist


def main():
    final = Path(sys.argv[1])
    margin = float(sys.argv[2]) if len(sys.argv) > 2 else 1.15
    files = sorted(final.glob("sdf/*/*.sdf"))
    if not files:
        raise SystemExit(f"no SDF files under {final}/sdf")
    for path in files:
        fwd, ffs, latches, div = load(path)
        pins = set(fwd) | {m for v in fwd.values() for m, _, _ in v}
        seps = "./"

        def pin(tail):
            hits = [p for p in pins if re.sub(f"[{seps}]", "/", p).endswith("/" + tail)]
            if len(hits) != 1:
                raise SystemExit(f"{tail}: expected one pin, found {hits}")
            return hits[0]

        root = pin("u_clkroot/X")
        root_in = pin("u_clkroot/A0")
        click_b = pin("u_ctl_b/u_click/X")
        tok_b, gate_b = pin("u_ctl_b/u_click/A"), pin("u_ctl_b/u_click/C")
        b_req = pin("u_b_out/u_ff/Q")
        full_a = pin("u_ctl_a/u_full/X")
        dend = pin("u_delay/u_x/u_mux/X")

        # Register-to-register: launch through the tree, capture at the earliest
        # clock arrival. Skew is counted fully against us.
        d_pins = {f"{f}{div}D" for f in ffs} & pins
        rf = {l for l in latches if "cfg" not in l}
        lat_d = {f"{l}{div}D" for l in rf} & pins
        lat_g = {f"{l}{div}GATE" for l in rf} & pins
        gate_en = {p for p in pins if re.search(r"u_gate\WB$", p)}
        wroot, wroot_in = pin("u_wclkroot/X"), pin("u_wclkroot/A0")
        lat_end = lat_d | gate_en
        ends = d_pins | lat_d | lat_g | gate_en | {tok_b, gate_b, root_in, wroot_in}
        slow = slowest(fwd, root, ends)
        # Registers of the CPU are those whose clock pin the root reaches; the
        # SPI side is on another clock.
        core_d = [p for p in d_pins if f"{p[:-1]}CLK" in slow and p in slow]
        fast_root = fastest_all(fwd, root, ends)
        arrivals = [fast_root[p[:-1] + "CLK"] for p in core_d]
        core = max(slow[p] for p in core_d) + SETUP - min(arrivals)
        pause = slow[gate_b]
        write = max(slow[p] for p in lat_end)

        # Rest of the ring, from the request reaching stage B back to the root
        back = (fastest(fwd, tok_b, click_b) + fastest(fwd, click_b, b_req)
                + fastest(fwd, b_req, full_a) + fastest(fwd, full_a, root))
        fast_w = fastest_all(fwd, wroot, lat_g | d_pins | {wroot_in})
        pulse = fastest(fwd, tok_b, wroot) + min(fast_w[p[:-1] + "A"] for p in gate_en)

        # Hold: last latch closed, against first change of data or enable
        gates = slowest(fwd, wroot, lat_g | d_pins | {wroot_in, full_a})
        to_gate = max(gates[p] for p in lat_g)
        change = min(fast_root[p] for p in lat_end)
        a_ack = pin("u_b_in/u_ff/Q")
        full_b = pin("u_ctl_b/u_full/X")
        s1 = slowest(fwd, wroot, {full_b, wroot_in})[full_b]
        s2 = slowest(fwd, full_b, {wroot_in})[wroot_in]
        mux_w = dict((m, hi) for m, _, hi in fwd[wroot_in])[wroot]
        close_ring = s1 + s2 + mux_w + to_gate
        next_ring = (fastest(fwd, wroot, b_req) + fastest(fwd, b_req, full_a)
                     + fastest(fwd, full_a, root) + change)
        inv_in = pin("u_inv/A")
        close_ext = slowest(fwd, "clk", {wroot, root, inv_in} | d_pins)[inv_in]
        close_ext += slowest(fwd, inv_in, {wroot})[wroot] + to_gate
        next_ext = fastest(fwd, "clk", root) + change
        print(f"\n{path.parent.name}: core {core:.2f} ns, pause {pause:.2f} ns, write {write:.2f} ns, "
              f"clock tree {min(arrivals):.2f}-{max(slow.get(p[:-1] + 'CLK', 0) for p in core_d):.2f} ns")
        for name, close, change_at in (("ring", close_ring, next_ring), ("external clock", close_ext, next_ext)):
            print(f"  latch hold on {name}: closed at {close:.2f}, next change at {change_at:.2f} ns, "
                  f"slack {change_at - close:.2f}  {'ok' if change_at > close * margin else 'TOO SHORT'}")
        for i, (mux, inp) in enumerate(MUX_IN):
            tap = pin(f"u_delay/{mux}/u_mux/{inp}")
            token = fastest(fwd, root, tap) + fastest(fwd, tap, dend) + fastest(fwd, dend, tok_b)
            ring = token + back
            ok = ring > core * margin and token > pause * margin and token + pulse > write * margin
            print(f"  dly={i} ({TAPS[i]:2d} cells)  ring {ring:6.2f} ns ({1000 / ring:4.0f} MHz)"
                  f"  ring/core {ring / core:4.2f}  token/pause {token / pause:4.2f}  write {(token + pulse) / write:4.2f}  "
                  f"{'ok' if ok else 'TOO SHORT'}")


main()
