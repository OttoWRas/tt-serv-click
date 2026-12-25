/*
 * Timer: counts every eighth cycle of the clk pin. Nothing else uses clk.
 *
 * A ripple counter: every flip-flop divides the one before it by two. The CPU
 * must not look at it while it changes, so reading is a handshake:
 *
 *   clk cycle        0       2       4       6       8
 *   count         changes                         changes
 *   request             sampled         sampled
 *   acknowledge                 given
 *
 * That leaves the count four cycles to settle, the synchroniser two to make up
 * its mind, and the CPU four to copy the count. A read takes up to 12 cycles.
 * Without clk it never ends, but only a read of the timer needs clk.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module click_timer #(
    parameter N = 24
) (
    input  wire         rst_n,
    input  wire         clk,
    input  wire         req,    // 2-phase, like all channels
    output wire         ack,
    output wire [N-1:0] count
);
  // q[2:0] divide by eight. A flip-flop toggles when the one before it falls.
  wire [N+2:0] q, qn;
  genvar i;
  generate
    for (i = 0; i < N + 3; i = i + 1) begin : g_div
      if (i == 0) begin : g_first
        cc_div u_div (.clk(clk), .rst_n(rst_n), .q(q[0]), .qn(qn[0]));
      end else begin : g_next
        cc_div u_div (.clk(qn[i-1]), .rst_n(rst_n), .q(q[i]), .qn(qn[i]));
      end
    end
  endgenerate
  assign count = q[N+2:3];

  wire seen;
  cc_ff u_seen (.clk(q[1]), .rst_n(rst_n), .d(req), .q(seen));
  cc_ff u_ack (.clk(q[2]), .rst_n(rst_n), .d(seen), .q(ack));

  wire _unused = &{q[0], qn[N+2], 1'b0};
endmodule
