# Clockless SERV for Tiny Tapeout (IHP SG13CMOS5L)

A RISC-V CPU (RV32E) that works on four bits at a time, built from asynchronous
click stages. The decoder and much of the datapath come from [SERV](https://github.com/olofk/serv)
by Olof Kindgren (ISC licence); the sequencing is new, and has no clock. The
memory interface makes its own, which pauses when there is nothing to do.

- `src/click_ctrl.v`: the control ring: join, matched delay, write pulse, demux
- `src/click_serv.v`: the CPU, as six click blocks
- `src/click_ram.v`: PROTOTYPE, registers and instruction cache in one SRAM macro, see `SRAM.md`
- `src/ram/`: the macro in a wrapper that brings its supplies out, made by `scripts/wrap_ram.py`
- `src/click_timer.v`: a timer on the `clk` pin, the only thing that uses it
- `src/click_cells.v`: hand-placed cells, the only PDK-specific file
- `src/spi_mem.sv`: memory on 4-bit SPI flash and PSRAM, with a pausible clock
- `src/ring.cfg`: fixed places for the SRAM and the control ring, from `scripts/place_ring.py`
- `src/project.v`: Tiny Tapeout top level
- `src/serv`: the original SERV, for reference; not part of the chip
- `sw/`: self-test program

## Checks

    nix develop                  # or: direnv allow
    make lint sim                # full self-test on the RTL, rough delays
    scripts/harden.sh            # layout; see the script for what it needs
    scripts/click_timing.py build/harden/runs/wokwi/final $CELLS/lib --ram src/ram --sdf build/filled
    cp -r build/harden/runs/wokwi/final/nl build/filled/
    scripts/sdf_sim.sh build/filled $CELLS/verilog "0 1 2 3"

`$CELLS` is `libs.ref/sg13cmos5l_stdcell` in the PDK.

The normal timing report assumes a clock period. It cuts the control ring and
the SPI clock, which are loops, so it cannot check them. `click_timing.py`
calculates their delays from the cell library and the extracted wires. Always
run it on a new layout.

See [docs/info.md](docs/info.md) for how it works and the pinout.
