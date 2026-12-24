// SPI flash or RAM in 4-bit mode: commands EB (read) and 38 (write), mode 0.
// Stops on anything the W25Q128JV or APS6404L datasheet does not allow and on
// both sides driving the data pins at once. Data is wrong, not just late, until
// the moment the datasheet promises it.
`timescale 1ns / 1ps
module spi_model #(parameter int Bytes = 65536, parameter Init = "", parameter bit Writable = 0,
                   parameter real Valid = 6, parameter real Deselect = 10, parameter real Period = 7.5)
    (input logic cs_n, input logic sck, input logic [3:0] d, input logic host_oe,
     output logic [3:0] q, output logic q_oe);
  logic [7:0] mem[Bytes];
  logic [7:0] cmd;
  logic [23:0] a;
  logic [3:0] hi, next;
  int n, k;
  realtime t_high, t_low, t_rise, t_fall, t_data;
  initial begin
    foreach (mem[i]) mem[i] = 8'($urandom);
    if (Init != "") $readmemh(Init, mem);
    n = 0; q = 0; q_oe = 0; t_high = 0; t_low = 0; t_rise = 0; t_fall = 0; t_data = 0;
  end
  always @(d) begin
    if (cs_n === 1'b0 && n > 0 && host_oe && $realtime - t_rise < 2) $fatal(1, "data hold time");
    t_data = $realtime;
  end
  always @(posedge cs_n) begin
    if (n > 0 && $realtime - t_rise < 3) $fatal(1, "select hold time");
    if (Writable && n > 0 && $realtime - t_low > 4000) $fatal(1, "RAM selected for more than 4 us");
    n = 0; t_high = $realtime;
    q_oe <= #7 1'b0;
  end
  always @(negedge cs_n) begin
    t_low = $realtime;
    if (t_high > 0 && t_low - t_high < Deselect) $fatal(1, "deselected for only %0.1f ns", t_low - t_high);
  end
  always @(posedge sck) if (cs_n === 1'b0) begin
    if (n == 0 && $realtime - t_low < 3) $fatal(1, "select setup time");
    if (n > 0 && ($realtime - t_rise < Period || $realtime - t_fall < 0.45 * Period)) $fatal(1, "SCK too fast");
    if (host_oe && $realtime - t_data < 2) $fatal(1, "data setup time");
    t_rise = $realtime;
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
  always @(negedge sck) if (cs_n === 1'b0) begin
    if (n > 0 && $realtime - t_rise < 0.45 * Period) $fatal(1, "SCK high for too short");
    t_fall = $realtime;
    if (n >= 20 && cmd == 8'hEB) begin
      k = n - 20;
      next = (k % 2 == 0) ? mem[(a + 24'(k / 2)) % Bytes][7:4] : mem[(a + 24'(k / 2)) % Bytes][3:0];
      q_oe <= #1.5 1'b1;
      q <= #1.5 ~next;
      q <= #(Valid) next;
    end
  end
  always @(posedge (q_oe & host_oe)) #1 if (q_oe & host_oe) $fatal(1, "both sides drive the data pins");
endmodule

// The Pmod: flash and one RAM on the chip's uio pins, seen through pins that
// take time. plusargs, in ns: +out +in  each way through a pin (default 4)
//                             +skew     more for the data coming in (1)
//                             +ring     SCK rings: a false edge, 0.6 ns long,
//                                       this long after every real one (off)
module qspi_pmod #(parameter Init = "")
    (input logic [7:0] uio_out, input logic [7:0] uio_oe, output logic [7:0] uio_in);
  real t_out, t_in, skew, ring;
  logic [7:0] o, e, i;
  initial begin
    if (!$value$plusargs("out=%f", t_out)) t_out = 4;
    if (!$value$plusargs("in=%f", t_in)) t_in = 4;
    if (!$value$plusargs("skew=%f", skew)) skew = 1;
    if (!$value$plusargs("ring=%f", ring)) ring = 0;
    o = 8'h41; e = 0; i = 0;
  end
  always @(uio_out) o <= #(t_out) uio_out;
  always @(uio_oe) e <= #(t_out) uio_oe;
  wire [3:0] d = {o[5:4], o[2:1]};
  wire [3:0] qf, qr;
  wire f_oe, r_oe;
  wire host_oe = e[1];
  wire sck = o[3] & e[3];
  // Undriven select pins are pulled high on the board
  spi_model #(.Init(Init)) flash (.cs_n(o[0] | ~e[0]), .sck(sck), .d(d), .host_oe(host_oe), .q(qf), .q_oe(f_oe));
  spi_model #(.Writable(1), .Valid(5.5), .Deselect(18), .Period(9.17)) ram (
      .cs_n(o[6] | ~e[6]), .sck(sck), .d(d), .host_oe(host_oe), .q(qr), .q_oe(r_oe));
  // Nothing is known about pins that nobody drives
  wire [3:0] pins = host_oe ? d : f_oe ? qf : r_oe ? qr : 4'bxxxx;
  always @(pins) {i[5:4], i[2:1]} <= #(t_in + skew) pins;
  always @(sck) begin
    i[3] <= #(t_in) sck;
    if (ring > 0) begin
      i[3] <= #(t_in + ring) ~sck;
      i[3] <= #(t_in + ring + 0.6) sck;
    end
  end
  assign uio_in = i;
  always @(posedge (f_oe & r_oe)) $fatal(1, "flash and RAM both drive");
endmodule
