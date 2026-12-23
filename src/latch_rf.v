/*
 * 16 x 32 bit register file for RV32E, made of latches and accessed as
 * 64 bytes, for serv_rf_ram_if with an 8-bit RAM interface.
 *
 * Address, data and wen come from registers clocked by clk. wclk pulses when
 * they have settled. x0 is not stored. The latches have a reset only because
 * the PDK's resettable latch is smaller than the plain one.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module latch_rf (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       wclk,
    input  wire       wen,
    input  wire [5:0] waddr,
    input  wire [7:0] wdata,
    input  wire [5:0] raddr,
    output wire [7:0] rdata
);
  wire [7:0] mem[0:63];

  genvar i, k;
  generate
    for (i = 0; i < 4; i = i + 1) begin : g_x0
      assign mem[i] = 8'd0;
    end
    for (i = 4; i < 64; i = i + 1) begin : g_word
      wire gate;
      wire sel = wen & (waddr == i);
      ring_gate u_gate (.clk(wclk), .en(sel), .g(gate));
      for (k = 0; k < 8; k = k + 1) begin : g_bit
        ring_latch u_bit (.d(wdata[k]), .g(gate), .rst_n(rst_n), .q(mem[i][k]));
      end
    end
  endgenerate

  reg [7:0] rdata_q;
  always @(posedge clk) rdata_q <= mem[raddr];
  assign rdata = rdata_q;
endmodule
