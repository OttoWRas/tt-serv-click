/*
 * RV32E CPU, four bits per step, built from click stages without any clock.
 *
 * It grew out of SERV by Olof Kindgren (https://github.com/olofk/serv, ISC
 * licence, Copyright 2018-2024 Olof Kindgren), which is where the instruction
 * decoder and much of the datapath come from. The state machine, the immediate
 * and address logic, the register file interface and all sequencing are new:
 * every group of registers is a click block with its own local clock, fired by
 * the DEMUX in click_ctrl only in the steps that change it.
 *
 *   block  registers
 *   SEQ    state, counters, carries, small registers (every step)
 *   PC     program counter
 *   B1     address and shift register
 *   DLO    store data, load data
 *   INS    instruction
 *   IO     output pins
 *
 * An instruction takes a step to ask for it, one to load it, and one or two
 * passes of eight steps, the lowest four bits first. Loads, stores, shifts,
 * compares and branches need two passes.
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
    output wire        tim_req,
    input  wire        tim_gnt,
    input  wire [23:0] timer,
    input  wire [ 7:0] gpi,
    output reg  [ 7:0] gpo
);
  localparam SEQ = 0, PC = 1, B1 = 2, DLO = 3, INS = 4, IO = 5;

  wire [5:0] sel, ck;
  wire to_mem, to_timer;
  wire wr_pulse;
  click_ctrl #(.N(6)) u_ctrl (
      .rst_n(rst_n), .dly_sel(dly_sel), .sel(sel), .blk_clk(ck),
      .mem_sel(to_mem), .mem_req(mem_req), .mem_ack(mem_ack),
      .tim_sel(to_timer), .tim_req(tim_req), .tim_gnt(tim_gnt), .wr_pulse(wr_pulse));

  // ----------------------------------------------------------- Registers
  // REQ and LOAD fetch an instruction while second is 0, data while it is 1.
  // FETCH looks for the instruction in the SRAM first, PUT writes it there after
  // a miss. Both end with a step that reads the first operand. INIT, after
  // reset, writes zeros to all registers and tags.
  localparam REQ = 3'd0, LOAD = 3'd1, RUN = 3'd2, SHIFT = 3'd3, INIT = 3'd4, FETCH = 3'd5, PUT = 3'd6;
  reg [2:0] state;
  reg       stall;             // an extra step, to read rs2
  reg       second;            // first pass of a two-pass instruction is done
  reg [2:0] cnt;               // which four bits
  reg taken, cmp_r, add_cy, pc4_cy, off_cy, signbit_m, wb_now;
  reg moved;                   // the next fetch does not follow the last access
  reg [7:0] wb;
  reg [31:0] pc;
  // Two registers are split over two blocks
  reg [31:2] b1_hi;
  reg [1:0] b1_lo;
  wire [31:0] b1 = {b1_hi, b1_lo};
  reg [2:0] b1_out;            // the last bits shifted out of b1
  reg [7:0] dat_hi;
  reg [23:0] dat_lo;
  wire [31:0] dat = {dat_hi, dat_lo};
  reg [31:0] ins;

  // ----------------------------------------------------------- Decoder
  wire [4:0] op = ins[6:2];
  wire [2:0] f3 = ins[14:12];
  wire mem_op = ~op[2] & ~op[4];
  wire branch_op = op[4] & ~op[2] & ~op[0];
  wire jal_or_jalr = op[4] & op[0];
  wire utype = op[2] & op[0];
  wire shift_op = op[2] & ~f3[1];                    // in two-pass instructions
  wire two_pass = mem_op | branch_op
                | (op[2] & ~op[4] & ~op[0] & ((f3[0] & ~f3[1]) | (f3[1] & ~f3[2])));
  wire rd_op = op[2] | jal_or_jalr | (~op[3] & ~op[4] & ~op[0]);
  wire rd_alu_en = op[2] & ~op[0] & ~op[4];
  wire rd_mem_en = ~op[2] & ~op[4];
  wire pc_rel = op[1] | (op[4] & ~op[0]) | (op[0] & ~op[3]);
  wire sh_right = f3[2];
  wire alu_sub = f3[1] | f3[0] | (op[3] & ins[30]) | op[4];
  wire cmp_eq = f3[2:1] == 2'b00;
  wire cmp_sig = ~((f3[0] & f3[1]) | (f3[1] & f3[2]));

  // Four bits of the immediate. The instruction stays where it is.
  wire sb_type = op[3] & ~op[2] & ~op[0];
  wire u_or_j = utype | op[1];
  reg [3:0] imm;
  always @(*) begin
    imm = {4{ins[31]}};
    case (cnt)
      3'd0: imm = {sb_type ? ins[10:8] : ins[23:21], sb_type ? ins[7] & ~op[4] : ins[20] & ~op[1]}
                  & {4{~utype}};
      3'd1: imm = {ins[27:25], sb_type ? ins[11] : ins[24]} & {4{~utype}};
      3'd2: imm = {(sb_type & op[4]) ? ins[7] : op[1] ? ins[20] : ins[31], ins[30:28]} & {4{~utype}};
      3'd3: if (u_or_j) imm = ins[15:12];
      3'd4: if (u_or_j) imm = ins[19:16];
      3'd5: if (utype) imm = ins[23:20];
      3'd6: if (utype) imm = ins[27:24];
      3'd7: if (utype) imm = ins[31:28];
    endcase
  end

  // ----------------------------------------------------------- Sequencing
  wire run = (state == RUN) & ~stall;
  wire fetch = state == FETCH;
  wire put = state == PUT;
  wire init = state == INIT;
  wire load = state == LOAD;
  wire first = two_pass & ~second;  // in the first of two passes
  wire cnt0 = cnt == 3'd0;
  wire last = run & (cnt == 3'd7);
  wire io = second & b1[25];        // bit 2: 0 pins, 1 timer
  wire [1:0] lsb = b1[1:0];
  wire [1:0] byteno = cnt[2:1];

  wire alu_cmp, sh_done, b1_en, dat_shift, dat_count;

  // FETCH, by cnt:  0 write the last byte of the previous result
  //                 1 read the tag   2 compare it, read the first byte
  //                 3-6 bytes arrive   7 read the first operand
  // PUT continues from 2:  2-5 write the bytes, 6 the tag, 7 as above
  // Only code in the lowest 32 KB can be kept.
  wire [7:0] ram_out;
  wire near = pc[24:15] == 10'd0;
  wire hit = near & (ram_out == ~pc[14:7]) & (ram_out != 8'd0);
  wire miss = fetch & (cnt == 3'd2) & ~hit;
  wire [3:0] init_hi_next;
  wire init_done;
  assign {init_done, init_hi_next} = {1'b0, taken, cmp_r, b1_lo} + {4'd0, cnt == 3'd7};

  reg [2:0] state_next;
  always @(*)
    case (state)
      INIT: state_next = init_done ? FETCH : INIT;
      FETCH: state_next = miss ? REQ : (cnt == 3'd7) ? RUN : FETCH;
      PUT: state_next = (cnt == 3'd7) ? RUN : PUT;
      REQ: state_next = LOAD;
      LOAD: state_next = second ? RUN : PUT;
      RUN:
      if (!last) state_next = RUN;
      else if (!first) state_next = FETCH;
      else if (shift_op & sh_right & ~sh_done) state_next = SHIFT;
      else if (mem_op) state_next = REQ;
      else state_next = RUN;
      default: state_next = sh_done ? RUN : SHIFT;
    endcase

  assign to_mem = (state == REQ) & ~io;
  assign to_timer = ((state == REQ) | load) & io & b1[2] & ~op[3];
  assign sel[SEQ] = 1'b1;
  assign sel[PC] = run & ~first;
  assign sel[B1] = b1_en;
  assign sel[DLO] = (dat_shift & ~op[2]) | (load & second);
  wire ins_byte = (fetch & (cnt >= 3'd3) & (cnt != 3'd7)) | (put & (cnt <= 3'd5));
  assign sel[INS] = (load & ~second) | ins_byte;
  assign sel[IO] = (state == REQ) & io & ~b1[2] & op[3];

  // ----------------------------------------------------------- Operands
  // Two sources: OP, STORE and BRANCH. A shift needs only the first byte of rs2.
  wire operand = (fetch | put) & (cnt == 3'd7);
  wire two_src = op[3] & ~op[0] & (operand | ~(two_pass & (second | shift_op)));
  wire stall_next = two_src & (operand | (run & cnt[0] & ~last));

  wire wr_reg = wb_now & ~stall & ((state == RUN) | fetch) & (ins[10:7] != 4'd0);
  wire at_tag = (fetch & (cnt == 3'd1)) | (put & (cnt == 3'd6));
  wire at_code = (fetch & (cnt >= 3'd2) & (cnt <= 3'd5)) | (put & (cnt <= 3'd5));
  wire wr_code = put & (cnt != 3'd7) & near;
  wire ram_we = init | wr_code | wr_reg;
  wire ram_en = ram_we | at_tag & ~put | at_code & ~put | operand | stall | (run & cnt[0]);
  wire [3:0] ram_reg = wr_reg ? ins[10:7] : (two_src & ~stall) ? ins[23:20] : ins[18:15];
  wire [1:0] ram_byte = cnt[2:1] + {wr_reg, ~stall};  // -1, 0 or 1
  reg [7:0] ram_addr, ram_in;
  always @(*) begin
    ram_addr = {2'b00, ram_reg, ram_byte};
    if (init) ram_addr = {1'b0, taken, cmp_r, b1_lo, cnt};
    if (at_tag) ram_addr = {3'b010, pc[6:2]};
    if (at_code) ram_addr = {1'b1, pc[6:2], cnt[2], cnt[0]};
    ram_in = put ? (cnt == 3'd6) ? ~pc[14:7] : ins[7:0] : wb & {8{~init}};
  end

  wire [3:0] rs1, rs2;
  click_ram u_ram (
      .clk(ck[SEQ]), .rst_n(rst_n), .wr_pulse(wr_pulse), .en(ram_en), .we(ram_we),
      .addr(ram_addr), .din(ram_in), .keep(stall), .high(cnt[0]), .dout(ram_out), .rs1(rs1), .rs2(rs2));

  wire [3:0] op_b = op[3] ? rs2 : imm;

  // ----------------------------------------------------------- Addresses
  // One adder for loads, stores, jumps, branches, lui and auipc. It also
  // brings the operand of a shift to b1.
  wire [3:0] off_a = pc_rel ? pc[3:0] : rs1 & {4{~utype}};
  wire [3:0] off_b = imm & {4{~op[2] | op[0]}};
  wire [3:0] off_s, pc4_s;
  wire off_c, pc4_c;
  assign {off_c, off_s} = {1'b0, off_a} + {1'b0, off_b} + {4'd0, off_cy & ~cnt0};
  assign {pc4_c, pc4_s} = {1'b0, pc[3:0]} + {2'd0, cnt0, 2'd0} + {4'd0, pc4_cy & ~cnt0};
  wire [3:0] new_pc = (taken | jal_or_jalr) ? {off_s[3:1], off_s[0] & ~cnt0} : pc4_s;

  // ----------------------------------------------------------- B1
  assign b1_en = (run & first & (mem_op | shift_op))
               | (shift_op & second & (sh_right | sh_done));
  // By whole steps b1 shifts; the rest is up to this shifter. To the left it
  // starts late and looks back at the bits that have gone by.
  wire [6:0] sh_in = sh_right ? b1[6:0] : {b1[3:0], b1_out};
  wire [1:0] sh_by = dat[25:24] ^ {2{~sh_right}};
  wire [3:0] sh_q = sh_in[{1'b0, sh_by}+:4] & {4{b1_en}};

  // ----------------------------------------------------------- Data register
  wire byte_valid = (~lsb[0] & ~lsb[1]) | (byteno == 2'd0) | (~byteno[1] & ~lsb[1])
                  | (~byteno[1] & ~lsb[0]) | (~byteno[0] & ~lsb[1]);
  assign dat_shift = run & (op[2] ? first & (byteno == 2'd0) : byte_valid);
  // The shift distance is in the top byte: bits 1:0 stay, the rest counts down
  assign dat_count = shift_op & (second | (last & first & sh_right));
  wire [3:0] sh_left = dat[29:26] - 4'd1;
  assign sh_done = sh_left[3];
  wire [31:0] load_data = !io ? mem_rdata : b1[2] ? {8'd0, timer} : {24'd0, gpi};
  wire dat_load = load & second;
  wire [3:0] dat_q = lsb[1] ? (lsb[0] ? dat[27:24] : dat[19:16]) : (lsb[0] ? dat[11:8] : dat[3:0]);
  wire mem_valid = f3[1] | (byteno == 2'd0) | (f3[0] & ~byteno[1]);
  wire [3:0] mem_rd = mem_valid ? dat_q : {4{~f3[2] & signbit_m}};

  // ----------------------------------------------------------- ALU
  wire [3:0] add_s;
  wire add_c;
  assign {add_c, add_s} = {1'b0, rs1} + {1'b0, op_b ^ {4{alu_sub}}} + {4'd0, cnt0 ? alu_sub : add_cy};
  wire lt = (rs1[3] & cmp_sig) ^ ~(op_b[3] & cmp_sig) ^ add_c;
  assign alu_cmp = cmp_eq ? (add_s == 4'd0) & (cmp_r | cnt0) : lt;
  wire [3:0] bool_r = ((rs1 ^ op_b) & {4{~f3[0]}}) | (op_b & rs1 & {4{f3[1]}});
  wire [3:0] alu_rd = sh_q | (add_s & {4{f3 == 3'b000}}) | (bool_r & {4{f3[2]}})
                    | {3'd0, (f3[2:1] == 2'b01) & cmp_r & cnt0};

  wire [3:0] rd_val = (off_s & {4{utype}}) | (pc4_s & {4{jal_or_jalr}})
                    | (alu_rd & {4{rd_alu_en}}) | (mem_rd & {4{rd_mem_en}});

  // ----------------------------------------------------------- Click blocks
  always @(posedge ck[SEQ] or negedge rst_n)
    if (!rst_n) begin
      state <= INIT;
      stall <= 1'b0;
      second <= 1'b0;
      cnt <= 3'd0;
      {taken, cmp_r, add_cy, pc4_cy, off_cy, signbit_m, wb_now, moved} <= 8'd0;
      wb <= 8'd0;
      b1_lo <= 2'd0;
      dat_hi <= 8'd0;
    end else begin
      state <= state_next;
      stall <= stall_next;
      cnt <= cnt + {2'd0, run | (fetch & ~miss) | put | init};
      if (last) begin
        second <= first;
        taken <= first & branch_op & (alu_cmp ^ f3[0]);
      end
      // After a hit the word read ahead is given up: nothing says which it is
      if (last) moved <= moved | taken | jal_or_jalr | (second & mem_op & ~b1[25]);
      else if (fetch & operand) moved <= 1'b1;
      else if (load & ~second) moved <= 1'b0;
      if (!stall) begin
        cmp_r <= alu_cmp;
        add_cy <= add_c;
        pc4_cy <= pc4_c;
        off_cy <= off_c;
      end
      if (mem_valid) signbit_m <= dat_q[3];
      // A byte of the result is written in the step after its last bits, when
      // the old value is no longer being read.
      if (!stall) begin
        wb <= {rd_val, wb[7:4]};
        wb_now <= run & ~first & rd_op & cnt[0];
      end
      // The lowest bits of an address stay here while the rest shifts in
      if (first ? cnt0 : b1_en) b1_lo <= first ? off_s[1:0] : b1[5:4];
      if (dat_load) dat_hi <= load_data[31:24];
      else if (dat_count) dat_hi <= {op_b[3:2], sh_left, dat[25:24]};
      else if (dat_shift)
        dat_hi <= {op_b[3:2], op_b[1] & ~(op[2] & cnt[0]), op_b[0], dat[31:28]};
      if (init) {taken, cmp_r, b1_lo} <= init_hi_next;
    end

  always @(posedge ck[PC] or negedge rst_n)
    if (!rst_n) pc <= 32'd0;
    else pc <= {new_pc, pc[31:4]};

  always @(posedge ck[B1] or negedge rst_n)
    if (!rst_n) begin
      b1_hi <= 30'd0;
      b1_out <= 3'd0;
    end else begin
      b1_hi <= {first ? off_s : {4{b1[31] & ins[30]}}, b1[31:6]};
      b1_out <= b1[3:1] & {3{~first}};
    end

  always @(posedge ck[DLO] or negedge rst_n)
    if (!rst_n) dat_lo <= 24'd0;
    else dat_lo <= dat_load ? load_data[23:0] : {dat[27:24], dat[23:4]};

  always @(posedge ck[INS] or negedge rst_n)
    if (!rst_n) ins <= 32'd0;
    else ins <= load ? mem_rdata : {fetch ? ram_out : ins[7:0], ins[31:8]};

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
endmodule
