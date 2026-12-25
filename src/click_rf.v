/*
 * RV32E register file: 15 x 32 latches, x0 reads as 0.
 *
 * Both operands are read four bits at a time, at the same place in the word, so
 * every register needs only four 8:1 muxes, shared by the two read ports.
 * Writes are a byte wide.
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
    input  wire [2:0] pos,     // which four bits to read
    input  wire [3:0] rs1,
    input  wire [3:0] rs2,
    output wire [3:0] q1,
    output wire [3:0] q2
);
  wire [7:0] ps;  // one-hot
  wire [15:0] bit_of[0:3];

  genvar i, b, k, c;
  generate
    for (i = 0; i < 8; i = i + 1) begin : g_ps
      assign ps[i] = (pos == i);
    end
    for (i = 1; i < 16; i = i + 1) begin : g_reg
      wire [31:0] m;
      for (b = 0; b < 4; b = b + 1) begin : g_byte
        wire g;
        rf_gate u_gate (.clk(wr_pulse[b]), .en(wen & (rd == i) & (wbyte == b)), .g(g));
        for (k = 0; k < 8; k = k + 1) begin : g_bit
          rf_latch u_bit (.d(wdata[k]), .g(g), .rst_n(rst_n), .q(m[8*b+k]));
        end
      end
      for (c = 0; c < 4; c = c + 1) begin : g_col
        wire [3:0] n;
        for (k = 0; k < 4; k = k + 1) begin : g_rd
          rf_aoi22 u_rd (.a1(m[8*k+c]), .a2(ps[2*k]), .b1(m[8*k+4+c]), .b2(ps[2*k+1]), .y(n[k]));
        end
        assign bit_of[c][i] = ~&n;
      end
    end
    for (c = 0; c < 4; c = c + 1) begin : g_port
      assign bit_of[c][0] = 1'b0;
      assign q1[c] = bit_of[c][rs1];
      assign q2[c] = bit_of[c][rs2];
    end
  endgenerate
endmodule
