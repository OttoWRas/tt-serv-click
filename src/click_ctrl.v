/*
 * The control ring of the click CPU: one token, three stages, and a click
 * DEMUX that hands every step to the blocks that have something to do.
 *
 *   A join --> matched delay --> W write pulse --> D demux --> blocks --+
 *   ^                                                                   |
 *   +------------------------- acknowledges ----------------------------+
 *
 * A  fires when every block that got a request has acknowledged it.
 * W  makes one pulse for the register file latches. By now everything the
 *    blocks launched has settled.
 * D  toggles the request of each block whose sel is high.
 *
 * A block is one click stage: request differs from acknowledge -> local clock
 * pulse -> acknowledge toggles at the far end of the local clock net, which
 * ends the pulse. Channel 0 must be selected in every step.
 *
 * The memory channel leaves the core and has no local clock. It starts with a
 * request outstanding, so the ring waits after reset until the memory
 * interface acknowledges for the first time.
 *
 * To read the timer the CPU has to be granted access. It asks with a level, not
 * a phase: from the step that selects the timer until one step after the count
 * has been copied. The join waits for the grant.
 *
 * All channels are 2-phase bundled data (J. Sparso, Introduction to
 * Asynchronous Circuit Design, 2020, sections 9.2.2 and 9.4).
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module click_ctrl #(
    parameter N = 6
) (
    input  wire         rst_n,
    input  wire [  1:0] dly_sel,  // change only in reset
    input  wire [N-1:0] sel,
    output wire [N-1:0] blk_clk,
    input  wire         mem_sel,
    output wire         mem_req,
    input  wire         mem_ack,
    input  wire         tim_sel,
    output wire         tim_req,  // 1 while the CPU wants the timer
    input  wire         tim_gnt,
    output wire [  3:0] wr_pulse  // the same pulse four times, one per byte
);
  wire [N-1:0] req, ack, empty;

  // A: join. Channel 0 says that a step has been taken. By then the requests of
  // the others must have made them non-empty, or A would fire too early: hence
  // the delay, and the memory request is watched right at its flip-flop, before
  // the inverter and any buffers the layout tools add.
  wire r, ack0_dly, taken, mem_req_n, mem_empty, others0, others1, tim_ok, click_a;
  cc_dly u_ack0_dly (.a(ack[0]), .x(ack0_dly));
  cc_empty u_taken (.req(ack0_dly), .ack(r), .x(taken));
  cc_full u_mem_empty (.req(mem_req_n), .ack(mem_ack), .x(mem_empty));
  cc_and4 u_j0 (.a(empty[1]), .b(empty[2]), .c(empty[3]), .d(mem_empty), .x(others0));
  cc_orn u_tim_ok (.a(tim_gnt), .b_n(tim_req), .x(tim_ok));
  cc_and3 u_j1 (.a(empty[4]), .b(empty[5]), .c(tim_ok), .x(others1));
  // No constant inputs here, for the same reason as at u_tick in spi_mem.sv
  cc_and3 u_join (.a(taken), .b(others0), .c(others1), .x(click_a));
  cc_phase u_r (.clk(click_a), .rst_n(rst_n), .en(1'b1), .q(r));

  // Matched delay
  wire r_dly;
  click_delay u_delay (.a(r), .sel(dly_sel), .x(r_dly));

  // W: write pulse
  wire w, w_click, w_dly;
  cc_full u_w_full (.req(r_dly), .ack(w), .x(w_click));
  genvar i;
  generate
    for (i = 0; i < 4; i = i + 1) begin : g_w
      cc_clkroot u_w_root (.a(w_click), .x(wr_pulse[i]));
    end
  endgenerate
  cc_phase u_w (.clk(wr_pulse[0]), .rst_n(rst_n), .en(1'b1), .q(w));
  cc_dly u_w_dly (.a(w), .x(w_dly));  // latches close before the blocks fire

  // D: demux
  wire d, d_click, d_clk;
  cc_full u_d_full (.req(w_dly), .ack(d), .x(d_click));
  cc_clkroot u_d_root (.a(d_click), .x(d_clk));
  cc_phase u_d (.clk(d_clk), .rst_n(rst_n), .en(1'b1), .q(d));

  generate
    for (i = 0; i < N; i = i + 1) begin : g_ch
      wire go;
      cc_phase u_req (.clk(d_clk), .rst_n(rst_n), .en(sel[i]), .q(req[i]));
      cc_full u_go (.req(req[i]), .ack(ack[i]), .x(go));
      cc_clkroot u_blk_root (.a(go), .x(blk_clk[i]));
      cc_phase u_ack (.clk(blk_clk[i]), .rst_n(rst_n), .en(1'b1), .q(ack[i]));
      if (i > 0) begin : g_join
        cc_empty u_empty (.req(req[i]), .ack(ack[i]), .x(empty[i]));
      end else begin : g_first
        assign empty[i] = 1'b1;
      end
    end
  endgenerate

  // Resets to 0, so mem_req starts at 1: outstanding
  cc_phase u_mem_req (.clk(d_clk), .rst_n(rst_n), .en(mem_sel), .q(mem_req_n));
  assign mem_req = ~mem_req_n;
  cc_ff u_tim_req (.clk(d_clk), .rst_n(rst_n), .d(tim_sel), .q(tim_req));

  wire _unused = &{empty[0], 1'b0};
endmodule

// Tapped delay line
module click_delay #(
    parameter T0 = 8, parameter T1 = 14, parameter T2 = 20, parameter T3 = 28
) (
    input  wire       a,
    input  wire [1:0] sel,
    output wire       x
);
  wire [T3:0] t;
  assign t[0] = a;
  genvar i;
  generate
    for (i = 0; i < T3; i = i + 1) begin : g_dly
      cc_dly u (.a(t[i]), .x(t[i+1]));
    end
  endgenerate
  cc_mux4 u_tap (.a({t[T3], t[T2], t[T1], t[T0]}), .s(sel), .x(x));
endmodule
