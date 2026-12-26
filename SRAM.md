# One SRAM macro for the registers and an instruction cache

State of 26 December 2026. Prototype on branch `sram-explore`, compared with layout `click14`.
The full layout is `ram1`, made with `scripts/harden_ram.sh`.
**M** = measured (tool or simulation), **C** = calculated from measurements, **G** = guessed.

## Verdict

**It works as a full layout; not yet safe to submit.** One 256 x 8 macro replaces the
register file and holds 128 bytes of code. It fits in the two tiles we have, turned by 90 degrees.

- **Speed:** 1.62 times today's CPU, averaged over nine small programs (C, model within 2 % of RTL
  simulation). Small loops gain 1.89, larger programs 1.34. With no pin delay beyond the bare pads
  the average is 1.26. Which one applies depends on the delay through Tiny Tapeout's multiplexer. An earlier
  SPICE estimate, with guessed wire lengths, gave 8.5 ns there and back on a typical chip (5.1 to 16.4 ns
  over position and corner), so 1.62 is the more likely one.
- **Area:** standard cells fill 88.6 % of the space the macro leaves (M),
  against 85.8 % today.
- **Biggest risk:** power. The usual way to feed an SRAM on this process only works when the macro is
  not turned. I made an adapter for the turned one. It passes DRC and precheck, but no chip with it,
  or with the usual way, is known to work.
- **Layout:** 0 routing, LVS and antenna errors, precheck 10 of 10, and the self-test passes on the netlist
  with real delays. Two flaws: one pulse width just misses its goal, and routing took 86 minutes (6.5 for `click14`).

## Options

Speed is the average over nine programs at delay setting 0, typical corner, 8 ns of pin delay.

| Option | Tiles | Cell area used | Speed | Risk |
|---|---|---|---|---|
| Today, latch registers | 1x2 | 85.8 % (M) | 1.00 | known |
| **Both in one 256 x 8, 128 B of code** | 1x2 | **88.6 %** of what is left (M) | **1.62** (C) | own power adapter; hard to route |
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

What I added is a wrapper cell, made by `build/sram/wrap.py`. Each supply column continues on Metal3
for 7 um beside the macro, where two ordinary Metal4 stripes cross it. The normal power grid generator
then connects them.

| Check | Result |
|---|---|
| Foundry DRC deck on the wrapper | 0 violations (M) |
| Metal connectivity of the wrapper | one VDD, one VSS, 66 separate signal pins, no short (M) |
| OpenROAD's connection check of the tile | all shapes on both supplies connected (M) |
| Stripes to the far end of the SRAM's columns, traced in the tile's GDS | right nets (M) |
| Precheck on the finished layout, including DRC | 10 of 10 pass (M) |
| LVS of the tile, with the SRAM as a closed box | 0 errors (M) |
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
| New logic: cache control, tag compare, addresses, rs2 latches | 0 | 3,524 |
| **Cells after synthesis** (M) | **42,226** | **27,077** |
| Added by the layout: clock trees, timing repair | 9,370 | 9,064 |
| **Cells after layout** (M) | **51,596** | **36,141** |
| Wrapper with the SRAM | | 19,318 |
| Space for cells | 60,109 | 40,791 |
| Fullness of that space | 85.8 % | 88.6 % |

At placement densities of 70 to 80 the result stays between 87.7 and 88.6 %. The layout still needs 274
hold buffers (186 today).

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
| `ram1`, routed | 1.21 | 1.66 | 2.12 | 2.71 |

- 89 of 90 checks pass. **The miss:** the write pulse at the rs2 latches, 0.31 ns against a limit of 0.26 ns in
  the typical corner, a ratio of 1.19 for a goal of 1.20. No setting can change it later. A stronger gate for
  that pulse should fix it, and needs a new layout.
- The step is a little faster than today: 5.89 ns against 6.26 ns (typical, setting 0).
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

