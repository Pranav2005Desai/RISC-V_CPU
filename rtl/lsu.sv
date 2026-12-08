`timescale 1ns / 1ps

// MEM-stage load/store alignment.
//  Store: place rs2 on the correct byte lanes and generate byte enables.
//  Load:  pick the addressed bytes from the 32-bit word and sign/zero extend.
// Misaligned accesses are flagged; this core has no trap to take, so the
// testbench and assertions treat them as errors.

module lsu (
  input  logic [2:0]  funct3,
  input  logic [1:0]  addr_lo,

  input  logic [31:0] store_data,
  output logic [31:0] wdata,
  output logic [3:0]  be,

  input  logic [31:0] rdata,
  output logic [31:0] load_data,

  output logic        misaligned
);

  always_comb begin
    case (funct3[1:0])
      2'b00:   misaligned = 1'b0;
      2'b01:   misaligned = addr_lo[0];
      default: misaligned = (addr_lo != 2'b00);
    endcase
  end

  // store
  always_comb begin
    case (funct3[1:0])
      2'b00: begin
        wdata = {4{store_data[7:0]}};
        be    = 4'b0001 << addr_lo;
      end
      2'b01: begin
        wdata = {2{store_data[15:0]}};
        be    = addr_lo[1] ? 4'b1100 : 4'b0011;
      end
      default: begin
        wdata = store_data;
        be    = 4'b1111;
      end
    endcase
  end

  // load
  logic [7:0]  byte_sel;
  logic [15:0] half_sel;

  assign byte_sel = rdata[8*addr_lo +: 8];
  assign half_sel = addr_lo[1] ? rdata[31:16] : rdata[15:0];

  always_comb begin
    case (funct3)
      3'b000:  load_data = {{24{byte_sel[7]}}, byte_sel};   // LB
      3'b001:  load_data = {{16{half_sel[15]}}, half_sel};  // LH
      3'b100:  load_data = {24'b0, byte_sel};               // LBU
      3'b101:  load_data = {16'b0, half_sel};               // LHU
      default: load_data = rdata;                           // LW
    endcase
  end

endmodule
