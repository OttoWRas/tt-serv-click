// SPI flash or RAM: commands 03 (read) and 02 (write), mode 0.
`timescale 1ns / 1ps
module spi_model #(parameter int Bytes = 65536, parameter string Init = "", parameter bit Writable = 0)
    (input logic cs_n, input logic sck, input logic mosi, output logic miso);
  logic [7:0] mem[Bytes];
  logic [31:0] head;
  int n;
  logic [7:0] rx;
  initial begin
    foreach (mem[i]) mem[i] = 8'($urandom);
    if (Init != "") $readmemh(Init, mem);
    miso = 0;
  end
  wire [23:0] at = head[23:0] + 24'((n - 32) / 8);
  always @(posedge cs_n) n = 0;
  always @(posedge sck) if (!cs_n) begin
    if (n < 32) head = {head[30:0], mosi};
    else begin
      rx = {rx[6:0], mosi};
      if (n % 8 == 7 && head[31:24] == 8'h02) begin
        if (!Writable) $fatal(1, "write to flash");
        mem[(head[23:0] + 24'((n - 32) / 8)) % Bytes] = rx;
      end
    end
    n = n + 1;
    if (n == 32 && head[31:24] != 8'h03 && head[31:24] != 8'h02) $fatal(1, "bad SPI command %h", head[31:24]);
  end
  // Output valid 8 ns after SCK falls
  always @(negedge sck) if (!cs_n && n >= 32) miso <= #8 mem[at % Bytes][7 - (n % 8)];
endmodule
