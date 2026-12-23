/*
 * Cells of the asynchronous control path.
 *
 * Every gate whose delay or glitch behaviour matters is instantiated by hand,
 * so synthesis cannot restructure it. With SIM_DELAYS defined, the same
 * modules become plain Verilog with rough typical-corner delays.
 *
 * To move to another PDK, this is the only file to change.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

// One delay unit, about 0.37 ns typical.
module ring_dly (
    input  wire a,
    output wire x
);
`ifdef SIM_DELAYS
  assign #0.37 x = a;
`else
  (* keep *) sg13cmos5l_dlygate4sd3_1 u_dly (.A(a), .X(x));
`endif
endmodule

module ring_mux2 (
    input  wire a0,
    input  wire a1,
    input  wire s,
    output wire x
);
`ifdef SIM_DELAYS
  assign #0.12 x = s ? a1 : a0;
`else
  (* keep *) sg13cmos5l_mux2_1 u_mux (.A0(a0), .A1(a1), .S(s), .X(x));
`endif
endmodule

// Root of the locally generated clock. Its own module so that the timing
// constraints can find it by name.
module ring_clkmux (
    input  wire click,
    input  wire ext_clk,
    input  wire sel_ext,
    output wire clk_o
);
`ifdef SIM_DELAYS
  assign #0.15 clk_o = sel_ext ? ext_clk : click;
`else
  (* keep *) sg13cmos5l_mux2_2 u_clkroot (.A0(click), .A1(ext_clk), .S(sel_ext), .X(clk_o));
`endif
endmodule

// The same for the write clock, which is the inverted external clock.
module ring_wclkmux (
    input  wire click,
    input  wire ext_clk,
    input  wire sel_ext,
    output wire clk_o
);
`ifdef SIM_DELAYS
  assign #0.15 clk_o = sel_ext ? ~ext_clk : click;
`else
  wire ext_clk_n;
  (* keep *) sg13cmos5l_inv_1 u_inv (.A(ext_clk), .Y(ext_clk_n));
  (* keep *) sg13cmos5l_mux2_2 u_wclkroot (.A0(click), .A1(ext_clk_n), .S(sel_ext), .X(clk_o));
`endif
endmodule

// click = token on the input AND no token on the output AND gate
module ring_click (
    input  wire in_req,
    input  wire in_ack,
    input  wire out_req,
    input  wire out_ack,
    input  wire gate,
    output wire click
);
  wire in_full, out_empty;
`ifdef SIM_DELAYS
  assign #0.10 in_full = in_req ^ in_ack;
  assign #0.10 out_empty = ~(out_req ^ out_ack);
  assign #0.10 click = in_full & out_empty & gate;
`else
  (* keep *) sg13cmos5l_xor2_1 u_full (.A(in_req), .B(in_ack), .X(in_full));
  (* keep *) sg13cmos5l_xnor2_1 u_empty (.A(out_req), .B(out_ack), .Y(out_empty));
  (* keep *) sg13cmos5l_and3_2 u_click (.A(in_full), .B(out_empty), .C(gate), .X(click));
`endif
endmodule

// Glitch-free only if en is stable while clk is high.
module ring_gate (
    input  wire clk,
    input  wire en,
    output wire g
);
`ifdef SIM_DELAYS
  assign #0.10 g = clk & en;
`else
  (* keep *) sg13cmos5l_and2_1 u_gate (.A(clk), .B(en), .X(g));
`endif
endmodule

// Open while g is high.
module ring_latch (
    input  wire d,
    input  wire g,
    input  wire rst_n,
    output wire q
);
`ifdef SIM_DELAYS
  reg r;
  /* verilator lint_off LATCH */
  always @(*)
    if (!rst_n) r = 1'b0;
    else if (g) r = d;
  /* verilator lint_on LATCH */
  assign q = r;
`else
  (* keep *) sg13cmos5l_dlhrq_1 u_latch (.D(d), .GATE(g), .RESET_B(rst_n), .Q(q));
`endif
endmodule

// Phase flip-flop: toggles when en is high. The PDK only has flip-flops that
// reset to 0, so a reset value of 1 is made by inverting the output.
module ring_phase #(
    parameter INIT = 1'b0
) (
    input  wire clk,
    input  wire rst_n,
    input  wire en,
    output wire q
);
  wire state;
  wire next = state ^ en;
`ifdef SIM_DELAYS
  reg r;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) r <= 1'b0;
    else r <= next;
  assign #0.17 state = r;
`else
  (* keep *) sg13cmos5l_dfrbpq_1 u_ff (.CLK(clk), .RESET_B(rst_n), .D(next), .Q(state));
`endif
  assign q = state ^ INIT;
endmodule
