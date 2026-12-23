# SPDX-License-Identifier: Apache-2.0
"""Runs the first stage of sw/test.c on RTL and on the gate-level netlist.

The CPU makes its own timing from gate delays. The RTL has rough ones, and for
the netlist the Makefile adds some to the cell models. This checks the logic;
the real timing is checked by scripts/click_timing.py and scripts/sdf_sim.sh.
"""
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import Timer, ValueChange, with_timeout

EXPECTED = [int(x, 16) for x in Path("expected.hex").read_text().split()]
STAGE = 9  # outputs per stage


async def run(dut, dly):
    dut.ena.value = 1
    dut.ui_in.value = dly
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
async def test_slowest(dut):
    await run(dut, dly=3)


@cocotb.test()
async def test_fastest(dut):
    await run(dut, dly=0)
