/*
 * A RISC-V CPU (RV32E) without a clock, for Tiny Tapeout. It works on four bits
 * at a time.
 *
 * The CPU is a ring of click stages that waits, without any switching, while
 * memory is working. The SPI memory interface makes its own clock, and pauses
 * it when there is nothing to do. Only the timer uses the clk pin.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module tt_um_serv_click (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
  // The matched delay is chosen by two input pins during reset.
  reg [1:0] dly_sel;
  /* verilator lint_off LATCH */
  always @(*) if (!rst_n) dly_sel = ui_in[1:0];
  /* verilator lint_on LATCH */

  wire req, ack, we, seq, tim_req, tim_ack;
  wire [23:0] count;
  wire [24:0] addr;
  wire [3:0] sel;
  wire [31:0] wdata, rdata;

  click_serv u_cpu (
      .rst_n(rst_n), .dly_sel(dly_sel),
      .mem_req(req), .mem_ack(ack), .mem_addr(addr), .mem_seq(seq), .mem_we(we), .mem_sel(sel),
      .mem_wdata(wdata), .mem_rdata(rdata),
      .tim_req(tim_req), .tim_ack(tim_ack), .timer(count), .gpi(ui_in), .gpo(uo_out));

  click_timer u_timer (.rst_n(rst_n), .clk(clk), .req(tim_req), .ack(tim_ack), .count(count));

  wire sck, cs_flash_n, sd_oe;
  wire [1:0] cs_ram_n;
  wire [3:0] sd;
  spi_mem u_spi (
      .rst_n(rst_n), .req(req), .done(ack), .addr(addr), .seq(seq), .we(we), .sel(sel),
      .wdata(wdata), .rdata(rdata), .sck(sck), .sck_back(uio_in[3]), .cs_flash_n(cs_flash_n), .cs_ram_n(cs_ram_n),
      .sd_o(sd), .sd_oe(sd_oe), .sd_i({uio_in[5:4], uio_in[2:1]}));

  // Pinout of the QSPI Pmod
  assign uio_out = {cs_ram_n, sd[3:2], sck, sd[1:0], cs_flash_n};
  assign uio_oe  = {8{rst_n}} & {2'b11, {2{sd_oe}}, 1'b1, {2{sd_oe}}, 1'b1};

  wire _unused = &{ena, uio_in[7:6], uio_in[0], 1'b0};
endmodule
