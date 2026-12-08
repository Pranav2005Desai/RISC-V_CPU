`timescale 1ns / 1ps

// EX-stage branch comparator. Kept separate from the ALU so the ALU is free
// to compute the target address (PC + imm) in the same cycle.

module branch_unit (
  input  logic [2:0]  funct3,
  input  logic [31:0] rs1,
  input  logic [31:0] rs2,
  output logic        taken
);

  always_comb begin
    case (funct3)
      3'b000:  taken = (rs1 == rs2);                     // BEQ
      3'b001:  taken = (rs1 != rs2);                     // BNE
      3'b100:  taken = ($signed(rs1) <  $signed(rs2));   // BLT
      3'b101:  taken = ($signed(rs1) >= $signed(rs2));   // BGE
      3'b110:  taken = (rs1 <  rs2);                     // BLTU
      3'b111:  taken = (rs1 >= rs2);                     // BGEU
      default: taken = 1'b0;
    endcase
  end

endmodule
