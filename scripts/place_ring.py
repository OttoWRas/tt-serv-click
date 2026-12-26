#!/usr/bin/env python3
"""Writes src/ring.cfg: fixed places for the SRAM and the cells of the control ring.

usage: place_ring.py [FIRST_ROW FIRST_SITE] > src/ring.cfg

Left alone, the placer pulls the ring apart, as it does not know that the ring
is a loop whose wires set the speed of the CPU. The layout flow puts these cells
in place first, and arranges everything else around them (MACRO_PLACEMENT_CFG in
src/config.json). They lie in the order in which the token passes them.

The flow reads the place of the SRAM from the same file, not from MACROS in
src/config.json. After placing all of these it cuts the rows of cells round the
SRAM, but leaves a row whole if it holds a cell already. So the ring must stay in
the rows above the SRAM, which need no cut.
"""
import sys

ROW, SITE, LEFT = 3.78, 0.48, 2.88     # um; the first row and site are at 3.78, 2.88
SRAM = "u_cpu.u_ram.u_ram.u_macro 2.88 3.78 N"
ABOVE = 64                             # the first row above the SRAM, of 81 in a 1x2 tile
MIDDLE = 150                           # about the middle of the 409 sites in a row
WIDTH = dict(dly=9, full=8, empty=8, and3=7, and4=8, orn=5, ff=27, mux=21, root=8)
WIDEST = 103

dly = lambda *n: [("dly", f"u_delay.g_dly[{i}].u.u_dly") for i in n]


def channel(i):
    p = f"g_ch[{i}]."
    empty = [("empty", p + "g_join.u_empty.u_empty")] if i else []
    return [("ff", p + "u_req.u_ff"), ("full", p + "u_go.u_full"), ("root", p + "u_blk_root.u_root"),
            *empty, ("ff", p + "u_ack.u_ff")]


# From the bottom up, each row from the left
PLAN = [
    channel(5),
    channel(4),
    dly(20, 21, 22, 23, 24, 25, 26, 27),
    dly(19, 18, 17, 16, 15, 14),
    dly(8, 9, 10, 11, 12, 13) + [("root", "u_w_root.u_root"), ("ff", "u_w.u_ff")],
    dly(7, 6, 5, 4) + [("mux", "u_delay.u_tap.u_mux"), ("full", "u_w_full.u_full"), ("dly", "u_w_dly.u_dly"),
                       ("full", "u_d_full.u_full")],
    dly(0, 1, 2, 3) + [("root", "u_d_root.u_root"), ("ff", "u_d.u_ff")],
    [("ff", "u_r.u_ff"), ("and3", "u_join.u_and"), ("empty", "u_taken.u_empty"), ("dly", "u_ack0_dly.u_dly"),
     ("and4", "u_j0.u_and"), ("and3", "u_j1.u_and")],
    channel(0),
    [("ff", "u_mem_req.u_ff"), ("full", "u_mem_empty.u_full"), ("orn", "u_tim_ok.u_orn"),
     ("ff", "u_tim_req.u_ff")],
    channel(1),
    channel(2),
    channel(3),
]


def main():
    row0 = int(sys.argv[1]) if len(sys.argv) > 1 else ABOVE
    site0 = int(sys.argv[2]) if len(sys.argv) > 2 else MIDDLE
    print("# Written by scripts/place_ring.py: instance, x, y, orientation")
    print(SRAM)
    for r, cells in enumerate(PLAN, row0):
        x = site0
        for kind, name in cells:
            # Every other row is upside down
            print(f"u_cpu.u_ctrl.{name} {LEFT + x * SITE:.2f} {ROW * (r + 1):.2f} {'FS' if r % 2 else 'N'}")
            x += WIDTH[kind] + 2       # room for the wires, and for a stronger flip-flop
        assert x - 2 - site0 <= WIDEST, (r - row0, x - 2 - site0)


main()
