/*
 * RV32E register file: 15 x 32 latches, x0 reads as 0.
 *
 * Both operands are read one bit at a time, at the same bit position, so every
 * register needs a single 32:1 mux, shared by the two read ports. Writes are
 * a byte wide.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module click_rf (
    input  wire       rst_n,
    input  wire [3:0] wr_pulse,
    input  wire       wen,
    input  wire [3:0] rd,
    input  wire [1:0] wbyte,
    input  wire [7:0] wdata,
    input  wire [4:0] bitno,
    input  wire [3:0] rs1,
    input  wire [3:0] rs2,
    output wire       q1,
    output wire       q2
);
  wire [31:0] bs;  // one-hot bit select
  wire [15:0] bit_of;
  assign bit_of[0] = 1'b0;

  genvar i, b, k;
  generate
    for (i = 0; i < 32; i = i + 1) begin : g_bs
      assign bs[i] = (bitno == i);
    end
    for (i = 1; i < 16; i = i + 1) begin : g_reg
      wire [31:0] m;
      wire [15:0] n;
      for (b = 0; b < 4; b = b + 1) begin : g_byte
        wire g;
        rf_gate u_gate (.clk(wr_pulse[b]), .en(wen & (rd == i) & (wbyte == b)), .g(g));
        for (k = 0; k < 8; k = k + 1) begin : g_bit
          rf_latch u_bit (.d(wdata[k]), .g(g), .rst_n(rst_n), .q(m[8*b+k]));
        end
      end
      for (k = 0; k < 16; k = k + 1) begin : g_rd
        rf_aoi22 u_rd (.a1(m[2*k]), .a2(bs[2*k]), .b1(m[2*k+1]), .b2(bs[2*k+1]), .y(n[k]));
      end
      assign bit_of[i] = ~&n;
    end
  endgenerate

  assign q1 = bit_of[rs1];
  assign q2 = bit_of[rs2];
endmodule
