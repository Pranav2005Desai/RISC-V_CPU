`timescale 1ns / 1ps

// RV32IM pipeline with L1 instruction and data caches and one AXI4 master
// port to memory.
//
//   rv32_core --imem--> icache --AR/R--+
//             --dmem--> dcache --AR/R--+--> axi_rd_arbiter --> AXI4 read
//                              --AW/W/B------------------------> AXI4 write

module rv32_soc #(
  parameter logic [31:0] RESET_PC  = 32'h8000_0000,
  parameter int          I_SETS    = 64,
  parameter int          I_WAYS    = 2,
  parameter int          I_LINE    = 4,    // words per line
  parameter int          D_SETS    = 128,
  parameter int          D_WAYS    = 2,
  parameter int          D_LINE    = 4
)(
  input  logic        clk,
  input  logic        rst_n,

  // write back all dirty data-cache lines (used before memory is inspected)
  input  logic        flush,
  output logic        flush_done,

  // AXI4 master
  output logic        m_awid,
  output logic [31:0] m_awaddr,
  output logic [7:0]  m_awlen,
  output logic [2:0]  m_awsize,
  output logic [1:0]  m_awburst,
  output logic        m_awvalid,
  input  logic        m_awready,
  output logic [31:0] m_wdata,
  output logic [3:0]  m_wstrb,
  output logic        m_wlast,
  output logic        m_wvalid,
  input  logic        m_wready,
  input  logic        m_bid,
  input  logic [1:0]  m_bresp,
  input  logic        m_bvalid,
  output logic        m_bready,
  output logic        m_arid,
  output logic [31:0] m_araddr,
  output logic [7:0]  m_arlen,
  output logic [2:0]  m_arsize,
  output logic [1:0]  m_arburst,
  output logic        m_arvalid,
  input  logic        m_arready,
  input  logic        m_rid,
  input  logic [31:0] m_rdata,
  input  logic [1:0]  m_rresp,
  input  logic        m_rlast,
  input  logic        m_rvalid,
  output logic        m_rready,

  // retire port (see rv32_core)
  output logic        ret_valid,
  output logic [31:0] ret_pc,
  output logic [31:0] ret_inst,
  output logic [4:0]  ret_rd,
  output logic [31:0] ret_rd_wdata,
  output logic [31:0] ret_mem_addr,
  output logic [3:0]  ret_mem_wmask,
  output logic [31:0] ret_mem_wdata,
  output logic        ret_illegal,
  output logic        ret_misaligned
);

  // core <-> caches
  logic [31:0] imem_addr, imem_rdata;
  logic        imem_ready;
  logic        dmem_re, dmem_we, dmem_ready;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
  logic [3:0]  dmem_be;

  rv32_core #(.RESET_PC(RESET_PC)) u_core (
    .clk, .rst_n,
    .imem_addr, .imem_rdata, .imem_ready,
    .dmem_re, .dmem_we, .dmem_addr, .dmem_be, .dmem_wdata, .dmem_rdata, .dmem_ready,
    .ret_valid, .ret_pc, .ret_inst, .ret_rd, .ret_rd_wdata,
    .ret_mem_addr, .ret_mem_wmask, .ret_mem_wdata, .ret_illegal, .ret_misaligned
  );

  // caches' read channels, before arbitration
  logic        i_arid, d_arid, i_rid, d_rid;
  logic [31:0] i_araddr, d_araddr, i_rdata, d_rdata;
  logic [7:0]  i_arlen, d_arlen;
  logic [2:0]  i_arsize, d_arsize;
  logic [1:0]  i_arburst, d_arburst, i_rresp, d_rresp;
  logic        i_arvalid, d_arvalid, i_arready, d_arready;
  logic        i_rlast, d_rlast, i_rvalid, d_rvalid, i_rready, d_rready;

  // the instruction cache never writes: its write channel is left unconnected
  /* verilator lint_off PINCONNECTEMPTY */
  cache #(.SETS(I_SETS), .WAYS(I_WAYS), .LINE_WORDS(I_LINE),
          .WRITABLE(1'b0), .AXI_ID(1'b0)) u_icache (
    .clk, .rst_n,
    .req   (1'b1),
    .we    (1'b0),
    .addr  (imem_addr),
    .be    (4'b0000),
    .wdata (32'd0),
    .ready (imem_ready),
    .rdata (imem_rdata),
    .flush (1'b0),
    .flush_done (),
    .m_awid (), .m_awaddr (), .m_awlen (), .m_awsize (), .m_awburst (),
    .m_awvalid (), .m_awready (1'b0),
    .m_wdata (), .m_wstrb (), .m_wlast (), .m_wvalid (), .m_wready (1'b0),
    .m_bid (1'b0), .m_bresp (2'b00), .m_bvalid (1'b0), .m_bready (),
    .m_arid (i_arid), .m_araddr (i_araddr), .m_arlen (i_arlen), .m_arsize (i_arsize),
    .m_arburst (i_arburst), .m_arvalid (i_arvalid), .m_arready (i_arready),
    .m_rid (i_rid), .m_rdata (i_rdata), .m_rresp (i_rresp), .m_rlast (i_rlast),
    .m_rvalid (i_rvalid), .m_rready (i_rready)
  );
  /* verilator lint_on PINCONNECTEMPTY */

  cache #(.SETS(D_SETS), .WAYS(D_WAYS), .LINE_WORDS(D_LINE),
          .WRITABLE(1'b1), .AXI_ID(1'b1)) u_dcache (
    .clk, .rst_n,
    .req   (dmem_re || dmem_we),
    .we    (dmem_we),
    .addr  (dmem_addr),
    .be    (dmem_be),
    .wdata (dmem_wdata),
    .ready (dmem_ready),
    .rdata (dmem_rdata),
    .flush (flush),
    .flush_done (flush_done),
    .m_awid, .m_awaddr, .m_awlen, .m_awsize, .m_awburst, .m_awvalid, .m_awready,
    .m_wdata, .m_wstrb, .m_wlast, .m_wvalid, .m_wready,
    .m_bid, .m_bresp, .m_bvalid, .m_bready,
    .m_arid (d_arid), .m_araddr (d_araddr), .m_arlen (d_arlen), .m_arsize (d_arsize),
    .m_arburst (d_arburst), .m_arvalid (d_arvalid), .m_arready (d_arready),
    .m_rid (d_rid), .m_rdata (d_rdata), .m_rresp (d_rresp), .m_rlast (d_rlast),
    .m_rvalid (d_rvalid), .m_rready (d_rready)
  );

  axi_rd_arbiter u_arb (
    .clk, .rst_n,
    .m0_arid (i_arid), .m0_araddr (i_araddr), .m0_arlen (i_arlen), .m0_arsize (i_arsize),
    .m0_arburst (i_arburst), .m0_arvalid (i_arvalid), .m0_arready (i_arready),
    .m0_rid (i_rid), .m0_rdata (i_rdata), .m0_rresp (i_rresp), .m0_rlast (i_rlast),
    .m0_rvalid (i_rvalid), .m0_rready (i_rready),
    .m1_arid (d_arid), .m1_araddr (d_araddr), .m1_arlen (d_arlen), .m1_arsize (d_arsize),
    .m1_arburst (d_arburst), .m1_arvalid (d_arvalid), .m1_arready (d_arready),
    .m1_rid (d_rid), .m1_rdata (d_rdata), .m1_rresp (d_rresp), .m1_rlast (d_rlast),
    .m1_rvalid (d_rvalid), .m1_rready (d_rready),
    .s_arid (m_arid), .s_araddr (m_araddr), .s_arlen (m_arlen), .s_arsize (m_arsize),
    .s_arburst (m_arburst), .s_arvalid (m_arvalid), .s_arready (m_arready),
    .s_rid (m_rid), .s_rdata (m_rdata), .s_rresp (m_rresp), .s_rlast (m_rlast),
    .s_rvalid (m_rvalid), .s_rready (m_rready)
  );

endmodule
