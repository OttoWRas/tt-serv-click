// The self-test on the final netlist with post-layout delays.
// plusargs: +dly=0..3  +n=outputs to check: 9 is the first stage, 36 is all
`timescale 1ns / 1ps
module tb_sdf;
  reg [7:0] ui, expected[0:63];
  wire [7:0] uio_in, uo, uio_out, uio_oe;
  reg clk = 0, rst_n = 0;
  integer dly = 3, n = 9, i;
  wire miso_f, miso_r;

  tt_um_serv_click dut (.ui_in(ui), .uo_out(uo), .uio_in(uio_in), .uio_out(uio_out),
                        .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  spi_model #(.Init("build/sw/test.hex")) flash (
      .cs_n(uio_out[0]), .sck(uio_out[3]), .mosi(uio_out[1]), .miso(miso_f));
  spi_model #(.Writable(1)) ram (
      .cs_n(uio_out[6]), .sck(uio_out[3]), .mosi(uio_out[1]), .miso(miso_r));
  assign uio_in = {5'd0, uio_out[0] ? miso_r : miso_f, 2'd0};
  always #10 clk = ~clk;

  initial begin
    $sdf_annotate(`SDF, dut);
    if (!$value$plusargs("dly=%d", dly)) dly = 3;
    if (!$value$plusargs("n=%d", n)) n = 9;
    $readmemh("build/sw/expected.hex", expected);
    ui = dly;
    #205 rst_n = 1;
    #50 ui = 8'h5a;
    for (i = 0; i < n; i = i + 1) begin
      @(uo) #5;  // let all eight pins settle
      if (uo !== expected[i]) begin
        $display("FAIL output %0d: %h, expected %h", i, uo, expected[i]);
        $finish;
      end
    end
    $display("PASS %0d outputs, %0.0f us", n, $realtime / 1000);
    $finish;
  end
  initial begin #12000000 $display("FAIL timeout after %0d outputs", i); $finish; end
endmodule
