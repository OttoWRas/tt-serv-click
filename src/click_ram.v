/*
 * PROTOTYPE. One 256 x 8 SRAM macro for the registers and an instruction cache.
 *
 *   0- 63  registers x0 to x15, lowest byte first, zero after reset
 *  64- 95  tags, one for each word below: bits 14:7 of its address, inverted.
 *          0, written after reset, means that the word is not valid.
 * 128-255  32 words of code, direct mapped
 *
 * There is one port, so one access a step. The macro takes its inputs at the
 * same clock edge as the registers of block SEQ, and its output is good about
 * 3 ns later. It keeps its output until the next read.
 *
 * An instruction with two source registers takes an extra step for every byte:
 * rs2 is read in that step and kept in a latch, opened by the write pulse at
 * the end of it. rs1 is read next, and used straight from the macro.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module click_ram (
    input  wire       clk,       // of block SEQ
    input  wire       rst_n,
    input  wire       wr_pulse,
    input  wire       en,        // an access at the next clock edge
    input  wire       we,
    input  wire [7:0] addr,
    input  wire [7:0] din,
    input  wire       keep,      // rs2 is on the output now
    input  wire       high,      // which four bits of the byte
    output wire [7:0] dout,
    output wire [3:0] rs1,
    output wire [3:0] rs2
);
  cc_ram u_ram (.clk(clk), .en(en), .we(we), .addr(addr), .din(din), .dout(dout));

  wire g;
  wire [7:0] b;
  rf_gate u_gate (.clk(wr_pulse), .en(keep), .g(g));
  genvar i;
  generate
    for (i = 0; i < 8; i = i + 1) begin : g_bit
      rf_latch u_bit (.d(dout[i]), .g(g), .rst_n(rst_n), .q(b[i]));
    end
  endgenerate
  assign rs1 = high ? dout[7:4] : dout[3:0];
  assign rs2 = high ? b[7:4] : b[3:0];
endmodule
