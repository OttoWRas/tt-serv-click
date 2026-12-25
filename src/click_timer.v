/*
 * Timer: counts every eighth cycle of the clk pin. Nothing else uses clk.
 *
 * The CPU must not look at the count while it changes. So it is shared: a tick
 * that wants to change it and the CPU that wants to read it both ask a mutex.
 *
 *   clk -> divide by 8 --> tick waiting? --> +-------+ --> count one up --+
 *                              ^             | mutex |                    |
 *                              |      CPU -> +-------+ --> CPU may read   |
 *                              +------------ tick done -------------------+
 *
 * The CPU holds the count for two steps, much less than the time between ticks,
 * so a tick can come late but is never lost. The CPU waits for one tick at
 * most, which takes about a nanosecond, or a few if both ask at the same moment.
 * If clk does not run there are no ticks: the CPU always gets the count at once,
 * and it stands still.
 *
 * A ripple counter: every flip-flop divides the one before it by two. The last
 * one settles while the grant travels through the matched delay of the CPU.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module click_timer #(
    parameter N = 24
) (
    input  wire         rst_n,
    input  wire         clk,
    input  wire         req,   // a level: 1 while the CPU wants the count to stay
    output wire         gnt,
    output wire [N-1:0] count
);
  // Every change of q[3] is a tick. count[0] follows it when the mutex agrees.
  // The others toggle when the one before them falls.
  wire tick, go;
  wire [N+3:0] q, qn, ck;
  assign ck = {qn[N+2:4], go, qn[2:0], clk};
  genvar i;
  generate
    for (i = 0; i < N + 4; i = i + 1) begin : g_div
      cc_div u_div (.clk(ck[i]), .rst_n(rst_n), .q(q[i]), .qn(qn[i]));
    end
  endgenerate
  assign count = q[N+3:4];

  cc_full u_tick (.req(q[3]), .ack(count[0]), .x(tick));
  cc_mutex u_mutex (.r1(req), .r2(tick), .g1(gnt), .g2(go));

  wire _unused = &{q[2:0], qn[3], qn[N+3], 1'b0};
endmodule
