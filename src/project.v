/*
 * A bit-serial RISC-V CPU (RV32E) without a clock, for Tiny Tapeout.
 *
 * The clk pin only drives the SPI memory interface. The CPU is a ring of click
 * stages that waits, without any switching, while memory is working.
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

  wire req, ack, we;
  wire [24:0] addr;
  wire [3:0] sel;
  wire [31:0] wdata, rdata;

  click_serv u_cpu (
      .rst_n(rst_n), .dly_sel(dly_sel),
      .mem_req(req), .mem_ack(ack), .mem_addr(addr), .mem_we(we), .mem_sel(sel),
      .mem_wdata(wdata), .mem_rdata(rdata), .gpi(ui_in), .gpo(uo_out));

  wire sck, cs_flash_n, cs_ram_n, mosi;
  spi_mem u_spi (
      .clk(clk), .rst_n(rst_n), .req(req), .done(ack), .addr(addr), .we(we), .sel(sel),
      .wdata(wdata), .rdata(rdata), .sck(sck), .cs_flash_n(cs_flash_n), .cs_ram_n(cs_ram_n),
      .mosi(mosi), .miso(uio_in[2]));

  // Pinout of the QSPI Pmod. SD2 and SD3 are held high (no write protect, no
  // hold), and the second RAM is never selected.
  assign uio_out = {1'b1, cs_ram_n, 1'b1, 1'b1, sck, 1'b0, mosi, cs_flash_n};
  assign uio_oe  = rst_n ? 8'b1111_1011 : 8'b0000_0000;

  wire _unused = &{ena, uio_in[7:3], uio_in[1:0], 1'b0};
endmodule
