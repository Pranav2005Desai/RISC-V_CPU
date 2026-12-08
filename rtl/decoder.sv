`timescale 1ns / 1ps

// ID-stage decoder: control word and immediate for RV32IM.
// FENCE, ECALL and EBREAK retire as no-ops (no CSRs or traps in this core).

module decoder
  import rv32_pkg::*;
(
  input  logic [31:0] inst,
  output ctrl_t       ctrl,
  output logic [31:0] imm
);

  logic [6:0] opcode;
  logic [2:0] funct3;
  logic [6:0] funct7;

  assign opcode = inst[6:0];
  assign funct3 = inst[14:12];
  assign funct7 = inst[31:25];

  imm_sel_e imm_sel;

  // ALU op from funct3 (shared by OP and OP-IMM)
  function automatic alu_op_e alu_from_f3(input logic [2:0] f3, input logic alt);
    case (f3)
      3'b000:  return alt ? ALU_SUB : ALU_ADD;
      3'b001:  return ALU_SLL;
      3'b010:  return ALU_SLT;
      3'b011:  return ALU_SLTU;
      3'b100:  return ALU_XOR;
      3'b101:  return alt ? ALU_SRA : ALU_SRL;
      3'b110:  return ALU_OR;
      default: return ALU_AND;
    endcase
  endfunction

  always_comb begin
    ctrl    = CTRL_NOP;
    imm_sel = IMM_I;

    case (opcode)

      OP_OP: begin
        ctrl.reg_write = 1'b1;
        ctrl.uses_rs1  = 1'b1;
        ctrl.uses_rs2  = 1'b1;
        if (funct7 == 7'b0000001) begin
          ctrl.is_md  = 1'b1;
          ctrl.wb_sel = WB_MD;
        end
        else begin
          ctrl.alu_op = alu_from_f3(funct3, funct7[5]);
          // funct7 = 0100000 is only legal for SUB and SRA
          if (!(funct7 == 7'b0000000 ||
                (funct7 == 7'b0100000 && (funct3 == 3'b000 || funct3 == 3'b101))))
            ctrl.illegal = 1'b1;
        end
      end

      OP_OP_IMM: begin
        ctrl.reg_write = 1'b1;
        ctrl.uses_rs1  = 1'b1;
        ctrl.b_imm     = 1'b1;
        // inst[30] selects SRAI; for ADDI it is just an immediate bit
        ctrl.alu_op    = alu_from_f3(funct3, (funct3 == 3'b101) && inst[30]);
        if (funct3 == 3'b001 && funct7 != 7'b0000000)
          ctrl.illegal = 1'b1;
        if (funct3 == 3'b101 && !(funct7 == 7'b0000000 || funct7 == 7'b0100000))
          ctrl.illegal = 1'b1;
      end

      OP_LOAD: begin
        ctrl.reg_write = 1'b1;
        ctrl.mem_read  = 1'b1;
        ctrl.uses_rs1  = 1'b1;
        ctrl.b_imm     = 1'b1;
        ctrl.wb_sel    = WB_MEM;
        if (funct3 == 3'b011 || funct3 == 3'b110 || funct3 == 3'b111)
          ctrl.illegal = 1'b1;
      end

      OP_STORE: begin
        ctrl.mem_write = 1'b1;
        ctrl.uses_rs1  = 1'b1;
        ctrl.uses_rs2  = 1'b1;
        ctrl.b_imm     = 1'b1;
        imm_sel        = IMM_S;
        if (funct3 > 3'b010)
          ctrl.illegal = 1'b1;
      end

      OP_BRANCH: begin
        // ALU computes the target (PC + imm); the branch unit compares rs1/rs2
        ctrl.is_branch = 1'b1;
        ctrl.uses_rs1  = 1'b1;
        ctrl.uses_rs2  = 1'b1;
        ctrl.a_sel     = A_PC;
        ctrl.b_imm     = 1'b1;
        imm_sel        = IMM_B;
        if (funct3 == 3'b010 || funct3 == 3'b011)
          ctrl.illegal = 1'b1;
      end

      OP_JAL: begin
        ctrl.reg_write = 1'b1;
        ctrl.is_jal    = 1'b1;
        ctrl.a_sel     = A_PC;
        ctrl.b_imm     = 1'b1;
        ctrl.wb_sel    = WB_PC4;
        imm_sel        = IMM_J;
      end

      OP_JALR: begin
        ctrl.reg_write = 1'b1;
        ctrl.is_jalr   = 1'b1;
        ctrl.uses_rs1  = 1'b1;
        ctrl.b_imm     = 1'b1;
        ctrl.wb_sel    = WB_PC4;
        if (funct3 != 3'b000)
          ctrl.illegal = 1'b1;
      end

      OP_LUI: begin
        ctrl.reg_write = 1'b1;
        ctrl.a_sel     = A_ZERO;
        ctrl.b_imm     = 1'b1;
        imm_sel        = IMM_U;
      end

      OP_AUIPC: begin
        ctrl.reg_write = 1'b1;
        ctrl.a_sel     = A_PC;
        ctrl.b_imm     = 1'b1;
        imm_sel        = IMM_U;
      end

      OP_MISC_MEM, OP_SYSTEM: begin
        // no-op
      end

      default: ctrl.illegal = 1'b1;

    endcase

    // An illegal instruction must not change architectural state
    if (ctrl.illegal) begin
      ctrl.reg_write = 1'b0;
      ctrl.mem_read  = 1'b0;
      ctrl.mem_write = 1'b0;
      ctrl.is_branch = 1'b0;
      ctrl.is_jal    = 1'b0;
      ctrl.is_jalr   = 1'b0;
      ctrl.is_md     = 1'b0;
    end
  end

  // Immediate generator
  always_comb begin
    case (imm_sel)
      IMM_S:   imm = {{21{inst[31]}}, inst[30:25], inst[11:7]};
      IMM_B:   imm = {{20{inst[31]}}, inst[7], inst[30:25], inst[11:8], 1'b0};
      IMM_U:   imm = {inst[31:12], 12'b0};
      IMM_J:   imm = {{12{inst[31]}}, inst[19:12], inst[20], inst[30:21], 1'b0};
      default: imm = {{21{inst[31]}}, inst[30:20]};
    endcase
  end

endmodule
