# One SRAM macro for the registers and an instruction cache

State of 26 December 2026. Prototype on branch `sram-explore`, compared with layout `click14`.
The layout is `ram2`, made with plain `scripts/harden.sh`. `ram1` was the first attempt.
**M** = measured (tool or simulation), **C** = calculated from measurements, **G** = guessed.

## Verdict

**The layout passes every check we have. The open risk is power, which only silicon can settle.** One
256 x 8 macro replaces the register file and holds 128 bytes of code. It fits in the two tiles we have,
turned by 90 degrees.

- **Speed:** 1.64 times today's CPU, averaged over nine small programs (C, model within 2 % of RTL
  simulation). Small loops gain 1.93, larger programs 1.34. With no pin delay beyond the bare pads
  the average is 1.28. Which one applies depends on the delay through Tiny Tapeout's multiplexer. An earlier
  SPICE estimate, with guessed wire lengths, gave 8.5 ns there and back on a typical chip (5.1 to 16.4 ns
  over position and corner), so 1.64 is the more likely one.
- **Area:** standard cells fill 87.8 % of the space the macro leaves (M),
  against 85.8 % today.
- **Biggest risk:** power. The usual way to feed an SRAM on this process only works when the macro is
  not turned. I made an adapter for the turned one. It passes DRC and precheck, but no chip with it,
  or with the usual way, is known to work.
- **Layout:** 0 routing, LVS and antenna errors, precheck 10 of 10, all timing goals met, and the self-test
  passes on the netlist with real delays, 24 of 24 runs. Routing takes 4 minutes.

## Options

Speed is the average over nine programs at delay setting 0, typical corner, 8 ns of pin delay.

| Option | Tiles | Cell area used | Speed | Risk |
|---|---|---|---|---|
| Today, latch registers | 1x2 | 85.8 % (M) | 1.00 | known |
| **Both in one 256 x 8, 128 B of code** | 1x2 | **87.8 %** of what is left (M) | **1.64** (C) | own power adapter |
| Registers only, 64 x 16 or 256 x 8 | 1x2 | about as full as today (G) | 1.00 (C) | the same, for nothing |
| Cache only, 256 x 8, latches stay | does not fit 1x2: at least 118 % (C) | | 1.89 (C) | |
| Both in 512 x 8, 256 B of code | does not fit 1x2: about 112 % (C) | | 1.79 (C) | |
| Both, macro not turned | 2x2 | not tried | 1.62 or more (G) | power as in the official example |

If two tiles turn out not to work, the next size is **2x2, which is four tiles**. There the macro fits
unturned and the published method applies directly. That costs money, so it is your decision.

## 1. Physical

**Which macros fit (M, from the LEF files).** The tile is 202.08 x 313.74 um. Every small one-port
macro is 236.8 um wide, so it only fits turned by 90 degrees. The exception, 1024 x 8, is 336 um high.

| Macro | Size, um | In 1x2 |
|---|---|---|
| 64 x 16 | 236.8 x 64.4 | turned, but too small for both jobs |
| 256 x 8 | 236.8 x 74.1 | turned: used here |
| 512 x 8 | 236.8 x 110.4 | turned, but leaves too little room |
| 1024 x 8 | 146.9 x 336.5 | no |

Nothing can be routed over the macro: its LEF blocks Metal1 and Metal3 fully and Metal4 almost fully.
Its signal pins are on one long edge, which ends up on the right, facing the logic.

