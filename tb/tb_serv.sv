// Runs the self-test program on the whole chip (make sim).
// plusargs: +dly=0..3  +vcd
`timescale 1ns / 1ps
module tb_serv;
  logic [7:0] ui, uio_in, uo, uio_out, uio_oe;
  logic clk = 0, rst_n = 0;
  int dly = 3, errors = 0, seen = 0, steps = 0;
  logic miso_f, miso_r;
  logic [7:0] expected[64];

  tt_um_serv_click dut (.ui_in(ui), .uo_out(uo), .uio_in(uio_in), .uio_out(uio_out),
                        .uio_oe(uio_oe), .ena(1'b1), .clk(clk), .rst_n(rst_n));

  always #10 clk = ~clk;  // 50 MHz, for the SPI side only
  spi_model #(.Init("build/sw/test.hex")) flash (.cs_n(uio_out[0]), .sck(uio_out[3]), .mosi(uio_out[1]), .miso(miso_f));
  spi_model #(.Writable(1)) ram (.cs_n(uio_out[6]), .sck(uio_out[3]), .mosi(uio_out[1]), .miso(miso_r));
  assign uio_in = {5'd0, uio_out[0] ? miso_r : miso_f, 2'd0};

`ifndef GL
  always @(posedge dut.u_cpu.ck[0]) steps++;
`endif

  always @(uo) if (rst_n && seen < 36) begin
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
    ui = {6'd0, 2'(dly)};
    #205 rst_n = 1;
    #50 ui = 8'h5a;
    wait (seen == 36);
    #1000;
    if (errors != 0) $fatal(1, "FAIL");
    $display("PASS dly=%0d  %0.0f us, %0d steps", dly, $realtime / 1000, steps);
    $finish;
  end
  initial begin #60ms $fatal(1, "FAIL timeout dly=%0d after %0d outputs", dly, seen); end
endmodule
