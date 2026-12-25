// Runs the self-test program on the whole chip (make sim).
// plusargs: +dly=0..3  +vcd, and those of qspi_pmod in spi_model.sv
//           +clk=T     clock period in ns, only for the timer; 0 is no clock
//           +again=N   first reset the chip N times at random moments; the
//                      memories are not reset and stay in the mode they are in
`timescale 1ns / 1ps
module tb_serv;
  logic [7:0] ui, uio_in, uo, uio_out, uio_oe;
  logic rst_n = 1, clk = 0;
  int dly = 3, errors = 0, seen = 0, steps = 0, again = 0;
  logic [7:0] expected[64];

  tt_um_serv_click dut (.ui_in(ui), .uo_out(uo), .uio_in(uio_in), .uio_out(uio_out),
                        .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  real period = 20;
  initial begin
    void'($value$plusargs("clk=%f", period));
    if (period > 0) forever #(period / 2) clk = ~clk;
  end

  qspi_pmod #(.Init("build/sw/test.hex")) pmod (.uio_out(uio_out), .uio_oe(uio_oe), .uio_in(uio_in));

`ifndef GL
  always @(posedge dut.u_cpu.ck[0]) steps++;
`endif

  always @(uo) if (rst_n && seen < 46) begin
    if (uo !== expected[seen]) begin
      errors++; $display("output %0d: %h, expected %h", seen, uo, expected[seen]);
      if (errors > 3) $fatal(1, "FAIL dly=%0d", dly);
    end
    seen++;
  end

  initial begin
    void'($value$plusargs("dly=%d", dly));
    if ($test$plusargs("vcd")) begin $dumpfile("build/tb_serv/tb_serv.vcd"); $dumpvars; end
    $readmemh("build/sw/expected.hex", expected);
    if (period == 0) expected[45] = 8'he0;  // the timer stands still
    ui = {6'd0, 2'(dly)};
    #5 rst_n = 0;  // without a clock, reset needs a real edge
    #200 rst_n = 1;
    #50 ui = 8'h5a;
    void'($value$plusargs("again=%d", again));
    repeat (again) begin
      #($urandom_range(20000) * 1ns);
      pmod.relax = 1;
      rst_n = 0; ui = {6'd0, 2'(dly)};
      #100 rst_n = 1; seen = 0;
      pmod.relax = 0;
      #50 ui = 8'h5a;
    end
    wait (seen == 46);
    #1000;
    if (errors != 0) $fatal(1, "FAIL");
    $display("PASS dly=%0d  %0.0f us, %0d steps", dly, $realtime / 1000, steps);
    $finish;
  end
  initial begin #20ms $fatal(1, "FAIL timeout dly=%0d after %0d outputs", dly, seen); end
endmodule
