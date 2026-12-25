/*
 * 32-bit memory port on 4-bit SPI, for the Tiny Tapeout QSPI Pmod (flash and two
 * PSRAMs), with a pausible clock of its own.
 *
 *   req != served, or busy ---+
 *                             AND --> tick --> registers --> SCK pin
 *   delay line has settled ---+                                 |
 *         ^                                                     |
 *         +---- delay cells <---- SCK, read back from the pin <-+
 *
 * Every tick toggles either sck or, when SCK has to rest, quiet. The next tick
 * comes when that edge has passed the delay line, and an edge on sck has to go
 * out through the pin and back first. So SPI is as fast as the pins allow, and
 * never faster: a bit is sampled two ticks after the memory was told to send
 * it, which leaves the memory twice the delay line plus one way to the pin and
 * back.
 *
 * The clock pauses in IDLE only, where it waits for nothing but req. There is
 * no choice to make, so no arbiter and no metastability (J. Sparso,
 * Introduction to Asynchronous Circuit Design, 2020, section 8.4.5).
 *
 * Every edge on req is a request. Address and data must stay stable until the
 * edge on done that answers it; rdata stays for the CPU's next step. One extra
 * edge on done after reset starts the CPU.
 *
 * Flash stays selected after a read, and the next word is read ahead. If the
 * next request has seq set, that is the word it wants.
 *
 * Commands: EB read, 38 write. The flash is kept in its continuous read mode,
 * where a read starts with the address, and the RAM in its QPI mode, where
 * commands take four pins. Neither mode ends when only this chip is reset, so
 * the set-up after reset first leaves both: F5 and 35 to the RAM, FF and EB to
 * the flash. Both RAMs are selected for theirs. The read that EB starts is the
 * word at address 0, ahead of the CPU. The flash needs its non-volatile QE bit set to answer EB.
 * SPDX-License-Identifier: Apache-2.0
 */
`default_nettype none
`timescale 1ns / 1ps

