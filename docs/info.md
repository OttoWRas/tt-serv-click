## How it works

A RISC-V CPU (RV32E, no interrupts or CSRs) without a clock. It grew out of SERV,
and works on four bits at a time. One token runs round a ring of click stages,
once for every four bits:

1. A *join* waits until every block that was given work has acknowledged it.
2. A matched delay gives the logic time to settle.
3. A pulse writes the register file latches, if there is a byte to write.
4. A *demux* sends a request to the blocks with something to do in this step.

Each of the six blocks (sequencer, program counter, address, data, instruction,
output) makes a local clock pulse from its request, so registers that do not
change get no pulse at all.

Memory is one more channel of the demux and the join. While it works, the CPU
stands still with no switching.

The SPI interface makes its own clock. SCK is read back from its pin, and the
next edge waits until the last one has returned and passed a delay line. SPI is
therefore as fast as the pins allow. The clock pauses when there is nothing to
do, and starts again on a request. Data moves four bits at a time. The flash
stays selected after a fetch and the next word is read ahead, so instructions
that follow on need no new command and address.

Both memories are kept in modes with short commands: the flash in continuous
read mode, where a read starts with the address, and the RAM in QPI mode, where
the command takes two SCK periods instead of eight. The chip sets this up after
every reset (F5 and 35 to the RAM, FF and EB to the flash), whatever mode it
finds them in.

| Address | |
|---|---|
| 0x0000000 | flash, 16 MB; execution starts at 0 |
| 0x1000000 | RAM A, 8 MB |
| 0x1800000 | RAM B, 8 MB |
| 0x2000000 | write: output pins, read: input pins |
| 0x2000004 | read: timer, 24 bits |

The timer is the only thing that uses the `clk` pin. It counts every eighth cycle:
microseconds with a clock of 8 MHz, and up to 66 MHz is allowed. After reset it
starts at 0, and after 2^24 counts it starts over. A read takes no longer than a
read of the input pins, give or take a few nanoseconds, whatever the clock does.
Without a clock the timer stands still, and everything else works.

## How to test

Connect the QSPI Pmod with a program in flash (`make sw` builds the self-test).
The memories need two things that the chip does not do itself:

- **Flash, once:** set the non-volatile QE bit (commands 06, then 31 02). A
  W25Q128JV with order code IM leaves the factory without it, and then does not
  answer four-bit reads.
- **RAMs, after every power-up:** wait 150 µs and send the reset commands 66 and
  99 to each, as its datasheet asks, before `rst_n` is released.

After the chip has run, the memories stay in their fast modes until they lose
power. To write a new program to the flash, hold `rst_n` low and first send it
FF.

1. Pull `rst_n` low and set `ui[1:0]` to the delay (3 is slowest).
2. Release `rst_n`. The setting is kept, and the pins become ordinary inputs.
3. The self-test expects 0x5a on `ui` and writes the values in
   `test/expected.hex` to the output pins, one after the other.
4. Lower the delay setting until the results go wrong to find the speed limit.

SCK (`uio[3]`) must be free to follow the chip: if something else holds the pin,
the clock stops. Keep its trace short, below about 15 cm: the echo of a longer
one can look like another edge. Its frequency shows how fast the chip and the
pins are.

## External hardware

[QSPI Pmod](https://github.com/mole99/qspi-pmod) with flash and PSRAM.
