/*
 * Hand-placed cells of the asynchronous control path and the register file.
 *
 * Every gate whose delay or glitch behaviour matters is instantiated by hand.
 * With SIM_DELAYS defined the modules become plain Verilog with rough
 * typical-corner delays. This is the only PDK-specific file.
 * SPDX-License-Identifier: Apache-2.0
 */
// The power pins of the cells are connected during layout, not here.
/* verilator lint_off PINMISSING */
`default_nettype none
`timescale 1ns / 1ps

// One delay unit, about 0.37 ns typical
module cc_dly (input wire a, output wire x);
`ifdef SIM_DELAYS
  assign #0.37 x = a;
`else
  (* keep *) sg13cmos5l_dlygate4sd3_1 u_dly (.A(a), .X(x));
`endif
endmodule

module cc_mux4 (input wire [3:0] a, input wire [1:0] s, output wire x);
`ifdef SIM_DELAYS
  assign #0.20 x = a[s];
`else
  (* keep *) sg13cmos5l_mux4_1 u_mux (
      .A0(a[0]), .A1(a[1]), .A2(a[2]), .A3(a[3]), .S0(s[0]), .S1(s[1]), .X(x));
`endif
endmodule

// 1 while a channel holds a token (req and ack differ)
module cc_full (input wire req, input wire ack, output wire x);
`ifdef SIM_DELAYS
  assign #0.10 x = req ^ ack;
`else
  (* keep *) sg13cmos5l_xor2_1 u_full (.A(req), .B(ack), .X(x));
`endif
endmodule

module cc_empty (input wire req, input wire ack, output wire x);
`ifdef SIM_DELAYS
  assign #0.10 x = ~(req ^ ack);
`else
  (* keep *) sg13cmos5l_xnor2_1 u_empty (.A(req), .B(ack), .Y(x));
`endif
endmodule

module cc_and3 (input wire a, input wire b, input wire c, output wire x);
`ifdef SIM_DELAYS
  assign #0.12 x = a & b & c;
`else
  (* keep *) sg13cmos5l_and3_1 u_and (.A(a), .B(b), .C(c), .X(x));
`endif
endmodule

module cc_and4 (input wire a, input wire b, input wire c, input wire d, output wire x);
`ifdef SIM_DELAYS
  assign #0.12 x = a & b & c & d;
`else
  (* keep *) sg13cmos5l_and4_1 u_and (.A(a), .B(b), .C(c), .D(d), .X(x));
`endif
endmodule

module cc_or2 (input wire a, input wire b, output wire x);
`ifdef SIM_DELAYS
  assign #0.10 x = a | b;
`else
  (* keep *) sg13cmos5l_or2_1 u_or (.A(a), .B(b), .X(x));
`endif
endmodule

// a or not b
module cc_orn (input wire a, input wire b_n, output wire x);
`ifdef SIM_DELAYS
  assign #0.10 x = a | ~b_n;
`else
  (* keep *) sg13cmos5l_nand2b_1 u_orn (.A_N(a), .B(b_n), .Y(x));
`endif
endmodule

// Root of a local clock. A separate cell, so constraints can find it by name.
module cc_clkroot (input wire a, output wire x);
`ifdef SIM_DELAYS
  assign #0.08 x = a;
`else
  (* keep *) sg13cmos5l_buf_4 u_root (.A(a), .X(x));
`endif
endmodule

// Phase flip-flop: toggles if en is high
module cc_phase (input wire clk, input wire rst_n, input wire en, output wire q);
  wire next = q ^ en;
`ifdef SIM_DELAYS
  reg r;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) r <= 1'b0;
    else r <= next;
  assign #0.17 q = r;
`else
  (* keep *) sg13cmos5l_dfrbpq_1 u_ff (.CLK(clk), .RESET_B(rst_n), .D(next), .Q(q));
`endif
endmodule

