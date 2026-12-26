// The SRAM in its wrapper, for simulation of the netlist: IHP's own model, with
// random contents and a random output at the start. RAM_ACCESS is the access time
// in ns. IHP does not say how long the old output stays after a clock edge. By
// default it stays until the new one comes. +ramhold=T puts noise there from T ns on.
// Needs the folder of IHP's SRAM models as include folder (iverilog -I).
`timescale 1ns / 1ps
`define FUNCTIONAL
`define SYNTHESIS  // skips a check at time 0, before the tie cell has driven A_DLY
`include "RM_IHPSG13_1P_core_behavioral_bm_bist.v"
`include "RM_IHPSG13_1P_256x8_c3_bm_bist.v"
`undef FUNCTIONAL
`undef SYNTHESIS

module ram256x8_r90 (
    input A_CLK, A_MEN, A_WEN, A_REN, A_DLY, A_BIST_CLK, A_BIST_EN, A_BIST_MEN, A_BIST_WEN, A_BIST_REN,
    input [7:0] A_ADDR, A_DIN, A_BM, A_BIST_ADDR, A_BIST_DIN, A_BIST_BM,
    output [7:0] A_DOUT
);
  wire [7:0] q;
  RM_IHPSG13_1P_256x8_c3_bm_bist m (
      .A_CLK(A_CLK), .A_MEN(A_MEN), .A_WEN(A_WEN), .A_REN(A_REN), .A_ADDR(A_ADDR), .A_DIN(A_DIN),
      .A_DLY(A_DLY), .A_DOUT(q), .A_BM(A_BM), .A_BIST_CLK(A_BIST_CLK), .A_BIST_EN(A_BIST_EN),
      .A_BIST_MEN(A_BIST_MEN), .A_BIST_WEN(A_BIST_WEN), .A_BIST_REN(A_BIST_REN),
      .A_BIST_ADDR(A_BIST_ADDR), .A_BIST_DIN(A_BIST_DIN), .A_BIST_BM(A_BIST_BM));

  initial #100 if (A_DLY !== 1'b1 || A_BIST_EN !== 1'b0) $fatal(1, "SRAM: wrong level on A_DLY or A_BIST_EN");

  integer i, seed;
  real hold;
  reg [7:0] out;
  assign A_DOUT = out;
  initial begin
    if (!$value$plusargs("seed=%d", seed)) seed = 1;
    if (!$value$plusargs("ramhold=%f", hold)) hold = -1;
    out = $random(seed);
    m.i_SRAM_1P_behavioral_bm_bist.dr_r = out;
    for (i = 0; i < 256; i = i + 1) m.i_SRAM_1P_behavioral_bm_bist.memory[i] = $random(seed);
  end
  always @(posedge A_CLK)
    if (A_MEN & A_REN) begin
      if (hold >= 0) out <= #(hold) $random(seed);
      #0.01 out <= #(`RAM_ACCESS - 0.01) q;  // by now the model has the new word
    end
endmodule
