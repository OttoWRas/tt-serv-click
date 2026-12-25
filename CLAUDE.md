# CLAUDE.md

A RISC-V CPU (RV32E) without a clock, built from asynchronous click stages, for
Tiny Tapeout on IHP SG13CMOS5L, in two tiles. `README.md` lists the source files;
`docs/info.md` has the memory map, pinout and board set-up. Read the comment at
the top of a source file before changing it: the protocol is explained there.

## Commands

Tools come from the Nix dev shell (`nix develop`, or direnv). The `.devcontainer`
is Tiny Tapeout's own and is not used.

    make lint                                  # must stay free of warnings
    make sim                                   # full self-test, delay settings 0 and 3
    build/tb_serv/Vtb_serv +dly=0 +clk=0       # one run, after make sim; +vcd for waves
    make -C sw install                         # after changing sw/test.c, see below

The cocotb tests that CI runs. `make` succeeds even if a test fails, hence the
second command:

    cd test
    uv run --no-project --with-requirements requirements.txt make
    uv run --no-project --with-requirements requirements.txt python -m cocotb_tools.check_results results.xml

Testbench options (`+clk`, `+again`, `+out`, `+in`, `+skew`, `+ring`, `+left`)
are described at the top of `tb/tb_serv.sv` and at `qspi_pmod` in `tb/spi_model.sv`.
After a change to the control, the timer or the SPI interface, also run without a
clock (`+clk=0`), with fast and slow pins, and with `+again=60`.

For a change to the CPU the self-test is not enough. `build/rnd/run.sh src 0 84`
and `build/rnd/run.sh src 1000 1024` compare random programs and long jumps with a
model of the CPU. They are not in git, so they may be missing.

Layout and the checks that follow it. `$PDK` is the version folder that holds
`ihp-sg13cmos5l/`; for `harden.sh`, `PDK_ROOT` is the folder above `ciel/`.

    TT_TOOLS=... PDK_ROOT=... DIR=myrun scripts/harden.sh     # about 20 minutes
    F=build/myrun/runs/wokwi/final CELLS=$PDK/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell
    scripts/click_timing.py $F $CELLS/lib --paths --sdf build/filled   # must exit 0
    cp -r $F/nl build/filled/
    scripts/sdf_sim.sh build/filled $CELLS/verilog "0 3" 46   # read the output: it always exits 0

- `harden.sh` needs podman and an active Python 3.11 environment with
  `librelane==3.1.0` and the `requirements.txt` of a tt-support-tools clone, which
  is `TT_TOOLS`. Keep both outside `/tmp`.
- It deletes `build/$DIR` first, so give every layout its own `DIR`.
- Run one layout at a time, and one `sdf_sim.sh` at a time (they share `build/sdf`).
- Stopping a layout leaves its podman container running. Stop that one as well,
  after checking its working folder.
- Gate-level test: copy `$F/nl/*.nl.v` to `test/gate_level_netlist.v`, then in
  `test/` run make as above with `PDK_ROOT=$PDK GATES=yes`.
- Without the `--sdf` step some gates of the loops have no delay, and the
  simulation ends with "timeout after 0 outputs".

## How it fits together

One token goes round the ring in `click_ctrl.v`, once per step: join, matched
delay, write pulse, demux. An instruction takes a step to ask for it, one to load
it, and one or two passes of eight steps, four bits each. The demux sends a
request only to those of the six blocks in `click_serv.v` that have something to
do, and each makes its own local clock pulse. Block 0 (SEQ) must be selected in
every step: the join relies on it. Channels are 2-phase, so a request is an edge;
only the timer's request and grant are levels.

- Memory is one more channel of that ring. `spi_mem.sv` has a pausible clock: SCK
  is read back from its pin, and the next edge waits for it.
- `clk` drives the timer and nothing else. The CPU must work when it stands still.
- `ui[1:0]` is read during reset and selects the matched delay (3 is slowest).
- Memory limits the speed, not the CPU: setting 3 makes the self-test only about
  2 % slower than setting 0.

## What a passing test does not tell you

- RTL simulation uses rough delays from `click_cells.v` (`SIM_DELAYS`). It checks
  the logic, never the timing.
- The timing report of the layout flow cuts the ring and the SPI clock, which are
  loops. Only `click_timing.py` checks those, on a finished layout.
- `sdf_sim.sh` does not check setup and hold.
- No digital simulation shows an undecided mutex (`cc_mutex`). That takes SPICE.
- cocotb runs only the first 9 outputs, with `clk` at 0. It does not reach the
  timer or RAM B, and also passes with old `.hex` files.

## Rules for the asynchronous parts

- Do not add logic on `clk`, and no `always @(posedge clk)` in the CPU. New state
  belongs to one of the click blocks.
- A gate whose delay or glitches matter is instantiated by hand in
  `click_cells.v`, in two versions: rough delays for simulation and the PDK cell.
  No other RTL file names PDK cells.
- No constant inputs on gates in the ring or the SPI loop: OpenSTA drops those,
  cuts the others as loops, and the gate seems to have no delay. Use a gate with
  fewer inputs.
- Instance names are used outside the RTL. After adding, removing or renaming a
  cell of the control, SPI or timer, check `src/click.sdc`, `RSZ_DONT_TOUCH_RX` in
  `src/config.json`, `scripts/click_timing.py`, `scripts/spice_ring.py` and
  `scripts/place_ring.py`. Then write `src/ring.cfg` again with
  `python3 scripts/place_ring.py > src/ring.cfg`; do not edit it by hand.

## Things that must change together

- A new source file: `SRC` in `Makefile`, `PROJECT_SOURCES` in `test/Makefile`,
  `source_files` in `info.yaml`.
- The number of outputs of the self-test (now 46): `sw/test.c`, `tb/tb_serv.sv`,
  `tb/tb_sdf.v`, the comment in `scripts/sdf_sim.sh`. Then `make -C sw install`
  updates `test/test.hex` and `test/expected.hex`, which CI uses because it has no
  RISC-V compiler.
- What the user of the chip sees: `docs/info.md` and `info.yaml`, which go into the
  Tiny Tapeout datasheet.

## Working on it

- The two tiles are about 86 % full (24 December 2026). Say what a change costs in area.
- Ask before adding something that was not requested: a pin, a setting, a mode.
- Commit only when asked, and leave pushing to the user.
- `src/serv` is the original SERV, for reference. It is not built; do not change it.
- `build/` is not in git and holds earlier layouts that take long to make again.
  Do not clean it as a whole; `make clean` removes only the simulation.
- Do not run a formatter over existing files. Verible's style warnings are
  not a target; `make lint` is.