// Mutual exclusion: grants g1 or g2, never both, to whoever asks first. After
// a near-tie the latch may hang halfway for a while. A NOR with its inputs tied
// together only switches far below that level, so until then neither is granted.
module cc_mutex (input wire r1, input wire r2, output wire g1, output wire g2);
  wire n1, n2;
`ifdef SIM_DELAYS
  assign #0.04 n1 = ~(r1 & n2);
  assign #0.05 n2 = ~(r2 & n1);
  assign #0.12 g1 = ~n1;
  assign #0.12 g2 = ~n2;
`else
  (* keep *) sg13cmos5l_nand2_1 u_nand1 (.A(r1), .B(n2), .Y(n1));
  (* keep *) sg13cmos5l_nand2_1 u_nand2 (.A(r2), .B(n1), .Y(n2));
  (* keep *) sg13cmos5l_nor3_1 u_nor1 (.A(n1), .B(n1), .C(n1), .Y(g1));
  (* keep *) sg13cmos5l_nor3_1 u_nor2 (.A(n2), .B(n2), .C(n2), .Y(g2));
`endif
endmodule

// Plain flip-flop
module cc_ff (input wire clk, input wire rst_n, input wire d, output wire q);
`ifdef SIM_DELAYS
  reg r;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) r <= 1'b0;
    else r <= d;
  assign #0.17 q = r;
`else
  (* keep *) sg13cmos5l_dfrbpq_1 u_ff (.CLK(clk), .RESET_B(rst_n), .D(d), .Q(q));
`endif
endmodule

// Toggles at every rising edge: divides clk by two
module cc_div (input wire clk, input wire rst_n, output wire q, output wire qn);
`ifdef SIM_DELAYS
  reg r;
  always @(posedge clk or negedge rst_n)
    if (!rst_n) r <= 1'b0;
    else r <= ~r;
  assign #0.17 q = r;
  assign #0.20 qn = ~r;
`else
  (* keep *) sg13cmos5l_dfrbp_1 u_ff (.CLK(clk), .RESET_B(rst_n), .D(qn), .Q(q), .Q_N(qn));
`endif
endmodule

module rf_gate (input wire clk, input wire en, output wire g);
`ifdef SIM_DELAYS
  assign #0.10 g = clk & en;
`else
  (* keep *) sg13cmos5l_and2_1 u_gate (.A(clk), .B(en), .X(g));
`endif
endmodule

// Open while g is high. The resettable latch is the PDK's smallest.
module rf_latch (input wire d, input wire g, input wire rst_n, output wire q);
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

// 256 x 8 SRAM macro, one port. In simulation the contents are random after
// power-up, and so is the output until the access time has passed.
module cc_ram (
    input  wire       clk,
    input  wire       en,
    input  wire       we,
    input  wire [7:0] addr,
    input  wire [7:0] din,
    output wire [7:0] dout
);
`ifdef SIM_DELAYS
  reg [7:0] mem[0:255];
  reg [7:0] q;
  integer i;
  initial begin
    q = 8'($urandom);  // never unknown, as that would spread and stop the ring
    for (i = 0; i < 256; i = i + 1) mem[i] = 8'($urandom);
  end
  always @(posedge clk)
    if (en) begin
      if (we) mem[addr] <= din;
      else begin
        q <= 8'($urandom);
        q <= #3.1 mem[addr];
      end
    end
  assign dout = q;
`else
  // RM_IHPSG13_1P_256x8_c3_bm_bist in a wrapper, see scripts/wrap_ram.py
  (* keep *) ram256x8_r90 u_macro (
      .A_CLK(clk), .A_MEN(en), .A_WEN(we), .A_REN(~we), .A_ADDR(addr), .A_DIN(din), .A_BM(8'hff),
      .A_DLY(1'b1), .A_DOUT(dout),
      .A_BIST_EN(1'b0), .A_BIST_CLK(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0),
      .A_BIST_ADDR(8'd0), .A_BIST_DIN(8'd0), .A_BIST_BM(8'd0));
`endif
endmodule
/* verilator lint_on PINMISSING */
