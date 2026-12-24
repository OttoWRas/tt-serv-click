/*
 * Bit-serial RV32E CPU built from click stages, without any clock.
 *
 * The instruction decoder, the immediate shifter and the datapath equations
 * come from SERV by Olof Kindgren (https://github.com/olofk/serv, ISC licence,
 * Copyright 2018-2024 Olof Kindgren). The state machine, the register file
 * interface and all sequencing are new: every group of registers is a click
 * block with its own local clock, fired by the DEMUX in click_ctrl only in the
 * steps that change it.
 *
 *   block  registers
 *   SEQ    state, counters, carries, small registers (every step)
 *   PC     program counter
 *   B1     address and shift register
 *   DLO    store data, load data
 *   IMM    immediate and register numbers
 *   DEC    opcode
 *   IO     output pins
 *
 * SPDX-License-Identifier: ISC
 */
`default_nettype none
`timescale 1ns / 1ps

module click_serv (
    input  wire        rst_n,
    input  wire [ 1:0] dly_sel,
    output wire        mem_req,
    input  wire        mem_ack,
    output wire [24:0] mem_addr,
    output wire        mem_seq,
    output wire        mem_we,
    output wire [ 3:0] mem_sel,
    output wire [31:0] mem_wdata,
    input  wire [31:0] mem_rdata,
    input  wire [ 7:0] gpi,
    output reg  [ 7:0] gpo
);
  localparam SEQ = 0, PC = 1, B1 = 2, DLO = 3, IMM = 4, DEC = 5, IO = 6;

  wire [6:0] sel, ck;
  wire to_mem;
  wire [3:0] wr_pulse;
  click_ctrl #(.N(7)) u_ctrl (
      .rst_n(rst_n), .dly_sel(dly_sel), .sel(sel), .blk_clk(ck),
      .mem_sel(to_mem), .mem_req(mem_req), .mem_ack(mem_ack), .wr_pulse(wr_pulse));

  // ----------------------------------------------------------- Registers
  // REQ and LOAD fetch an instruction while second is 0, data while it is 1.
  localparam REQ = 2'd0, LOAD = 2'd1, RUN = 2'd2, SHIFT = 2'd3;
  reg [1:0] state;
  reg       second;            // first pass of a two-pass instruction is done
  reg [4:0] cnt;               // bit number
  reg jump, cmp_r, add_cy, pc4_cy, off_cy, b1_cy, signbit_m, wb_now;
  reg moved;                   // the next fetch does not follow the last access
  reg [7:0] wb;
  reg [31:0] pc;
  // Two registers are split over two blocks
  reg [31:2] b1_hi;
  reg [1:0] b1_lo;
  wire [31:0] b1 = {b1_hi, b1_lo};
  reg [7:0] dat_hi;
  reg [23:0] dat_lo;
  wire [31:0] dat = {dat_hi, dat_lo};
  reg imm31, imm7;
  reg [8:0] imm19_12_20;
  reg [5:0] imm30_25;
  reg [4:0] imm24_20, imm11_7;
  reg [4:0] op;
  reg [2:0] f3;
  reg imm30, op20;

  // ----------------------------------------------------------- Decoder
  wire two_pass = ~op[2] | (f3[0] & ~f3[1] & ~op[0] & ~op[4]) | (f3[1] & ~f3[2] & ~op[0] & ~op[4]);
  wire shift_op = op[2] & ~f3[1];
  wire branch_op = op[4];
  wire mem_op = ~op[2] & ~op[4];
  wire rd_alu_en = ~op[0] & op[2] & ~op[4];
  wire rd_mem_en = ~op[2] & ~op[0];
  wire b1_rs1_en = ~op[4] | (~op[1] & op[0]);
  wire b1_imm_en = ~op[2];
  wire b1_clr_lsb = op[4] & ((op[1:0] == 2'b00) | (op[1:0] == 2'b11));
  wire utype = ~op[4] & op[2] & op[0];
  wire jal_or_jalr = op[4] & op[0];
  wire pc_rel = (op[2:0] == 3'b000) | (op[1:0] == 2'b11) | (op[4] & op[2] & op20) | (op[4:3] == 2'b00);
  wire rd_op = op[2] | (~op[2] & op[4] & op[0]) | (~op[2] & ~op[3] & ~op[0]);
  wire sh_right = f3[2];
  wire alu_sub = f3[1] | f3[0] | (op[3] & imm30) | op[4];
  wire cmp_eq = f3[2:1] == 2'b00;
  wire cmp_sig = ~((f3[0] & f3[1]) | (f3[1] & f3[2]));
  wire [3:0] imm_ctrl = {op[4], op[4] & ~op[0], (op[1:0] == 2'b00) | (op[2:1] == 2'b00), op[3:0] == 4'b1000};
  wire [3:0] imm_en = {op[4] | op[3] | op[2] | ~op[0], (op[4] & op[2]) | ~op[3] | op[0],
                       (op[2:1] == 2'b01) | (op[2] & op[0]), ~rd_op};

  // ----------------------------------------------------------- Sequencing
  wire run = state == RUN;
  wire load = state == LOAD;
  wire first = two_pass & ~second;  // in the first of two passes
  wire cnt0 = cnt == 5'd0;
  wire last = run & (cnt == 5'd31);
  wire io = second & b1[25];
  wire [1:0] lsb = b1[1:0];
  wire [1:0] byteno = cnt[4:3];

  wire alu_cmp, sh_done, b1_en, dat_shift, dat_count;
  wire take_branch = branch_op & (op[0] | (alu_cmp ^ f3[0]));

  reg [1:0] state_next;
  always @(*)
    case (state)
      REQ: state_next = LOAD;
      LOAD: state_next = RUN;
      RUN:
      if (!last) state_next = RUN;
      else if (!first) state_next = REQ;
      else if (shift_op & sh_right & ~sh_done) state_next = SHIFT;
      else if (mem_op) state_next = REQ;
      else state_next = RUN;
      default: state_next = sh_done ? RUN : SHIFT;
    endcase

  assign to_mem = (state == REQ) & ~io;
  assign sel[SEQ] = 1'b1;
  assign sel[PC] = run & ~first;
  assign sel[B1] = b1_en;
  assign sel[DLO] = dat_shift | (load & second);
  assign sel[IMM] = run | (load & ~second);
  assign sel[DEC] = load & ~second;
  assign sel[IO] = (state == REQ) & io & op[3];

  // ----------------------------------------------------------- Operands
  wire rs1, rs2;
  click_rf u_rf (
      .rst_n(rst_n), .wr_pulse(wr_pulse), .wen(wb_now), .rd(imm11_7[3:0]),
      .wbyte(cnt[4:3] - 2'd1), .wdata(wb), .bitno(cnt),
      .rs1(imm19_12_20[7:4]), .rs2(imm24_20[3:0]), .q1(rs1), .q2(rs2));

  wire imm = last ? imm31 : imm_ctrl[0] ? imm11_7[0] : imm24_20[0];
  wire op_b = op[3] ? rs2 : imm;

  // ----------------------------------------------------------- B1
  wire b1_c, b1_s;
  assign {b1_c, b1_s} = {1'b0, rs1 & b1_rs1_en} + {1'b0, imm & b1_imm_en & ~(cnt0 & b1_clr_lsb)}
                      + {1'b0, b1_cy & ~cnt0};
  assign b1_en = (run & (first | (branch_op & two_pass)))
               | (shift_op & second & (sh_right | sh_done));
  wire b1_low = first ? run & (cnt[4:1] == 4'd0) : b1_en;  // bits 1:0, in SEQ
  wire b1_q = b1[0] & b1_en;

  // ----------------------------------------------------------- Data register
  wire byte_valid = (~lsb[0] & ~lsb[1]) | (byteno == 2'd0) | (~byteno[1] & ~lsb[1])
                  | (~byteno[1] & ~lsb[0]) | (~byteno[0] & ~lsb[1]);
  assign dat_shift = run & (shift_op ? first & (byteno == 2'd0) : byte_valid);
  assign dat_count = shift_op & (~first | (last & sh_right));
  wire [7:0] shamt = dat_count ? {op_b, dat[31], dat[29:24] - 6'd1} : {op_b, dat[31:25]};
  assign sh_done = shamt[5];
  wire [31:0] load_data = io ? {24'd0, gpi} : mem_rdata;
  wire dat_load = load & second;
  wire dat_q = lsb[1] ? (lsb[0] ? dat[24] : dat[16]) : (lsb[0] ? dat[8] : dat[0]);
  wire mem_valid = f3[1] | (byteno == 2'd0) | (f3[0] & ~byteno[1]);
  wire mem_rd = mem_valid ? dat_q : ~f3[2] & signbit_m;

  // ----------------------------------------------------------- ALU
  wire add_s, add_c;
  assign {add_c, add_s} = {1'b0, rs1} + {1'b0, op_b ^ alu_sub} + {1'b0, cnt0 ? alu_sub : add_cy};
  wire lt = (rs1 & cmp_sig) ^ ~(op_b & cmp_sig) ^ add_c;
  assign alu_cmp = cmp_eq ? ~add_s & (cmp_r | cnt0) : lt;
  wire bool_r = ((rs1 ^ op_b) & ~f3[0]) | (f3[1] & op_b & rs1);
  wire alu_rd = b1_q | ((f3 == 3'b000) & add_s) | ((f3[2:1] == 2'b01) & cmp_r & cnt0) | (f3[2] & bool_r);

  // ----------------------------------------------------------- PC
  wire pc4_s, pc4_c, off_s, off_c;
  assign {pc4_c, pc4_s} = {1'b0, pc[0]} + {1'b0, cnt == 5'd2} + {1'b0, pc4_cy & ~cnt0};
  wire off_b = utype ? imm & (cnt[4] | (cnt[3:2] == 2'b11)) : b1_q;
  assign {off_c, off_s} = {1'b0, pc_rel & pc[0]} + {1'b0, off_b} + {1'b0, off_cy & ~cnt0};
  wire off_al = off_s & ~cnt0;
  wire new_pc = jump ? off_al : pc4_s;
  wire pc_rd = (utype & off_al) | (jal_or_jalr & pc4_s);

  wire rd_bit = pc_rd | (rd_alu_en & alu_rd) | (rd_mem_en & mem_rd);

  // ----------------------------------------------------------- Click blocks
  always @(posedge ck[SEQ] or negedge rst_n)
    if (!rst_n) begin
      state <= REQ;
      second <= 1'b0;
      cnt <= 5'd0;
      {jump, cmp_r, add_cy, pc4_cy, off_cy, b1_cy, signbit_m, wb_now, moved} <= 9'd0;
      wb <= 8'd0;
      b1_lo <= 2'd0;
      dat_hi <= 8'd0;
    end else begin
      state <= state_next;
      cnt <= cnt + {4'd0, run};
      if (last) begin
        second <= first;
        jump <= first & take_branch;
        moved <= jump | (second & mem_op & ~b1[25]);
      end
      cmp_r <= alu_cmp;
      add_cy <= add_c;
      pc4_cy <= pc4_c;
      off_cy <= off_c;
      b1_cy <= b1_c;
      if (mem_valid) signbit_m <= dat_q;
      // A byte of the result is written in the step after its last bit, when
      // the old value is no longer being read.
      wb <= {rd_bit, wb[7:1]};
      wb_now <= run & ~first & rd_op & (cnt[2:0] == 3'd7);
      if (b1_low) b1_lo <= {first ? b1_s : b1[2], b1[1]};
      if (dat_load) dat_hi <= load_data[31:24];
      else if (dat_shift | dat_count)
        dat_hi <= shamt & {2'b11, ~(shift_op & run & (cnt == 5'd7) & ~dat_count), 5'b11111};
    end

  always @(posedge ck[PC] or negedge rst_n)
    if (!rst_n) pc <= 32'd0;
    else pc <= {new_pc, pc[31:1]};

  always @(posedge ck[B1] or negedge rst_n)
    if (!rst_n) b1_hi <= 30'd0;
    else b1_hi <= {first ? b1_s : b1[31] & imm30, b1[31:3]};

  always @(posedge ck[DLO] or negedge rst_n)
    if (!rst_n) dat_lo <= 24'd0;
    else dat_lo <= dat_load ? load_data[23:0] : {dat[24], dat[23:1]};

  always @(posedge ck[IMM] or negedge rst_n)
    if (!rst_n) begin
      imm19_12_20 <= 9'd0;
      imm7 <= 1'b0;
      imm30_25 <= 6'd0;
      imm24_20 <= 5'd0;
      imm11_7 <= 5'd0;
    end else if (load) begin
      imm19_12_20 <= {mem_rdata[19:12], mem_rdata[20]};
      imm7 <= mem_rdata[7];
      imm30_25 <= mem_rdata[30:25];
      imm24_20 <= mem_rdata[24:20];
      imm11_7 <= mem_rdata[11:7];
    end else begin
      if (imm_en[1]) imm19_12_20 <= {imm_ctrl[3] ? imm31 : imm24_20[0], imm19_12_20[8:1]};
      imm7 <= imm31;
      if (imm_en[3])
        imm30_25 <= {imm_ctrl[2] ? imm7 : imm_ctrl[1] ? imm31 : imm19_12_20[0], imm30_25[5:1]};
      if (imm_en[2]) imm24_20 <= {imm30_25[0], imm24_20[4:1]};
      if (imm_en[0]) imm11_7 <= {imm30_25[0], imm11_7[4:1]};
    end

  always @(posedge ck[DEC] or negedge rst_n)
    if (!rst_n) {imm31, imm30, op20, f3, op} <= 11'd0;
    else {imm31, imm30, op20, f3, op} <= {mem_rdata[31:30], mem_rdata[20], mem_rdata[14:12], mem_rdata[6:2]};

  always @(posedge ck[IO] or negedge rst_n)
    if (!rst_n) gpo <= 8'd0;
    else gpo <= dat[7:0];

  // ----------------------------------------------------------- Memory channel
  assign mem_addr = second ? {b1[24:2], 2'b00} : pc[24:0];
  assign mem_seq = ~second & ~moved;
  assign mem_we = second & op[3];
  assign mem_wdata = dat;
  assign mem_sel = {(lsb == 2'b11) | f3[1] | (f3[0] & lsb[1]), (lsb == 2'b10) | f3[1],
                    (lsb == 2'b01) | f3[1] | (f3[0] & ~lsb[1]), lsb == 2'b00};

  wire _unused = &{imm19_12_20[8], imm24_20[4], imm11_7[4], 1'b0};
endmodule
