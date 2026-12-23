# SPDX-License-Identifier: Apache-2.0
"""Runs the first stage of sw/test.c on RTL and on the gate-level netlist.

Gate-level cells have zero delay here, and a ring without delay would loop
forever, so the netlist is only tested on the external clock. The ring is
tested on the RTL with modelled delays, and after layout by scripts/.
"""
import os
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import Timer, ValueChange, with_timeout

GATES = os.environ.get("GATES") == "yes"
EXPECTED = [int(x, 16) for x in Path("expected.hex").read_text().split()]
STAGE = 9  # outputs per stage


async def run(dut, dly, ext):
    dut.ena.value = 1
    dut.ui_in.value = ext << 3 | dly
    dut.rst_n.value = 0
    cocotb.start_soon(Clock(dut.clk, 20, unit="ns").start())
    await Timer(205, "ns")
    dut.rst_n.value = 1
    await Timer(50, "ns")
    assert dut.uio_oe.value == 0b11111011
    dut.ui_in.value = 0x5A
    for i, want in enumerate(EXPECTED[:STAGE]):
        await with_timeout(ValueChange(dut.uo_out), 3, "ms")
        assert dut.uo_out.value == want, f"output {i}"


@cocotb.test()
async def test_external_clock(dut):
    await run(dut, dly=7, ext=1)


@cocotb.test(skip=GATES)
async def test_ring(dut):
    await run(dut, dly=5, ext=0)
