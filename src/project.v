/*
 * Self-timed SERV: a bit-serial RISC-V CPU (RV32E) clocked by a click ring.
 *
 * The CPU has no clock of its own from outside. It runs at the speed of the
 * matched delay, and stops completely while a memory access is under way.
 * Only the SPI memory interface uses the external clock.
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
  // Ring settings are taken from the input pins during reset.
  reg [3:0] cfg;
  /* verilator lint_off LATCH */
  always @(*) if (!rst_n) cfg = ui_in[3:0];
  /* verilator lint_on LATCH */
  wire sel_ext = cfg[3];

  reg [1:0] done_s;
  wire core_clk, wclk, pause, done, ext_ack, idle;

  click_ring u_ring (
      .rst_n  (rst_n),
      .dly_sel(cfg[2:0]),
      .pause  (pause),
      .ext_req(done),
      .ext_ack(ext_ack),
      .idle   (idle),
      .ext_clk(clk),
      .sel_ext(sel_ext),
      .clk_o  (core_clk),
      .wclk_o (wclk)
  );

  // ------------------------------------------------------------- CPU
  wire [31:0] ibus_adr, dbus_adr, dbus_dat, spi_rdata;
  wire [3:0] dbus_sel;
  wire ibus_cyc, dbus_cyc_raw, dbus_we, mem_ack;

  wire rf_rreq, rf_wreq, rf_ready, wen0, wen1, wdata0, wdata1, rdata0, rdata1;
  wire [4:0] wreg0, wreg1, rreg0, rreg1;

  // SERV needs a few clock edges in reset. On the external clock, also wait
  // for the start-up edge on done, or it would look like the first answer.
  reg [2:0] boot;
  always @(posedge core_clk or negedge rst_n)
    if (!rst_n) boot <= 3'd0;
    else boot <= {boot[1:0], boot[0] | ~sel_ext | done_s[1]};
  wire cpu_rst = ~boot[2];
  // SERV only clears its state on a clock edge, so what was left from before
  // the reset must not reach the bus.
  wire dbus_cyc = dbus_cyc_raw & ~cpu_rst;

  reg [7:0] gpi, gpo;
  reg io_ack;
  wire is_io = dbus_adr[25];

  /* verilator lint_off PINCONNECTEMPTY */
  serv_top #(
      .WITH_CSR(0),
      .RESET_PC(32'd0)
  ) u_serv (
      .clk        (core_clk),
      .i_rst      (cpu_rst),
      .i_timer_irq(1'b0),
      .o_rf_rreq  (rf_rreq),
      .o_rf_wreq  (rf_wreq),
      .i_rf_ready (rf_ready),
      .o_wreg0    (wreg0),
      .o_wreg1    (wreg1),
      .o_wen0     (wen0),
      .o_wen1     (wen1),
      .o_wdata0   (wdata0),
      .o_wdata1   (wdata1),
      .o_rreg0    (rreg0),
      .o_rreg1    (rreg1),
      .i_rdata0   (rdata0),
      .i_rdata1   (rdata1),
      .o_ibus_adr (ibus_adr),
      .o_ibus_cyc (ibus_cyc),
      .i_ibus_rdt (spi_rdata),
      .i_ibus_ack (ibus_cyc & mem_ack),
      .o_dbus_adr (dbus_adr),
      .o_dbus_dat (dbus_dat),
      .o_dbus_sel (dbus_sel),
      .o_dbus_we  (dbus_we),
      .o_dbus_cyc (dbus_cyc_raw),
      .i_dbus_rdt (is_io ? {24'd0, gpi} : spi_rdata),
      .i_dbus_ack (dbus_cyc & (is_io ? io_ack : mem_ack)),
      .o_ext_funct3(),
      .i_ext_ready(1'b0),
      .i_ext_rd   (32'd0),
      .o_ext_rs1  (),
      .o_ext_rs2  (),
      .o_mdu_valid()
  );
  /* verilator lint_on PINCONNECTEMPTY */

  // ------------------------------------------------------------- Registers
  // RV32E has 16 registers, so the top bit of the register number is dropped.
  wire [6:0] rf_waddr, rf_raddr;
  wire [7:0] rf_wdata, rf_rdata;
  wire rf_wen, rf_ren;

  serv_rf_ram_if #(
      .width   (8),
      .csr_regs(0)
  ) u_rf_if (
      .i_clk   (core_clk),
      .i_rst   (cpu_rst),
      .i_wreq  (rf_wreq),
      .i_rreq  (rf_rreq),
      .o_ready (rf_ready),
      .i_wreg0 (wreg0),
      .i_wreg1 (wreg1),
      .i_wen0  (wen0),
      .i_wen1  (wen1),
      .i_wdata0(wdata0),
      .i_wdata1(wdata1),
      .i_rreg0 (rreg0),
      .i_rreg1 (rreg1),
      .o_rdata0(rdata0),
      .o_rdata1(rdata1),
      .o_waddr (rf_waddr),
      .o_wdata (rf_wdata),
      .o_wen   (rf_wen),
      .o_raddr (rf_raddr),
      .o_ren   (rf_ren),
      .i_rdata (rf_rdata)
  );
  latch_rf u_rf (
      .clk  (core_clk),
      .rst_n(rst_n),
      .wclk (wclk),
      .wen  (rf_wen),
      .waddr(rf_waddr[5:0]),
      .wdata(rf_wdata),
      .raddr(rf_raddr[5:0]),
      .rdata(rf_rdata)
  );

  // ------------------------------------------------------------- Memory
  // A request sets busy, which pauses the ring. The answer is the token that
  // restarts it, so the first step after it can use the data straight away.
  // On the external clock nothing pauses, and the answer is synchronised.
  wire mem_cyc = ibus_cyc | (dbus_cyc & ~is_io);
  reg busy, req;
  assign mem_ack = busy & (~sel_ext | (done_s[1] != req));
  assign pause   = busy | ~boot[0];

  always @(posedge core_clk or negedge rst_n)
    if (!rst_n) begin
      busy   <= 1'b0;
      req    <= 1'b0;
      done_s <= 2'b00;
      io_ack <= 1'b0;
      gpi    <= 8'd0;
      gpo    <= 8'd0;
    end else begin
      done_s <= {done_s[0], done};
      if (busy) busy <= ~mem_ack;
      else if (mem_cyc) begin
        busy <= 1'b1;
        req  <= ~req;
      end
      gpi    <= ui_in;
      io_ack <= dbus_cyc & is_io & ~io_ack;
      if (dbus_cyc & is_io & dbus_we & ~io_ack) gpo <= dbus_dat[7:0];
    end

  wire sck, cs_flash_n, cs_ram_n, mosi;
  spi_mem u_spi (
      .clk       (clk),
      .rst_n     (rst_n),
      .req       (req),
      .done      (done),
      .addr      (ibus_cyc ? ibus_adr[24:0] : dbus_adr[24:0]),
      .we        (~ibus_cyc & dbus_we),
      .sel       (dbus_sel),
      .wdata     (dbus_dat),
      .rdata     (spi_rdata),
      .sck       (sck),
      .cs_flash_n(cs_flash_n),
      .cs_ram_n  (cs_ram_n),
      .mosi      (mosi),
      .miso      (uio_in[2])
  );

  // Pinout of the QSPI Pmod. SD2 and SD3 are held high (no write protect, no
  // hold), and the second RAM is never selected.
  assign uio_out = {1'b1, cs_ram_n, 1'b1, 1'b1, sck, 1'b0, mosi, cs_flash_n};
  assign uio_oe  = rst_n ? 8'b1111_1011 : 8'b0000_0000;
  assign uo_out  = gpo;

  wire _unused = &{ena, uio_in[7:3], uio_in[1:0], ext_ack, idle, rf_ren, rf_waddr[6],
                   rf_raddr[6], ibus_adr[31:25], dbus_adr[31:26], 1'b0};
endmodule
