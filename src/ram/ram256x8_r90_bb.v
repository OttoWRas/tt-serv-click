(* blackbox *) module ram256x8_r90 (
  input A_CLK, A_MEN, A_WEN, A_REN, input [7:0] A_ADDR, A_DIN, output [7:0] A_DOUT,
  input A_LO, A_HI);  // all pins that are always 0, all that are always 1
endmodule
