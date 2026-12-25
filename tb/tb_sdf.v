// The self-test on the final netlist with post-layout delays.
// plusargs: those of qspi_pmod in spi_model.sv, and +dly=0..3  +n=outputs to check: 9 is the first stage, 46 is all
//           +clk=clock period in ns, only for the timer; 0 is no clock
`timescale 1ns / 1ps
module tb_sdf;
  reg [7:0] ui, expected[0:63];
  wire [7:0] uio_in, uo, uio_out, uio_oe;
  reg rst_n = 1, clk = 0;
  integer dly = 3, n = 9, i;

  tt_um_serv_click dut (.ui_in(ui), .uo_out(uo), .uio_in(uio_in), .uio_out(uio_out),
                        .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));
  real period = 20;
  initial begin
    if (!$value$plusargs("clk=%f", period)) period = 20;
    if (period > 0) forever #(period / 2) clk = ~clk;
  end

  qspi_pmod #(.Init("build/sw/test.hex")) pmod (.uio_out(uio_out), .uio_oe(uio_oe), .uio_in(uio_in));

  initial begin
    $sdf_annotate(`SDF, dut);
    if (!$value$plusargs("dly=%d", dly)) dly = 3;
    if (!$value$plusargs("n=%d", n)) n = 9;
    $readmemh("build/sw/expected.hex", expected);
    if (period == 0) expected[45] = 8'he0;  // the timer stands still
    ui = dly;
    #5 rst_n = 0;  // without a clock, reset needs a real edge
    #200 rst_n = 1;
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