**Is SRAM allowed?** Yes. The shuttle is TTIHP27a (`pdk: ihp-sg13cmos5l`, closes 8 March 2027), and
its precheck accepts the two extra layers of the macros. Tiny Tapeout has an
[SRAM example](https://github.com/TinyTapeout/ttihp-cmos5l-sram-example) for this process, whose README
says: "this design has not been proven in silicon yet. Until it has, treat the SRAM power scheme as
experimental."

### Power

Starting point: [Ken Pettit's walkthrough](https://kdp1965.github.io/ihp-um-janestreet-prism/ihp_sram_macro.html)
and its [repository](https://github.com/kdp1965/ihp-um-janestreet-prism) (Apache-2.0, read at `bbbb169`).
Tiny Tapeout's example is adapted from it. I copied no files. My `pdn_cfg.tcl` is derived from the one in
LibreLane, also Apache-2.0.

The chip's own power grid is on TopMetal1, which projects may not use. Inside the tile, power comes
down vertical Metal4 stripes. The macro's supply pins are Metal4 columns as well, so the walkthrough
lays the stripes exactly on the columns.

| | Walkthrough | Here |
|---|---|---|
| Macro | two 512 x 32 | one 256 x 8 |
| Tile | 8x4 | 1x2 |
| Orientation | upright or mirrored (N, FS) | turned (R90) |
| Supply columns | vertical, like the stripes | **horizontal** |

So its central idea does not carry over. A vertical stripe over horizontal columns would short VDD to
VSS. Its other parts do: a grid of Metal4 stripes only, its `MACROS` and `PDN_MACRO_CONNECTIONS`
settings, and joining the VDD! and VDDARRAY! columns across the gap between them. I checked in the GDS
that this gap has no Metal4 of another net in our macro.

What I added is a wrapper cell, made by `scripts/wrap_ram.py`. Each supply column continues on Metal3
for 7 um beside the macro, where two ordinary Metal4 stripes cross it. The normal power grid generator
then connects them.

The wrapper also joins the 38 signal pins that never change: 29 self-test inputs that are always 0, and the
write mask and `A_DLY`, which are always 1. Two Metal1 lines beside the macro connect them, each driven by one
tie cell. That leaves 28 signals and these two to route instead of 66.

| Check | Result |
|---|---|
| Foundry DRC deck on the wrapper | 0 violations (M) |
| Metal connectivity of the wrapper | one VDD, one VSS, all 66 pins of the macro on the right one of 30 nets, no short (M) |
| OpenROAD's connection check of the tile | all shapes on both supplies connected (M) |
| Stripes to the far end of the SRAM's columns, traced in the tile's GDS | right nets (M) |
| Precheck on the finished layout, including DRC | 10 of 10 pass (M) |
| LVS of the tile, with the wrapper as a closed box | 0 errors (M). It does not look at the joined pins; the line above does |
| Transistor-level LVS | no result: IHP's own macro fails the PDK's deck too |
| Current | about 2 mW, 1.7 mA (C). One stripe is rated 4.2 mA |

**Can the chip's grid short to the macro?** No. In `tt-multiplexer` (branch `dev-ihp-sg13cmos5l`,
`ol2/tt_top/pdn.tcl` and `odb_route.py`) vias are placed only on a project's labelled power pins. Every
such pin must reach within 10 um of the top and bottom edge, which ours do.

**Custom GDS template:** not needed, because the normal digital flow works. It would not help either: its
stripes must be vertical too.

**Others.** From a survey that was stopped early, so incomplete and from their config files only:
the same macro, turned, in a 1x2 tile exists on the older SG13G2 process
(`Angel-carmona123/ttihp-neuroestimulador`). It uses TopMetal1, which is not allowed here. On our process
`Asiiijl/r6` has two turned macros in an 8x4 tile. I have not looked at how it feeds them.

## 2. Area

| um2 | Today | With SRAM |
|---|---|---|
| Register file (latches and read muxes) | 18,673 | 0 |
| Rest of the CPU | 23,553 | 23,553 |
| New logic: cache control, tag compare, addresses, rs2 latches | 0 | 3,265 |
| **Cells after synthesis** (M) | **42,226** | **26,818** |
| Added by the layout: clock trees, timing repair | 9,370 | 8,997 |
| **Cells after layout** (M) | **51,596** | **35,814** |
| Wrapper with the SRAM | | 19,318 |
| Space for cells | 60,109 | 40,791 |
| Fullness of that space | 85.8 % | 87.8 % |

In a dozen trials with other ring positions and densities it stayed between 87.1 and 88.6 %. The layout needs
266 hold buffers (186 today).

## 3. Schedule

The macro does one 8-bit access per step; the CPU works on four bits per step.

- **One source register** (immediates, loads, jumps): two steps per byte, one to read and one to write
  back. No extra steps.
- **Two source registers** (register arithmetic, stores, branches): one extra step per byte, so four per
  instruction. rs2 waits in eight latches, rs1 is used directly from the macro.
- **Shifts by a register:** one extra step.
- **Fetch:** 8 steps on a hit. A miss costs 3 steps before the flash access and 6 after it.

Code that never hits runs at the same speed as today at setting 0 with 8 ns pins, at 0.95 with bare pads,
and at 0.88 at setting 3.

## 4. Timing

The macro is clocked by block SEQ, like its registers. The control ring is unchanged, except that one
write pulse replaces four.

| From IHP's Liberty files, ns (M) | Fast | Typical | Slow |
|---|---|---|---|
| Clock to output | 1.8-1.9 | 3.0-3.2 | 5.0-5.3 |
| Shortest clock pulse | 0.12 | 0.21 | 0.40 |
| Address hold, worst slope | 0.64 | 0.93 | 1.38 |

I extended `scripts/click_timing.py` with the macro: its setup, hold and pulse width, and a new
line `hold-m`. On `click14` the new script prints exactly what the old one does.

| Step period / needed time, slow corner (M) | Setting 0 | 1 | 2 | 3 |
|---|---|---|---|---|
| Goal | 1.10 | 1.50 | 1.50 | 1.50 |
| `click14` | 1.37 | 1.84 | 2.32 | 2.95 |
| `ram1` | 1.21 | 1.66 | 2.12 | 2.71 |
| **`ram2`** | **1.27** | **1.73** | **2.19** | **2.80** |

- All checks pass, in all three corners (`click_timing.py` exits with 0).
- **The write pulse at the rs2 latches** missed its goal in `ram1`: 1.19 times the limit, where 1.20 is needed.
  The gate behind it was too weak for eight latches, and slow edges raise the limit. With `and2_2` the
  ratio is 2.2 in every corner, for 2 um2.
- The step is a little faster than today: 6.07 ns against 6.26 ns (typical, setting 0).
- Hold at the SRAM passes in all corners.

**The old output.** IHP does not say how long it stays valid after a clock edge, and registers take it at that
same edge. The layout does not depend on it: with noise on the output right from the edge, each of the 62
register inputs behind it still meets hold, with 0.2 ns to spare in the fast corner (C, `build/sram/hold_out.py`).
Simulation agrees (`+ramhold=0`).

**Still not in IHP's files:** the shortest cycle and the shortest low time of the clock.

## 5. Cache organisation

| SRAM bytes | Use |
|---|---|
| 0-63 | 16 registers |
| 64-95 | 32 tags of 8 bits |
| 128-255 | 32 instructions, direct mapped, one word per line |

- **Instructions only.** Caching data reads too gives 1.66 instead of 1.62 (C) and needs more control.
- **Tags in the SRAM.** In latches they would cost about 3,700 um2 (C).
- **Valid bits:** none. Tags are stored inverted and 0 means empty. After reset, 128 steps (about 1 us)
  write zeros to all tags and registers, as the SRAM starts with random contents.
- **Only the lowest 32 KB of flash is cached.** Code beyond that, or in RAM, runs uncached.

## 6. Speed

The model was checked against RTL simulation: within 2 % on all nine programs, for both CPUs.
In that simulation, where a step takes 5.35 ns, the measured average is 1.74.

With the step times of the finished layouts `click14` and `ram2`:

| Prototype against today (C) | Small loops (5) | Larger (4) | All |
|---|---|---|---|
| Setting 0, typical, pins 8 ns | 1.93 | 1.34 | **1.64** |
| Setting 0, slow corner, pins 12 ns | 1.90 | 1.34 | 1.62 |
| Setting 0, typical, bare pads | 1.35 | 1.20 | 1.28 |
| Setting 1, typical, pins 8 ns | 1.58 | 1.27 | 1.44 |
| Setting 3, typical, pins 8 ns | 1.13 | 1.10 | 1.12 |

Per program at setting 0: crc 2.36, sort 2.22, fir **0.99**, print 2.34 and 2.20, byte-code interpreter
1.17 and 1.49, text parser 1.51 and 1.21. The other options in the table, and section 5, still assume
equal steps, which gives 1.62 for this version. `fir` gains nothing: its loop is larger than 128 bytes and
evicts itself. If every fetch were free, the average would be 2.70.

The programs are small and were written or picked for this study. Your own code may differ a lot.

## 7. The layout

| | `click14` | `ram1` | `ram2` |
|---|---|---|---|
| Routing, LVS, antenna errors | 0 | 0 | 0 |
| Precheck | 10 of 10 | 10 of 10 | 10 of 10 |
| Fullness | 85.8 % | 88.6 % | 87.8 % |
| Routing time | 6.5 min | 86 min | 4 min |
| Step margin, slow corner, setting 0 (goal 1.10) | 1.37 | 1.21 | 1.27 |
| Write pulse, worst corner (goal 1.20) | met | **1.19** | 2.2 |
| Flow | `harden.sh` | two parts | `harden.sh` |

**Why `ram1` was hard to route (M).** I repeated its first router iterations with a report after each one. After
the seventh report all 11 violations left were in one spot of half a micron, at (138.6, 95.6), and nowhere near the
SRAM. I stopped there, so I have not seen where the very last three were; type and layer are the same. In that
spot the clock of block 0 ran on Metal2 between packed gates and met net `_1167_`. OpenROAD gives clock wires
double spacing by default, and there was no room for it. `CTS_APPLY_NDR: "none"` turns that off. `ram2` had no
violation left after four iterations. The joined constant pins may have helped too; I did not test the two apart.
The price is that other wires may lie closer to the clocks, and `click_timing.py` counts neighbours as quiet.

**Why one part is enough now.** LibreLane cuts the rows of cells round the SRAM *after* it has placed the ring,
and leaves a row whole if a ring cell is in it. The ring now stands in rows 64 to 76, above the SRAM, where
nothing has to be cut. Checked in `ram2`'s flow: no row and no cell overlaps the SRAM, and all 76 fixed cells are
in place. The ring's own speed did not suffer, although its clock wires are 8 % longer.

The self-test on the netlist with the layout's own delays and IHP's SRAM model, in us:

| Corner | `click14`, setting 0 | `ram2`, setting 0 | `click14`, setting 3 | `ram2`, setting 3 |
|---|---|---|---|---|
| Fast | 1152 | 646 | 1174 | 848 |
| Typical | 1388 | 818 | 1421 | 1129 |
| Slow | 1811 | 1130 | 1884 | 1652 |

It also passes without a clock, with two other sets of random start contents, and with noise on the SRAM's
output from the clock edge on (`+ramhold=0`): 24 of 24 runs.

## 8. SPICE of `ram2`

Transistor level, with IHP's models. The wires of the ring are those of the layout.

**The ring (M).** All pulses reach the full supply, in five corners.

| | SPICE | `click_timing.py` |
|---|---|---|
| Step, setting 0, fast / typical / slow | 3.95 / 5.82 / 9.17 ns | 4.11 / 6.07 / 9.59 ns |
| Step, setting 3, slow | 20.2 ns | 21.1 ns |
| Write pulse at the rs2 latches, fast / typical / slow | 0.23 / 0.35 / 0.54 ns | 0.24 / 0.36 / 0.59 ns |

With random differences between the transistors, 300 chips made no wrong write. Five standard deviations below
the average the pulse is still 1.9 times what the library asks for.

**The SRAM on its supply path.** `scripts/spice_ram.py` simulates the whole macro: write, read, write zeros over ones,
read another byte, read back. The path has Tiny Tapeout's power switch and straps, from their `ihp-sg13cmos5l`
branch, then our stripes, the wrapper's Metal3 and vias, and the macro's own Metal4 columns.

| Corner | Lowest supply at the SRAM | Access, ideal supply | With the path | Library |
|---|---|---|---|---|
| Typical, 1.20 V | 1.073 V | 3.05 to 3.12 ns | 3.14 ns | 2.99 ns |
| Slow, 1.08 V | 1.008 V | 4.89 to 5.00 ns | 5.13 ns | 5.02 ns |
| Fast, 1.32 V | 1.121 V | 2.02 ns | 2.10 ns | 1.85 ns |

- Every read was right. **From our stripes to the SRAM, wrapper included, at most 7 mV are lost.**
- The SRAM alone pulls its supply down by 47 mV at typical. The rest comes from the standard cells: I let them take
  the energy of a whole step, 24 pJ, right at the clock edge. That is too much, so the real dip is smaller.
- With 3 Ohm more in both the supply and the ground it still works, in 3.43 ns.
- With these access times and the ring's periods from SPICE, the step margin at setting 0 is 1.26 / 1.23 / 1.20
  (fast / typical / slow), and 1.24 / 1.22 / 1.19 for the write pulse. The goal is 1.10.

**The timer's mutex (M).** `scripts/spice_mutex.py` moves the CPU's request closer and closer to a tick, until the
mutex hangs longest. In seven corners and 90 random chips it never granted both, the loser saw no pulse, and
the count made one clean step. Without a contest the CPU gets the timer after 0.24 / 0.32 / 0.46 ns (fast /
typical / slow). The longest wait was 7.5 ns, in the slow corner at -40 C, for two requests less than a
femtosecond apart. The clock pulse of the count is 0.31 ns wide at its narrowest; it needs 0.22.

**The SPI clock (M, the board assumed).** `scripts/spice_spi.py` has the loop with this layout's wires, Tiny Tapeout's
multiplexer from their sources, the PDK's 30 mA pad, the package, a trace of 60 Ohm and 15 pF of memory. The clock starts,
pauses and starts again.

| Trace, one way | Fast | Typical | Slow |
|---|---|---|---|
| 0.7 ns, about 10 cm: SCK | 55 to 63 MHz | 34 to 37 MHz | 23 to 25 MHz |
| left when a bit is read | 3.9 ns | 13.5 ns | 23.6 ns |
| our input bounces for / the filter covers | 1.8 / 2.8 ns | 0 / 4.1 ns | 0 / 6.5 ns |
| 1.1 ns, about 16 cm: bounces for / covers | 2.5 / 2.8 ns | 0 / 4.1 ns | not run |
| 1.8 ns, about 26 cm | **extra ticks** | 2.0 / 4.1 ns | not run |
| 2.5 ns, about 35 cm | **5.3** / 2.8 ns | **a double tick** | 0 / 6.5 ns |

- The echo from the far end holds the pad halfway for twice the length of the trace, and our input sees that as extra
  edges. The two taps of the delay line keep them out as long as they end within the time between the taps.
- The bouncing lasts twice the trace and 0.26 ns more. **On a fast chip the limit is therefore 1.25 ns, about 18 cm from
  the chip to the memories, and about 14 cm with the margin of 1.2 that the other fixed races have.** A typical chip
  stands about 27 cm. Some runs beyond the limit pass, by luck.
- With the QSPI Pmod plugged straight into the board this should be kept. An extension cable may break it:
  `docs/info.md` should say so. The other parts that the demo board has on these pins are not in the simulation.
- Not tried: taps 13 cells apart instead of 11 (`SETTLE` in `src/spi_mem.sv`) should allow about 3 cm more at no cost in
  speed or area. It needs a new layout.

**What is assumed.** 0.3 Ohm and 0.5 nH for pads and bond wires is a guess, and so is a tile in the middle of the
chip. Whether this shuttle uses the power switch is not known; the tile leaves room for it. The wires inside the
macro are capacitors, from the length of its metal; their resistance is left out, and so is that of its Metal1 to
Metal3 supplies. 30 unused rows are one row of larger cells. This is no proof for silicon, but there is no sign of
a problem either.

## What the prototype passes (M)

- `make lint` without warnings, `make sim` at settings 0 and 3.
- The self-test without a clock and with 60 random resets.
- 84 random programs and 24 with long jumps, all right.
- cocotb as CI runs it, 2 of 2, on the RTL and on the netlist of `ram2` with IHP's SRAM model.

## Before this could be submitted

1. **Power** (section 1) is unproven in silicon, for this adapter and for the published method alike. SPICE shows no
   problem (section 8).
2. GitHub's action has built it, with the same fullness, wire length and cell counts as `ram2`.
3. The resizer may put a buffer in front of `u_spi.u_sent`; without that exception the flow stops with an error. In
   `ram2` it added one small buffer and left the gate alone. That only adds delay in a loop that waits for itself,
   and `click_timing.py` includes it.
4. Not adapted: `docs/info.md`, `CLAUDE.md`.
5. The walkthrough names another PDK commit (`2bbec75`) than ours (`e73adb4`). Check which one the
   shuttle uses.

## Files

- `src/click_ram.v`, `src/click_serv.v`, `src/click_ctrl.v`, `src/click_cells.v`: the prototype
- `src/ram/`: the SRAM in its wrapper, written by `scripts/wrap_ram.py`; `src/pdn_cfg.tcl`: the power stripes
- `scripts/place_ring.py`: writes `src/ring.cfg`, the places of the SRAM and the ring
- `test/Makefile`: takes the SRAM's model along in the gate-level test
- `scripts/click_timing.py`: checks the SRAM as well, with `--ram src/ram`
- `scripts/spice_ring.py` and `scripts/spice_mismatch.sh`, both with `--ram src/ram`, `scripts/spice_ram.py`,
  `scripts/spice_spi.py` and `scripts/spice_mutex.py` (both with `scripts/spice_cells.py`): SPICE
- `scripts/sdf_sim.sh`, `tb/ram256x8_r90.v`: the netlist with real delays and IHP's SRAM model
- Not in git, only in the worktree: the layouts `build/ram1` and `build/ram2`, and in `build/sram/` the trial layout, the speed model with its programs, and
  the DRC and connection checks of the wrapper