| Prototype against today (C) | Small loops (5) | Larger (4) | All |
|---|---|---|---|
| Setting 0, typical, pins 8 ns | 1.89 | 1.34 | **1.62** |
| Setting 0, slow corner, pins 12 ns | 1.86 | 1.33 | 1.61 |
| Setting 0, typical, bare pads | 1.32 | 1.19 | 1.26 |
| Setting 1, typical, pins 8 ns | 1.56 | 1.27 | 1.42 |
| Setting 3, typical, pins 8 ns | 1.12 | 1.10 | 1.11 |

Per program at setting 0: crc 2.29, sort 2.19, fir **0.99**, print 2.28 and 2.14, byte-code interpreter
1.17 and 1.49, text parser 1.51 and 1.22. `fir` gains nothing: its loop is larger than 128 bytes and
evicts itself. If every fetch were free, the average would be 2.70.

The programs are small and were written or picked for this study. Your own code may differ a lot.

## Simulation of the layout (M)

The self-test on the netlist with the layout's own delays and IHP's SRAM model, in us:

| Corner | `click14`, setting 0 | `ram1`, setting 0 | `click14`, setting 3 | `ram1`, setting 3 |
|---|---|---|---|---|
| Fast | 1152 | 640 | 1174 | 842 |
| Typical | 1388 | 808 | 1421 | 1116 |
| Slow | 1811 | 1114 | 1884 | 1632 |

It also passes without a clock, and with two other sets of random start contents: 18 of 18 runs.

## What the prototype passes (M)

- `make lint` without warnings, `make sim` at settings 0 and 3.
- The self-test without a clock, with 60 random resets, and with fast and slow pins.
- 84 random programs and 24 with long jumps, all right.
- The gate-level netlist of the trial layout with **IHP's own SRAM model**: 46 of 46 outputs, for eight
  random start contents. Gate delays there are the simple ones of `test/Makefile`, not those of the layout.

## Before this could be submitted

1. A stronger gate for the write pulse of the rs2 latches, and a new layout. Routing needs more room as well: the
   router was stuck on its last three violations for more than an hour.
2. A small LibreLane plug-in step that cuts the cell rows round the SRAM *before* the ring cells are placed.
   In the normal order rows with ring cells stay uncut and run through the macro. `scripts/harden_ram.sh`
   runs the flow in two parts instead, which Tiny Tapeout's GitHub action cannot do.
3. A decision about `u_spi.u_sent`. The resizer stops with an error unless it may put a buffer in front of
   that gate, so the trial allows it. That adds delay inside the SPI clock loop.
4. In CI, the gate-level test needs IHP's SRAM model with a known value on its output at the start.
   Otherwise the unknown value spreads and the test hangs. The RTL model had the same problem and is fixed:
   cocotb on the RTL passes 2 of 2, also with four fixed start values (M). It must run without the
   `PYTHONPATH` of the Nix shell. cocotb on the netlist has not been run, only the same netlist without it.
5. Not adapted: `docs/info.md`, `CLAUDE.md`, `scripts/spice_ring.py`. No SPICE has been run on this layout.
6. The walkthrough names another PDK commit (`2bbec75`) than ours (`e73adb4`). Check which one the
   shuttle uses.

## Files

- `src/click_ram.v`, `src/click_serv.v`, `src/click_ctrl.v`, `src/click_cells.v`: the prototype
- `src/ram/`: the SRAM in its wrapper, written by `scripts/wrap_ram.py`; `src/pdn_cfg.tcl`: the power stripes
- `scripts/harden_ram.sh`: the layout. `src/ring.cfg` comes from `scripts/place_ring.py 33 198`
- `scripts/click_timing.py`: checks the SRAM as well, with `--ram src/ram`
- `scripts/sdf_sim.sh`, `tb/ram256x8_r90.v`: the netlist with real delays and IHP's SRAM model
- Not in git, only in the worktree: the layout `build/ram1`, and in `build/sram/` the trial layout, the speed model with its programs, and
  the DRC and connection checks of the wrapper
