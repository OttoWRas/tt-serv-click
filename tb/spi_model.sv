// SPI flash or RAM on four data pins, SPI mode 0. Stops on anything that the
// W25Q128JV or APS6404L datasheet does not allow and on both sides driving the
// data pins at once. Data is wrong, not just late, until the moment the
// datasheet promises it. Both start with one-pin commands; "fast" is the
// flash's continuous read mode (no command) or the RAM's QPI mode (commands on
// four pins). It outlives a reset of the chip. +left starts in that mode.
`timescale 1ns / 1ps
module spi_model #(parameter int Bytes = 65536, parameter Init = "", parameter bit Ram = 0,
                   parameter real Valid = 6, parameter real Deselect = 10, parameter real Period = 7.5)
    (input logic cs_n, input logic sck, input logic [3:0] d, input logic host_oe, input logic relax,
     output logic [3:0] q, output logic q_oe);
  logic [7:0] mem[Bytes];
  logic [7:0] cmd;
  logic [23:0] a;
  logic [3:0] hi, next;
  logic fast;
  // p: place in a transfer. 0 command, 8 address, 14 mode bits or wait, 20 read data
  int n, p, k;
  realtime t_high, t_low, t_rise, t_fall, t_data;
  task automatic fail(input string what);
    if (!relax) $fatal(1, "%s: %s", Ram ? "RAM" : "flash", what);
  endtask
  initial begin
    foreach (mem[i]) mem[i] = 8'($urandom);
    if (Init != "") $readmemh(Init, mem);
    fast = $test$plusargs("left");
    n = 0; p = 0; q = 0; q_oe = 0; t_high = 0; t_low = 0; t_rise = 0; t_fall = 0; t_data = 0;
  end
  always @(d) begin
    if (cs_n === 1'b0 && n > 0 && host_oe && $realtime - t_rise < 2) fail("data hold time");
    t_data = $realtime;
  end
  always @(posedge cs_n) begin
    if (n > 0 && $realtime - t_rise < 3) fail("select hold time");
    if (Ram && n > 0 && $realtime - t_low > 4000) fail("selected for more than 4 us");
    // Two clocks are no command yet. Mode commands count when they end in time.
    if (n > 0 && p < 8 && !(Ram && n == 2)) fail("command too short");
    if (Ram && p == 8 && cmd == 8'h35) fast = 1;
    else if (Ram && p == 8 && cmd == 8'hF5) fast = 0;
    else if (Ram && p >= 8 && cmd != 8'hEB && cmd != 8'h38) fail("mode command too long");
    n = 0; t_high = $realtime;
    q_oe <= #7 1'b0;
  end
  always @(negedge cs_n) begin
    t_low = $realtime;
    p = 0;
    if (!Ram && fast) begin p = 8; cmd = 8'hEB; end
    if (t_high > 0 && t_low - t_high < Deselect) fail($sformatf("deselected for only %0.1f ns", t_low - t_high));
  end
  always @(posedge sck) if (cs_n === 1'b0) begin
    if (n == 0 && $realtime - t_low < 3) fail("select setup time");
    if (n > 0 && ($realtime - t_rise < Period || $realtime - t_fall < 0.45 * Period)) fail("SCK too fast");
    if (host_oe && $realtime - t_data < 2) fail("data setup time");
    t_rise = $realtime;
    if (p < 8) begin
      if (!host_oe) fail("command not driven");
      if (Ram && fast) begin
        cmd = {cmd[3:0], d};
        p = p + 3;
      end else begin
        if (!Ram && d[3:2] !== 2'b11) fail("SD2 or SD3 low during a command");  // WP, hold
        cmd = {cmd[6:0], d[0]};
      end
      if (p == 7)
        if (!(cmd === 8'hEB || (Ram ? cmd === 8'h38 || cmd === (fast ? 8'hF5 : 8'h35) : cmd === 8'hFF)))
          fail($sformatf("bad command %h", cmd));
    end else if (cmd == 8'hFF) fail("clocks after command FF");
    else if (p < 14) begin
      if (!host_oe) fail("address not driven");
      a = {a[19:0], d};
    end else if (cmd == 8'hEB) begin
      if (!Ram && p < 16 && !host_oe) fail("mode bits not driven");
      if (!Ram && p == 14) fast = d[1:0] === 2'b10;
      if (p >= (Ram ? 14 : 16) && host_oe) fail("data pins driven during a read");
    end else begin
      if (!host_oe) fail("write data not driven");
      k = p - 14;
      if (k % 2 == 0) hi = d;
      else mem[(a + 24'(k / 2)) % Bytes] = {hi, d};
    end
    n = n + 1;
    p = p + 1;
  end
  always @(negedge sck) if (cs_n === 1'b0) begin
    if (n > 0 && $realtime - t_rise < 0.45 * Period) fail("SCK high for too short");
    t_fall = $realtime;
    if (p >= 20 && cmd == 8'hEB) begin
      k = p - 20;
      next = (k % 2 == 0) ? mem[(a + 24'(k / 2)) % Bytes][7:4] : mem[(a + 24'(k / 2)) % Bytes][3:0];
      q_oe <= #1.5 1'b1;
      q <= #1.5 ~next;
      q <= #(Valid) next;
    end
  end
  always @(posedge (q_oe & host_oe)) #1 if (q_oe & host_oe) fail("both sides drive the data pins");
endmodule

// The Pmod: flash and two RAMs on the chip's uio pins, seen through pins that
// take time. plusargs, in ns: +out +in  each way through a pin (default 4)
//                             +skew     more for the data coming in (1)
//                             +ring     SCK rings: a false edge, 0.6 ns long,
//                                       this long after every real one (off)
//                             +left     memories start in the modes that an earlier
//                                       run left them in
module qspi_pmod #(parameter Init = "")
    (input logic [7:0] uio_out, input logic [7:0] uio_oe, output logic [7:0] uio_in);
  real t_out, t_in, skew, ring;
  logic [7:0] o, e, i;
  logic relax = 0;  // set by a testbench that resets the chip in the middle of a transfer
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
  wire [3:0] qf, qa, qb;
  wire f_oe, a_oe, b_oe;
  wire host_oe = e[1];
  wire sck = o[3] & e[3];
  // Undriven select pins are pulled high on the board
  spi_model #(.Init(Init)) flash (.cs_n(o[0] | ~e[0]), .sck(sck), .d(d), .host_oe(host_oe), .relax(relax), .q(qf), .q_oe(f_oe));
  spi_model #(.Ram(1), .Valid(5.5), .Deselect(18), .Period(9.17)) ram_a (
      .cs_n(o[6] | ~e[6]), .sck(sck), .d(d), .host_oe(host_oe), .relax(relax), .q(qa), .q_oe(a_oe));
  spi_model #(.Ram(1), .Valid(5.5), .Deselect(18), .Period(9.17)) ram_b (
      .cs_n(o[7] | ~e[7]), .sck(sck), .d(d), .host_oe(host_oe), .relax(relax), .q(qb), .q_oe(b_oe));
  // Nothing is known about pins that nobody drives
  wire [3:0] pins = host_oe ? d : f_oe ? qf : a_oe ? qa : b_oe ? qb : 4'bxxxx;
  always @(pins) {i[5:4], i[2:1]} <= #(t_in + skew) pins;
  always @(sck) begin
    i[3] <= #(t_in) sck;
    if (ring > 0) begin
      i[3] <= #(t_in + ring) ~sck;
      i[3] <= #(t_in + ring + 0.6) sck;
    end
  end
  assign uio_in = i;
  wire clash = (f_oe & a_oe) | (f_oe & b_oe) | (a_oe & b_oe);
  always @(posedge clash) $fatal(1, "two memories drive the data pins");
endmodule
