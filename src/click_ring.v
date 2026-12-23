/*
 * Two-stage phase-decoupled click ring: a self-timed, pausable clock.
 *
 *        +--> A (clocks all user registers) --> matched delay --+
 *        |                                                      v
 *        +------------------- B (control only) <----------------+
 *                                  ^
 *                                  | ext_req / ext_ack (2-phase)
 *
 * One token circulates. It starts in A, so after reset B is ready to fire.
 * If the user logic holds `pause` high, B also needs a token on the external
 * channel before it fires. That is how the ring starts, and how it waits for
 * memory or for the outside world.
 *
 * Rules for the user logic:
 *   - clock everything from clk_o
 *   - pause must depend only on registers clocked by clk_o, and must be 1
 *     in reset
 *   - pause and all register inputs must settle within the matched delay
 *
 * wclk_o pulses once between two clk_o pulses, when everything launched by
 * clk_o has settled. It writes the latch register file. With the external
 * clock selected it is simply the inverted clock.
 *
 * Template: J. Sparso, Introduction to Asynchronous Circuit Design (2020),
 * figures 9.7(a) and 9.11(b).
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module click_ring (
    input  wire       rst_n,
    input  wire [2:0] dly_sel,  // matched delay; change only in reset
    input  wire       pause,
    input  wire       ext_req,  // 2-phase: every edge is one token; low in reset
    output wire       ext_ack,
    output wire       idle,     // paused and waiting for ext_req

    input  wire       ext_clk,  // fallback clock
    input  wire       sel_ext,  // 1: bypass the ring; change only in reset
    output wire       clk_o,
    output wire       wclk_o    // one pulse per step, after the matched delay
);

  wire a_req, a_ack;  // channel A -> B
  wire b_req, b_ack;  // channel B -> A
  wire a_req_dly;
  wire click_a, click_b;

  // Hold time for the latches written by wclk_o: they must have closed before
  // the next clk_o changes their address and data. Without this delay both
  // happen at the same moment, on the ring and on the external clock.
  wire b_req_dly, ext_clk_dly;
  ring_hold u_hold_ring (.a(b_req), .x(b_req_dly));
  ring_hold u_hold_ext (.a(ext_clk), .x(ext_clk_dly));

  // Stage A. Its phase flip-flops hang on clk_o, after the clock tree, so the
  // pulse cannot end before the tree has delivered it.
  ring_click u_ctl_a (
      .in_req (b_req_dly),
      .in_ack (b_ack),
      .out_req(a_req),
      .out_ack(a_ack),
      .gate   (1'b1),
      .click  (click_a)
  );
  ring_clkmux u_clkmux (
      .click  (click_a),
      .ext_clk(ext_clk_dly),
      .sel_ext(sel_ext),
      .clk_o  (clk_o)
  );
  ring_phase #(.INIT(1'b0)) u_a_in (.clk(clk_o), .rst_n(rst_n), .en(1'b1), .q(b_ack));
  ring_phase #(.INIT(1'b1)) u_a_out (.clk(clk_o), .rst_n(rst_n), .en(1'b1), .q(a_req));

  // Matched delay
  ring_delay_line u_delay (.a(a_req), .sel(dly_sel), .x(a_req_dly));

  // Stage B, joined with the external channel while pause is high.
  wire ext_full = ext_req ^ ext_ack;
  wire gate_b = ~pause | ext_full;

  ring_click u_ctl_b (
      .in_req (a_req_dly),
      .in_ack (a_ack),
      .out_req(b_req),
      .out_ack(b_ack),
      .gate   (gate_b),
      .click  (click_b)
  );
  // As in stage A, the phase flip-flops hang on the far end of the tree.
  ring_wclkmux u_wclkmux (
      .click  (click_b),
      .ext_clk(ext_clk),
      .sel_ext(sel_ext),
      .clk_o  (wclk_o)
  );
  ring_phase #(.INIT(1'b0)) u_b_in (.clk(wclk_o), .rst_n(rst_n), .en(1'b1), .q(a_ack));
  ring_phase #(.INIT(1'b0)) u_b_out (.clk(wclk_o), .rst_n(rst_n), .en(1'b1), .q(b_req));
  // Acknowledge the external token only if it was consumed.
  ring_phase #(.INIT(1'b0)) u_b_ext (.clk(wclk_o), .rst_n(rst_n), .en(pause), .q(ext_ack));

  assign idle = (a_req_dly ^ a_ack) & pause & ~ext_full;

endmodule

module ring_hold (
    input  wire a,
    output wire x
);
  wire [1:0] d;
  ring_dly u0 (.a(a), .x(d[0]));
  ring_dly u1 (.a(d[0]), .x(d[1]));
  ring_dly u2 (.a(d[1]), .x(x));
endmodule

// Tapped delay line: 2, 4, 6, 8, 12, 16, 24 or 32 cells.
module ring_delay_line (
    input  wire       a,
    input  wire [2:0] sel,
    output wire       x
);
  wire [32:0] d;
  assign d[0] = a;
  genvar i;
  generate
    for (i = 0; i < 32; i = i + 1) begin : g_dly
      ring_dly u (.a(d[i]), .x(d[i+1]));
    end
  endgenerate

  wire m0, m1, m2, m3, n0, n1;
  ring_mux2 u_m0 (.a0(d[2]), .a1(d[4]), .s(sel[0]), .x(m0));
  ring_mux2 u_m1 (.a0(d[6]), .a1(d[8]), .s(sel[0]), .x(m1));
  ring_mux2 u_m2 (.a0(d[12]), .a1(d[16]), .s(sel[0]), .x(m2));
  ring_mux2 u_m3 (.a0(d[24]), .a1(d[32]), .s(sel[0]), .x(m3));
  ring_mux2 u_n0 (.a0(m0), .a1(m1), .s(sel[1]), .x(n0));
  ring_mux2 u_n1 (.a0(m2), .a1(m3), .s(sel[1]), .x(n1));
  ring_mux2 u_x (.a0(n0), .a1(n1), .s(sel[2]), .x(x));
endmodule
