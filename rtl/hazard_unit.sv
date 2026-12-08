`timescale 1ns / 1ps

// Forwarding and hazard control for the 5-stage pipeline.
//
//  Forwarding (to EX operands, priority to the younger producer):
//    EX/MEM result  -> EX      distance 1 (not loads: data not ready yet)
//    MEM/WB value   -> EX      distance 2
//    distance 3 is covered by the register file write-through.
//
//  Stalls and flushes:
//    load-use   : ID needs a register a load in EX will write
//                 -> hold PC and IF/ID, insert a bubble into EX (1 cycle)
//    divide     : divider busy in EX
//                 -> hold PC, IF/ID and ID/EX, insert a bubble into MEM
//    redirect   : taken branch / JAL / JALR resolved in EX
//                 -> flush IF/ID and ID/EX (2-cycle penalty, predict not-taken)

module hazard_unit
  import rv32_pkg::*;
(
  // ID stage
  input  logic       id_valid,
  input  logic [4:0] id_rs1,
  input  logic [4:0] id_rs2,
  input  logic       id_uses_rs1,
  input  logic       id_uses_rs2,

  // EX stage
  input  logic       ex_valid,
  input  logic [4:0] ex_rs1,
  input  logic [4:0] ex_rs2,
  input  logic [4:0] ex_rd,
  input  logic       ex_reg_write,
  input  logic       ex_mem_read,
  input  logic       ex_md_stall,
  input  logic       ex_redirect,

  // MEM stage
  input  logic       mem_valid,
  input  logic [4:0] mem_rd,
  input  logic       mem_reg_write,

  // WB stage
  input  logic       wb_valid,
  input  logic [4:0] wb_rd,
  input  logic       wb_reg_write,

  output fwd_e       fwd_a,
  output fwd_e       fwd_b,

  output logic       stall_if,     // hold PC
  output logic       stall_id,     // hold IF/ID
  output logic       stall_ex,     // hold ID/EX
  output logic       flush_id,     // IF/ID <- bubble
  output logic       flush_ex,     // ID/EX <- bubble
  output logic       flush_mem,    // EX/MEM <- bubble
  output logic       load_use      // for performance counters
);

  function automatic fwd_e pick(input logic [4:0] rs);
    if (rs == 5'd0)
      return FWD_NONE;
    else if (mem_valid && mem_reg_write && mem_rd == rs)
      return FWD_MEM;
    else if (wb_valid && wb_reg_write && wb_rd == rs)
      return FWD_WB;
    else
      return FWD_NONE;
  endfunction

  assign fwd_a = pick(ex_rs1);
  assign fwd_b = pick(ex_rs2);

  assign load_use = id_valid && ex_valid && ex_mem_read && ex_reg_write && ex_rd != 5'd0 &&
                    ((id_uses_rs1 && id_rs1 == ex_rd) ||
                     (id_uses_rs2 && id_rs2 == ex_rd));

  always_comb begin
    stall_if  = 1'b0;
    stall_id  = 1'b0;
    stall_ex  = 1'b0;
    flush_id  = 1'b0;
    flush_ex  = 1'b0;
    flush_mem = 1'b0;

    if (ex_md_stall) begin
      // EX is busy: freeze everything before it, drain everything after it
      stall_if  = 1'b1;
      stall_id  = 1'b1;
      stall_ex  = 1'b1;
      flush_mem = 1'b1;
    end
    else if (ex_redirect) begin
      // wrong-path instructions in IF/ID and ID/EX are discarded
      flush_id = 1'b1;
      flush_ex = 1'b1;
    end
    else if (load_use) begin
      stall_if = 1'b1;
      stall_id = 1'b1;
      flush_ex = 1'b1;
    end
  end

endmodule
