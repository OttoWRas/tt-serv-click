## How it works

A bit-serial RISC-V CPU (SERV, RV32E, no interrupts or CSRs) that makes its own
clock. Two handshake stages form a ring; a token passing the first stage gives
the CPU one clock pulse, and a matched delay makes the ring slower than the
slowest logic path. A token passing the second stage gives a second pulse, which
writes the register file.

A memory access pauses the ring: the CPU stops completely, with no switching,
until the SPI interface has the answer. The answer itself is the token that
starts the ring again. Only the SPI interface uses the `clk` pin.

| Address | |
|---|---|
| 0x0000000 | flash, 16 MB; execution starts at 0 |
| 0x1000000 | RAM A, 8 MB |
| 0x2000000 | write: output pins, read: input pins |

## How to test

Connect the QSPI Pmod with a program in flash (`make sw` builds the self-test).

1. Hold `rst_n` low, run `clk` at 50 MHz or less, and set `ui[2:0]` to the delay
   (7 is slowest) and `ui[3]` to 0.
2. Release `rst_n`. The settings are kept, and the pins become ordinary inputs.
3. The self-test expects 0x5a on `ui` and writes the values in
   `test/expected.hex` to the output pins, one after the other.
4. Lower the delay setting until the results go wrong to find the speed limit.

If the ring does not work, set `ui[3]` to 1 in reset: the CPU then runs on `clk`.

## External hardware

[QSPI Pmod](https://github.com/mole99/qspi-pmod) with flash and PSRAM.