module spi_mem #(
    parameter N = 17,       // delay cells
    parameter SETTLE = 11   // an echo on SCK shorter than this many is ignored
) (
    input  wire         rst_n,
    input  wire         req,
    output logic        done,
    input  wire  [24:0] addr,       // bit 24: 0 flash, 1 RAM; bit 23: which RAM
    input  wire         seq,        // the word after the previous request
    input  wire         we,
    input  wire  [ 3:0] sel,
    input  wire  [31:0] wdata,
    output wire  [31:0] rdata,

    output logic        sck,
    input  wire         sck_back,   // the SCK pin
    output logic        cs_flash_n,
    output logic [ 1:0] cs_ram_n,
    output wire  [3:0]  sd_o,
    output logic        sd_oe,
    input  wire  [3:0]  sd_i
);
  // ----------------------------------------------------------- Clock
  logic quiet, served, busy;
  wire back, sent, ready, ready_early, pend, busy_dly, go, tick, ck;
  wire [N:0] t;
  cc_full u_back (.req(sck_back), .ack(quiet), .x(back));
  cc_full u_sent (.req(sck), .ack(quiet), .x(sent));
  // In reset the line is held at the wrong value, so the first tick comes a
  // full delay after reset, when the pin has settled too.
  cc_orn u_start (.a(back), .b_n(rst_n), .x(t[0]));
  genvar i;
  generate
    for (i = 0; i < N; i = i + 1) begin : g_dly
      cc_dly u (.a(t[i]), .x(t[i+1]));
    end
  endgenerate
  // Two points of the line must agree. If SCK rings, the edge reaches the end
  // first and starts the tick; the echo behind it is kept out by the other.
  // In SPICE, with the pad and a trace, 10 to 13 cells apart worked best.
  cc_empty u_ready (.req(t[N]), .ack(sent), .x(ready));
  cc_empty u_early (.req(t[N-SETTLE]), .ack(sent), .x(ready_early));
  // served changes only while busy is 1, and busy rises while pend is 1, so go
  // has no glitches. The delay keeps go from cutting a tick short.
  cc_full u_pend (.req(req), .ack(served), .x(pend));
  cc_dly u_busy (.a(busy), .x(busy_dly));
  cc_or2 u_go (.a(pend), .b(busy_dly), .x(go));
  // No input of this gate may be constant: OpenSTA would start at the constant,
  // cut the others as loops, and take every delay in this module as zero.
  cc_and3 u_tick (.a(ready), .b(ready_early), .c(go), .x(tick));
  cc_clkroot u_spi_root (.a(tick), .x(ck));

  // ----------------------------------------------------------- Transfers
  typedef enum logic [2:0] {
    BOOT,   // set-up after reset: start the next command
    IDLE,   // paused; a tick here means that a request has come
    CMD,    // command to the RAM
    HEAD,   // address, and mode bits for the flash; or a set-up command
    WAIT,   // the memory looks up the data
    DATA,   // up to 8 nibbles
    CLOSE,  // the memory must see its select high for a while
    HOLD    // the CPU copies rdata before the next word shifts in
  } state_t;

  state_t state, state_next;
  logic [2:0] cnt, cnt_next;  // SCK periods (CLOSE, HOLD: ticks) left, minus 1
  logic [31:0] sr, sr_next;
  logic demand, demand_next;  // the CPU is waiting for this word
  logic have, have_next;      // sr holds the word read ahead
  logic [1:0] step, step_next;  // of the set-up; 0 again when it is over
  logic pair, pair_next;      // set-up: the address follows this command
  logic sck_next, quiet_next, served_next, done_next;
  logic cs_flash_n_next, sd_oe_next;
  logic [1:0] cs_ram_n_next;

  wire _unused = &{addr[1:0], 1'b0};  // sel says which bytes

  // First byte of a write, and how many nibbles to send
  wire [1:0] lane = sel[0] ? 2'd0 : sel[1] ? 2'd1 : sel[2] ? 2'd2 : 2'd3;
  wire [2:0] wlen = (&sel) ? 3'd7 : (sel[1:0] == 2'b11 || sel[3:2] == 2'b11) ? 3'd3 : 3'd1;
  wire [7:0] first = wdata[8*lane+:8];
  wire [7:0] second = lane[1] ? wdata[31:24] : wdata[15:8];

  wire [7:0] cmd = we ? 8'h38 : 8'hEB;
  assign sd_o  = (state != CMD) ? sr[31:28] : cnt[0] ? cmd[7:4] : cmd[3:0];
  assign rdata = {sr[7:0], sr[15:8], sr[23:16], sr[31:24]};

  // What the shift register can take in
  wire [31:0] header  = {addr[23:2], we ? lane : 2'b00, 8'hA0};  // A0: continuous read
  wire [31:0] payload = {first, second, wdata[23:16], wdata[31:24]};
  wire [31:0] shifted = {sr[27:0], sd_i};
  // The set-up. Bits on SD0 are sent as nibbles E and F.
  logic [31:0] setup;
  always_comb
    case (step)
      2'd0: setup = 32'hF5FFFFFF;     // F5 on four pins; two loose ones in SPI mode
      2'd1: setup = 32'hEEFFEFEF;     // 35 on SD0
      2'd2: setup = 32'hFFFFFFFF;     // FF on SD0, or an address and mode FF
      default: setup = 32'hFFFEFEFF;  // EB on SD0
    endcase

  wire to_ram = addr[24];
  wire last = cnt == 3'd0;
  wire moving = (state == CMD) | (state == HEAD) | (state == WAIT) | (state == DATA);
  wire fall = moving & sck;  // this tick ends an SCK period

  always_comb begin
    state_next      = state;
    cnt_next        = cnt;
    sr_next         = sr;
    demand_next     = demand;
    have_next       = have;
    step_next       = step;
    pair_next       = pair;
    done_next       = done;
    cs_flash_n_next = cs_flash_n;
    cs_ram_n_next   = cs_ram_n;
    sd_oe_next      = sd_oe;
    // Exactly one of these toggles in every tick
    sck_next        = sck ^ moving;
    quiet_next      = quiet ^ ~moving;
    // The CPU cannot ask again while it waits for a word, or copies it
    served_next     = ((state == HEAD & demand) | state == HOLD) ? req : served;

    case (state)
      BOOT: begin
        cs_flash_n_next = ~step[1];
        cs_ram_n_next   = {2{step[1]}};
        sd_oe_next      = 1'b1;
        sr_next         = setup;
        cnt_next        = (step == 2'd0) ? 3'd1 : 3'd7;
        step_next       = step + 2'd1;
        if (step == 2'd3) begin
          pair_next = 1'b1;
          done_next = ~done;  // the CPU starts, and asks for this very word
        end
        state_next = HEAD;
      end

      IDLE: begin
        have_next = 1'b0;
        if (have & seq & ~to_ram) begin  // read ahead already
          done_next  = ~done;
          cnt_next   = 3'd1;
          state_next = HOLD;
        end else begin
          demand_next = 1'b1;
          if (!cs_flash_n) begin
            cs_flash_n_next = 1'b1;
            cnt_next        = 3'd1;
            state_next      = CLOSE;
          end else begin
            cs_flash_n_next = to_ram;
            cs_ram_n_next   = ~({addr[23], ~addr[23]} & {2{to_ram}});
            sd_oe_next      = 1'b1;
            sr_next         = header;
            cnt_next        = to_ram ? 3'd1 : 3'd7;
            state_next      = HEAD;
            if (to_ram) state_next = CMD;
          end
        end
      end

      CMD:
      if (fall) begin
        cnt_next = cnt - 3'd1;
        if (last) begin
          cnt_next   = 3'd5;
          state_next = HEAD;
        end
      end

      HEAD:
      if (fall) begin
        cnt_next = cnt - 3'd1;
        sr_next  = shifted;
        if (last) begin
          sd_oe_next = 1'b0;
          cnt_next   = 3'd3;
          state_next = WAIT;
          if (pair) begin
            pair_next  = 1'b0;
            sd_oe_next = 1'b1;
            sr_next    = header;
            cnt_next   = 3'd7;
            state_next = HEAD;
          end else if (step != 2'd0) begin
            cs_flash_n_next = 1'b1;
            cs_ram_n_next   = 2'b11;
            state_next      = CLOSE;
          end else if (we) begin
            sd_oe_next = 1'b1;
            sr_next    = payload;
            cnt_next   = wlen;
            state_next = DATA;
          end else if (to_ram) cnt_next = 3'd5;
        end
      end

      WAIT:
      if (fall) begin
        cnt_next = cnt - 3'd1;
        if (last) begin
          cnt_next   = 3'd7;
          state_next = DATA;
        end
      end

      DATA:
      if (fall) begin
        cnt_next = cnt - 3'd1;
        sr_next  = shifted;
        if (last) begin
          sd_oe_next    = 1'b0;
          cs_ram_n_next = 2'b11;
          have_next     = ~demand;
          if (demand) done_next = ~done;
          if (demand & ~cs_flash_n) begin  // read on
            cnt_next   = 3'd1;
            state_next = HOLD;
          end else state_next = IDLE;
        end
      end

      CLOSE: begin
        cnt_next = cnt - 3'd1;
        if (last) begin
          state_next = IDLE;
          if (!demand) state_next = BOOT;
        end
      end

      HOLD: begin
        cnt_next    = cnt - 3'd1;
        demand_next = 1'b0;
        if (last) begin
          cnt_next   = 3'd7;
          state_next = DATA;
        end
      end
    endcase
  end

  always_ff @(posedge ck or negedge rst_n)
    if (!rst_n) begin
      state      <= BOOT;
      busy       <= 1'b1;
      cnt        <= 3'd0;
      sr         <= 32'd0;
      demand     <= 1'b0;
      have       <= 1'b0;
      step       <= 2'd0;
      pair       <= 1'b0;
      served     <= 1'b1;  // req is 1 after reset: the first edge on done
      done       <= 1'b0;  // answers it, without a transfer
      sck        <= 1'b0;
      quiet      <= 1'b0;
      cs_flash_n <= 1'b1;
      cs_ram_n   <= 2'b11;
      sd_oe      <= 1'b0;
    end else begin
      state      <= state_next;
      busy       <= state_next != IDLE;  // a flip-flop, as go must not glitch
      cnt        <= cnt_next;
      sr         <= sr_next;
      demand     <= demand_next;
      have       <= have_next;
      step       <= step_next;
      pair       <= pair_next;
      served     <= served_next;
      done       <= done_next;
      sck        <= sck_next;
      quiet      <= quiet_next;
      cs_flash_n <= cs_flash_n_next;
      cs_ram_n   <= cs_ram_n_next;
      sd_oe      <= sd_oe_next;
    end
endmodule
