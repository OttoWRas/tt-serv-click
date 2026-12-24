// SPI flash or RAM in 4-bit mode: commands EB (read) and 38 (write), mode 0.
// Stops on anything the W25Q128JV or APS6404L datasheet does not allow and on
// both sides driving the data pins at once.
`timescale 1ns / 1ps
module spi_model #(parameter int Bytes = 65536, parameter Init = "", parameter bit Writable = 0)
    (input logic cs_n, input logic sck, input logic [3:0] d, input logic host_oe,
     output logic [3:0] q, output logic q_oe);
  logic [7:0] mem[Bytes];
  logic [7:0] cmd;
  logic [23:0] a;
  logic [3:0] hi;
  int n, k;
  realtime t_high, t_low;
  initial begin
    foreach (mem[i]) mem[i] = 8'($urandom);
    if (Init != "") $readmemh(Init, mem);
    n = 0; q = 0; q_oe = 0; t_high = 0; t_low = 0;
  end
  // Outputs go off at most 7 ns after deselect
  always @(posedge cs_n) begin
    if (Writable && n > 0 && $realtime - t_low > 4000) $fatal(1, "RAM selected for more than 4 us");
    n = 0; t_high = $realtime;
    q_oe <= #7 1'b0;
  end
  always @(negedge cs_n) begin
    t_low = $realtime;
    if (t_high > 0 && t_low - t_high < 18) $fatal(1, "deselected for only %0.1f ns", t_low - t_high);
  end
  always @(posedge sck) if (cs_n === 1'b0) begin
    if (n < 8) begin
      if (!host_oe || d[3:2] !== 2'b11) $fatal(1, "SD2 or SD3 low during a command");
      cmd = {cmd[6:0], d[0]};
      if (n == 7 && cmd !== 8'hEB && cmd !== 8'h38) $fatal(1, "bad SPI command %h", cmd);
      if (n == 7 && cmd === 8'h38 && !Writable) $fatal(1, "write to flash");
    end else if (n < 14) begin
      if (!host_oe) $fatal(1, "address not driven");
      a = {a[19:0], d};
    end else if (cmd == 8'hEB) begin
      if (n < 16 && (!host_oe || d !== 4'hF)) $fatal(1, "bad mode bits");
      if (n >= 16 && host_oe) $fatal(1, "data pins driven during a read");
    end else begin
      if (!host_oe) $fatal(1, "write data not driven");
      k = n - 14;
      if (k % 2 == 0) hi = d;
      else mem[(a + 24'(k / 2)) % Bytes] = {hi, d};
    end
    n = n + 1;
  end
  // Output valid 8 ns after SCK falls, from clock 20 on
  always @(negedge sck) if (cs_n === 1'b0 && n >= 20 && cmd == 8'hEB) begin
    k = n - 20;
    q_oe <= #2 1'b1;
    q <= #8 (k % 2 == 0) ? mem[(a + 24'(k / 2)) % Bytes][7:4] : mem[(a + 24'(k / 2)) % Bytes][3:0];
  end
  always @(posedge (q_oe & host_oe)) #1 if (q_oe & host_oe) $fatal(1, "both sides drive the data pins");
endmodule

// The Pmod: flash and one RAM on the chip's uio pins
module qspi_pmod #(parameter Init = "")
    (input logic [7:0] uio_out, input logic [7:0] uio_oe, output logic [7:0] uio_in);
  wire [3:0] d = {uio_out[5:4], uio_out[2:1]};
  wire [3:0] qf, qr;
  wire f_oe, r_oe;
  wire host_oe = uio_oe[1];
  // Undriven select pins are pulled high on the board
  spi_model #(.Init(Init)) flash (.cs_n(uio_out[0] | ~uio_oe[0]), .sck(uio_out[3]), .d(d), .host_oe(host_oe), .q(qf), .q_oe(f_oe));
  spi_model #(.Writable(1)) ram (.cs_n(uio_out[6] | ~uio_oe[6]), .sck(uio_out[3]), .d(d), .host_oe(host_oe), .q(qr), .q_oe(r_oe));
  // Nothing is known about pins that nobody drives
  wire [3:0] pins = host_oe ? d : f_oe ? qf : r_oe ? qr : 4'bxxxx;
  assign uio_in = {2'b00, pins[3:2], 1'b0, pins[1:0], 1'b0};
  always @(posedge (f_oe & r_oe)) $fatal(1, "flash and RAM both drive");
endmodule
