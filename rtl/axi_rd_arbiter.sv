`timescale 1ns / 1ps

// Two AXI4 read masters (I-cache, D-cache) onto one read port.
// Each cache has at most one refill outstanding, so the arbiter grants one
// burst at a time and holds the grant until RLAST. The data cache wins a tie:
// a data miss freezes the whole pipeline, an instruction miss only starves
// fetch.

module axi_rd_arbiter (
  input  logic        clk,
  input  logic        rst_n,

  // master 0: instruction cache
  input  logic        m0_arid,
  input  logic [31:0] m0_araddr,
  input  logic [7:0]  m0_arlen,
  input  logic [2:0]  m0_arsize,
  input  logic [1:0]  m0_arburst,
  input  logic        m0_arvalid,
  output logic        m0_arready,
  output logic        m0_rid,
  output logic [31:0] m0_rdata,
  output logic [1:0]  m0_rresp,
  output logic        m0_rlast,
  output logic        m0_rvalid,
  input  logic        m0_rready,

  // master 1: data cache
  input  logic        m1_arid,
  input  logic [31:0] m1_araddr,
  input  logic [7:0]  m1_arlen,
  input  logic [2:0]  m1_arsize,
  input  logic [1:0]  m1_arburst,
  input  logic        m1_arvalid,
  output logic        m1_arready,
  output logic        m1_rid,
  output logic [31:0] m1_rdata,
  output logic [1:0]  m1_rresp,
  output logic        m1_rlast,
  output logic        m1_rvalid,
  input  logic        m1_rready,

  // to memory
  output logic        s_arid,
  output logic [31:0] s_araddr,
  output logic [7:0]  s_arlen,
  output logic [2:0]  s_arsize,
  output logic [1:0]  s_arburst,
  output logic        s_arvalid,
  input  logic        s_arready,
  input  logic        s_rid,
  input  logic [31:0] s_rdata,
  input  logic [1:0]  s_rresp,
  input  logic        s_rlast,
  input  logic        s_rvalid,
  output logic        s_rready
);

  typedef enum logic [1:0] { IDLE, ADDR, DATA } state_e;
  state_e state;
  logic   grant;            // 0 = I-cache, 1 = D-cache

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state <= IDLE;
      grant <= 1'b0;
    end
    else begin
      case (state)
        IDLE: if (m1_arvalid || m0_arvalid) begin
          grant <= m1_arvalid;
          state <= ADDR;
        end
        ADDR: if (s_arready) state <= DATA;
        DATA: if (s_rvalid && s_rready && s_rlast) state <= IDLE;
        default: state <= IDLE;
      endcase
    end
  end

  // address channel of the granted master (grant is registered, so the
  // request seen by memory does not change while it waits for ARREADY)
  assign s_arid     = grant ? m1_arid    : m0_arid;
  assign s_araddr   = grant ? m1_araddr  : m0_araddr;
  assign s_arlen    = grant ? m1_arlen   : m0_arlen;
  assign s_arsize   = grant ? m1_arsize  : m0_arsize;
  assign s_arburst  = grant ? m1_arburst : m0_arburst;
  assign s_arvalid  = (state == ADDR);
  assign m0_arready = (state == ADDR) && !grant && s_arready;
  assign m1_arready = (state == ADDR) &&  grant && s_arready;

  // read data back to the granted master
  assign m0_rid    = s_rid;
  assign m1_rid    = s_rid;
  assign m0_rdata  = s_rdata;
  assign m1_rdata  = s_rdata;
  assign m0_rresp  = s_rresp;
  assign m1_rresp  = s_rresp;
  assign m0_rlast  = s_rlast;
  assign m1_rlast  = s_rlast;
  assign m0_rvalid = (state == DATA) && !grant && s_rvalid;
  assign m1_rvalid = (state == DATA) &&  grant && s_rvalid;
  assign s_rready  = (state == DATA) && (grant ? m1_rready : m0_rready);

endmodule
