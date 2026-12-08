`timescale 1ns / 1ps

// 32 x 32 register file, two read ports, one write port.
// A write in WB is bypassed to the ID read ports in the same cycle, so an
// instruction three stages behind its producer needs no forwarding or stall.

module regfile (
  input  logic        clk,
  input  logic        rst_n,

  input  logic [4:0]  rs1_addr,
  output logic [31:0] rs1_data,
  input  logic [4:0]  rs2_addr,
  output logic [31:0] rs2_data,

  input  logic        we,
  input  logic [4:0]  rd_addr,
  input  logic [31:0] rd_data
);

  logic [31:0] regs [1:31];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int i = 1; i < 32; i++) regs[i] <= '0;
    end
    else if (we && rd_addr != 5'd0) begin
      regs[rd_addr] <= rd_data;
    end
  end

  function automatic logic [31:0] read(input logic [4:0] a);
    if (a == 5'd0)                   return '0;
    else if (we && rd_addr == a)     return rd_data;   // write-through bypass
    else                             return regs[a];
  endfunction

  assign rs1_data = read(rs1_addr);
  assign rs2_data = read(rs2_addr);

endmodule
