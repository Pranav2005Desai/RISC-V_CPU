`timescale 1ns / 1ps

// Shared types for the 5-stage RV32IM pipeline.

package rv32_pkg;

  localparam logic [31:0] NOP = 32'h0000_0013;   // addi x0, x0, 0

  // Opcodes
  typedef enum logic [6:0] {
    OP_OP       = 7'b0110011,   // R-type ALU and RV32M
    OP_OP_IMM   = 7'b0010011,
    OP_LOAD     = 7'b0000011,
    OP_STORE    = 7'b0100011,
    OP_BRANCH   = 7'b1100011,
    OP_JAL      = 7'b1101111,
    OP_JALR     = 7'b1100111,
    OP_LUI      = 7'b0110111,
    OP_AUIPC    = 7'b0010111,
    OP_MISC_MEM = 7'b0001111,   // FENCE
    OP_SYSTEM   = 7'b1110011    // ECALL / EBREAK
  } opcode_e;

  // ALU operations
  typedef enum logic [3:0] {
    ALU_ADD  = 4'd0,
    ALU_SUB  = 4'd1,
    ALU_SLL  = 4'd2,
    ALU_SLT  = 4'd3,
    ALU_SLTU = 4'd4,
    ALU_XOR  = 4'd5,
    ALU_SRL  = 4'd6,
    ALU_SRA  = 4'd7,
    ALU_OR   = 4'd8,
    ALU_AND  = 4'd9
  } alu_op_e;

  // ALU operand A source
  typedef enum logic [1:0] {
    A_RS1  = 2'd0,
    A_PC   = 2'd1,
    A_ZERO = 2'd2   // LUI: 0 + imm
  } a_sel_e;

  // Value the instruction writes back
  typedef enum logic [1:0] {
    WB_ALU = 2'd0,
    WB_MEM = 2'd1,
    WB_PC4 = 2'd2,  // JAL / JALR link address
    WB_MD  = 2'd3   // multiply / divide unit
  } wb_sel_e;

  // Immediate formats
  typedef enum logic [2:0] {
    IMM_I = 3'd0,
    IMM_S = 3'd1,
    IMM_B = 3'd2,
    IMM_U = 3'd3,
    IMM_J = 3'd4
  } imm_sel_e;

  // Decoded control. The decoder states intent (is_branch / is_jal / is_jalr);
  // the PC select is worked out in EX, where the branch outcome is known.
  typedef struct packed {
    logic     reg_write;
    logic     mem_read;
    logic     mem_write;
    logic     is_branch;
    logic     is_jal;
    logic     is_jalr;
    logic     is_md;      // RV32M instruction
    logic     uses_rs1;   // used by the hazard unit to avoid false stalls
    logic     uses_rs2;
    logic     b_imm;      // ALU operand B is the immediate
    a_sel_e   a_sel;
    alu_op_e  alu_op;
    wb_sel_e  wb_sel;
    logic     illegal;
  } ctrl_t;

  localparam ctrl_t CTRL_NOP = '{
    reg_write: 1'b0, mem_read: 1'b0, mem_write: 1'b0,
    is_branch: 1'b0, is_jal: 1'b0, is_jalr: 1'b0, is_md: 1'b0,
    uses_rs1: 1'b0, uses_rs2: 1'b0, b_imm: 1'b0,
    a_sel: A_RS1, alu_op: ALU_ADD, wb_sel: WB_ALU, illegal: 1'b0
  };

  // Forwarding source for an EX operand
  typedef enum logic [1:0] {
    FWD_NONE = 2'd0,   // register file value read in ID
    FWD_MEM  = 2'd1,   // EX/MEM result
    FWD_WB   = 2'd2    // MEM/WB write-back value
  } fwd_e;

endpackage
