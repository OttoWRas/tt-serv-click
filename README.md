# Self-timed SERV for Tiny Tapeout (IHP SG13CMOS5L)

[SERV](https://github.com/olofk/serv), the bit-serial RISC-V CPU, clocked by an
asynchronous click ring instead of an external clock. SERV itself is an
unmodified submodule in `src/serv`.

- `src/click_ring.v`, `src/ring_cells.v`: the ring and its hand-placed cells
- `src/latch_rf.v`: 16 registers (RV32E) in latches, written by the ring's second pulse
- `src/spi_mem.v`: memory on SPI flash and PSRAM; the only part on the external clock
- `src/project.v`: puts them together
- `sw/`: self-test program; `scripts/`: layout and post-layout timing checks

    git submodule update --init
    nix develop        # or: direnv allow
    make lint sim

See [docs/info.md](docs/info.md) for how it works and the pinout.
