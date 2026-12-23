/*
 * 32-bit memory port on 1-bit SPI, for the Tiny Tapeout QSPI Pmod (flash and
 * PSRAM). Runs on the external clock; SCK is half of it.
 *
 * Every edge on req is a request. Address and data must stay stable until the
 * edge on done that answers it; rdata is stable from then until the next
 * request. One extra edge on done after reset starts the CPU.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module spi_mem (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req,
    output reg         done,
    input  wire [24:0] addr,   // bit 24: 0 flash, 1 RAM
    input  wire        we,
    input  wire [ 3:0] sel,
    input  wire [31:0] wdata,
    output wire [31:0] rdata,

    output reg  sck,
    output reg  cs_flash_n,
    output reg  cs_ram_n,
    output wire mosi,
    input  wire miso
);
  localparam BOOT = 2'd0, IDLE = 2'd1, HEAD = 2'd2, DATA = 2'd3;

  reg [ 1:0] state;
  reg [ 1:0] req_s;
  reg        served;
  reg        done_i;  // done, one cycle early
  reg [ 4:0] cnt;    // bits left in this phase, minus 1
  reg [31:0] sr;

  wire _unused = &{addr[1:0], 1'b0};  // sel says which bytes

  // First byte of a write, and how many bits to send
  wire [1:0] lane = sel[0] ? 2'd0 : sel[1] ? 2'd1 : sel[2] ? 2'd2 : 2'd3;
  wire [4:0] wbits = (&sel) ? 5'd31 : (sel[1:0] == 2'b11 || sel[3:2] == 2'b11) ? 5'd15 : 5'd7;
  reg  [7:0] first;
  always @(*)
    case (lane)
      2'd0: first = wdata[7:0];
      2'd1: first = wdata[15:8];
      2'd2: first = wdata[23:16];
      default: first = wdata[31:24];
    endcase
  wire [7:0] second = lane[1] ? wdata[31:24] : wdata[15:8];

  assign mosi  = sr[31];
  assign rdata = {sr[7:0], sr[15:8], sr[23:16], sr[31:24]};

  always @(posedge clk or negedge rst_n)
    if (!rst_n) begin
      state      <= BOOT;
      req_s      <= 2'b11;  // req is 1 after reset: the start-up edge on
      served     <= 1'b1;   // done answers it, without a transfer
      done       <= 1'b0;
      done_i     <= 1'b0;
      cnt        <= 5'd31;
      sr         <= 32'd0;
      sck        <= 1'b0;
      cs_flash_n <= 1'b1;
      cs_ram_n   <= 1'b1;
    end else begin
      req_s <= {req_s[0], req};
      // done restarts the CPU within a few ns, so rdata must be there first.
      done  <= done_i;
      case (state)
        BOOT: begin
          cnt <= cnt - 5'd1;
          if (cnt == 5'd0) begin
            done_i <= ~done_i;
            state <= IDLE;
          end
        end
        IDLE:
        if (req_s[1] != served) begin
          served     <= req_s[1];
          cs_flash_n <= addr[24];
          cs_ram_n   <= ~addr[24];
          sr         <= {7'b0000001, ~we, addr[23:2], we ? lane : 2'b00};
          cnt        <= 5'd31;
          state      <= HEAD;
        end
        default: begin
          sck <= ~sck;
          // MISO is sampled when SCK falls, a full SCK period after the
          // memory was told to change it: room for the slow pads.
          if (sck) begin
            cnt <= cnt - 5'd1;
            sr  <= {sr[30:0], miso};
            if (cnt == 5'd0) begin
              if (state == HEAD) begin
                state <= DATA;
                cnt   <= we ? wbits : 5'd31;
                if (we) sr <= {first, second, wdata[23:16], wdata[31:24]};
              end else begin
                state      <= IDLE;
                cs_flash_n <= 1'b1;
                cs_ram_n   <= 1'b1;
                done_i     <= ~done_i;
              end
            end
          end
        end
      endcase
    end
endmodule
