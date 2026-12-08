`timescale 1ns / 1ps

// L1 cache: set-associative, write-back, write-allocate, true LRU, with an
// AXI4 master for refills and write-backs. Used for both the instruction
// cache (WRITABLE = 0, never dirty) and the data cache.
//
//  Core side:  request held until READY. A hit answers in the same cycle
//              (combinational lookup); a miss stalls until the line is in.
//  Miss:       pick a victim (an invalid way first, else the least recently
//              used); if it is dirty, write the whole line back (AW, W x N,
//              B), then refill the line with one INCR burst (AR, R x N).
//  Flush:      on request, write back every dirty line, then raise
//              FLUSH_DONE (used before reading memory from outside).
//
//  addr = | tag | index | word | byte |

module cache #(
  parameter int SETS       = 64,
  parameter int WAYS       = 2,
  parameter int LINE_WORDS = 4,
  parameter bit WRITABLE   = 1'b1,
  parameter bit AXI_ID     = 1'b0
)(
  input  logic        clk,
  input  logic        rst_n,

  // core side
  input  logic        req,
  input  logic        we,
  input  logic [31:0] addr,
  input  logic [3:0]  be,
  input  logic [31:0] wdata,
  output logic        ready,
  output logic [31:0] rdata,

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
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic        m_bid,      // one burst outstanding: IDs need no matching
  /* verilator lint_on UNUSEDSIGNAL */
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
  /* verilator lint_off UNUSEDSIGNAL */
  input  logic        m_rid,
  /* verilator lint_on UNUSEDSIGNAL */
  input  logic [31:0] m_rdata,
  input  logic [1:0]  m_rresp,
  input  logic        m_rlast,
  input  logic        m_rvalid,
  output logic        m_rready
);

  localparam int OFF_W = $clog2(LINE_WORDS * 4);
  localparam int IDX_W = $clog2(SETS);
  localparam int TAG_W = 32 - OFF_W - IDX_W;
  localparam int WRD_W = $clog2(LINE_WORDS);
  localparam int WAY_W = (WAYS > 1) ? $clog2(WAYS) : 1;

  // ------------------------------------------------------------------
  // Storage
  // ------------------------------------------------------------------
  logic [TAG_W-1:0] tags  [SETS][WAYS];
  logic             valid [SETS][WAYS];
  logic             dirty [SETS][WAYS];
  logic [WAY_W-1:0] age   [SETS][WAYS];    // 0 = most recently used
  logic [31:0]      data  [SETS][WAYS][LINE_WORDS];

  // ------------------------------------------------------------------
  // Lookup
  // ------------------------------------------------------------------
  logic [IDX_W-1:0] idx;
  logic [TAG_W-1:0] tag;
  logic [WRD_W-1:0] wsel;

  assign idx  = addr[OFF_W +: IDX_W];
  assign tag  = addr[31 -: TAG_W];
  assign wsel = addr[2 +: WRD_W];

  logic             hit;
  logic [WAY_W-1:0] hit_way;
  logic [WAY_W-1:0] victim;

  always_comb begin
    hit     = 1'b0;
    hit_way = '0;
    for (int w = 0; w < WAYS; w++)
      if (valid[idx][w] && tags[idx][w] == tag) begin
        hit     = 1'b1;
        hit_way = WAY_W'(w);
      end
  end

  // victim: first invalid way, otherwise the oldest (age == WAYS-1)
  always_comb begin
    logic found;
    victim = '0;
    found  = 1'b0;
    for (int w = 0; w < WAYS; w++)
      if (!found && !valid[idx][w]) begin
        victim = WAY_W'(w);
        found  = 1'b1;
      end
    if (!found)
      for (int w = 0; w < WAYS; w++)
        if (age[idx][w] == WAY_W'(WAYS - 1)) victim = WAY_W'(w);
  end

  // ------------------------------------------------------------------
  // Control
  // ------------------------------------------------------------------
  typedef enum logic [2:0] {
    IDLE, WB_AW, WB_W, WB_B, RF_AR, RF_R, FLUSH
  } state_e;

  state_e state;

  logic [IDX_W-1:0] m_idx;       // line being refilled
  logic [TAG_W-1:0] m_tag;
  logic [WAY_W-1:0] m_way;
  logic [IDX_W-1:0] wb_idx;      // line being written back
  logic [WAY_W-1:0] wb_way;
  logic [WRD_W-1:0] beat;
  logic             flushing;
  logic             flushed;
  logic [IDX_W-1:0] f_set;
  logic [WAY_W-1:0] f_way;

  // statistics (read by the testbench)
  logic [31:0] stat_hits, stat_misses, stat_writebacks;

  assign ready      = (state == IDLE) && req && hit && !flush;
  assign rdata      = data[idx][hit_way][wsel];
  assign flush_done = flushed;

  // AXI: one burst of one full line, 4 bytes per beat
  assign m_awid    = AXI_ID;
  assign m_awaddr  = {tags[wb_idx][wb_way], wb_idx, {OFF_W{1'b0}}};
  assign m_awlen   = 8'(LINE_WORDS - 1);
  assign m_awsize  = 3'd2;
  assign m_awburst = 2'b01;
  assign m_awvalid = (state == WB_AW);
  assign m_wdata   = data[wb_idx][wb_way][beat];
  assign m_wstrb   = 4'hF;
  assign m_wlast   = (beat == WRD_W'(LINE_WORDS - 1));
  assign m_wvalid  = (state == WB_W);
  assign m_bready  = (state == WB_B);

  assign m_arid    = AXI_ID;
  assign m_araddr  = {m_tag, m_idx, {OFF_W{1'b0}}};
  assign m_arlen   = 8'(LINE_WORDS - 1);
  assign m_arsize  = 3'd2;
  assign m_arburst = 2'b01;
  assign m_arvalid = (state == RF_AR);
  assign m_rready  = (state == RF_R);

  // make way `w` of set `s` the most recently used
  task automatic touch(input logic [IDX_W-1:0] s, input logic [WAY_W-1:0] w);
    for (int v = 0; v < WAYS; v++)
      if (age[s][v] < age[s][w]) age[s][v] <= age[s][v] + 1'b1;
    age[s][w] <= '0;
  endtask

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state    <= IDLE;
      m_idx    <= '0;
      m_tag    <= '0;
      m_way    <= '0;
      wb_idx   <= '0;
      wb_way   <= '0;
      beat     <= '0;
      flushing <= 1'b0;
      flushed  <= 1'b0;
      f_set    <= '0;
      f_way    <= '0;
      stat_hits       <= '0;
      stat_misses     <= '0;
      stat_writebacks <= '0;
      for (int s = 0; s < SETS; s++)
        for (int w = 0; w < WAYS; w++) begin
          valid[s][w] <= 1'b0;
          dirty[s][w] <= 1'b0;
          age[s][w]   <= WAY_W'(w);
        end
    end
    else begin
      if (!flush) flushed <= 1'b0;

      case (state)

        IDLE: begin
          if (flush && !flushed) begin
            flushing <= 1'b1;
            f_set    <= '0;
            f_way    <= '0;
            state    <= FLUSH;
          end
          else if (req && hit) begin
            stat_hits <= stat_hits + 1;
            touch(idx, hit_way);
            if (WRITABLE && we) begin
              for (int b = 0; b < 4; b++)
                if (be[b]) data[idx][hit_way][wsel][8*b +: 8] <= wdata[8*b +: 8];
              dirty[idx][hit_way] <= 1'b1;
            end
          end
          else if (req) begin
            stat_misses <= stat_misses + 1;
            m_idx  <= idx;
            m_tag  <= tag;
            m_way  <= victim;
            wb_idx <= idx;
            wb_way <= victim;
            beat   <= '0;
            state  <= (WRITABLE && valid[idx][victim] && dirty[idx][victim]) ? WB_AW : RF_AR;
          end
        end

        // ---------------- write-back of a dirty line ----------------
        WB_AW: if (m_awready) begin
          beat  <= '0;
          state <= WB_W;
        end

        WB_W: if (m_wready) begin
          beat <= beat + 1'b1;
          if (m_wlast) state <= WB_B;
        end

        WB_B: if (m_bvalid) begin
          dirty[wb_idx][wb_way] <= 1'b0;
          stat_writebacks <= stat_writebacks + 1;
          state <= flushing ? FLUSH : RF_AR;
        end

        // ---------------- refill ----------------
        RF_AR: if (m_arready) begin
          beat  <= '0;
          state <= RF_R;
        end

        RF_R: if (m_rvalid) begin
          data[m_idx][m_way][beat] <= m_rdata;
          beat <= beat + 1'b1;
          if (m_rlast) begin
            valid[m_idx][m_way] <= 1'b1;
            dirty[m_idx][m_way] <= 1'b0;
            tags[m_idx][m_way]  <= m_tag;
            touch(m_idx, m_way);
            state <= IDLE;
          end
        end

        // ---------------- flush: walk every line ----------------
        FLUSH: begin
          if (valid[f_set][f_way] && dirty[f_set][f_way]) begin
            wb_idx <= f_set;
            wb_way <= f_way;
            beat   <= '0;
            state  <= WB_AW;          // comes back here after B
          end
          else if (f_way == WAY_W'(WAYS - 1)) begin
            f_way <= '0;
            if (f_set == IDX_W'(SETS - 1)) begin
              flushing <= 1'b0;
              flushed  <= 1'b1;
              state    <= IDLE;
            end
            else f_set <= f_set + 1'b1;
          end
          else f_way <= f_way + 1'b1;
        end

        default: state <= IDLE;
      endcase
    end
  end

  // ------------------------------------------------------------------
  // Checks
  // ------------------------------------------------------------------
  // synthesis translate_off
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
    end
    else begin
      int n;
      n = 0;
      for (int w = 0; w < WAYS; w++)
        if (valid[idx][w] && tags[idx][w] == tag) n++;
      if (req && n > 1)
        $error("cache: address %08h hits in %0d ways", addr, n);
      if (state == RF_R && m_rvalid && m_rlast != (beat == WRD_W'(LINE_WORDS - 1)))
        $error("cache: RLAST on refill beat %0d of %0d", beat, LINE_WORDS);
      if (m_rvalid && m_rready && m_rresp != 2'b00)
        $error("cache: refill error response %0d", m_rresp);
      if (m_bvalid && m_bready && m_bresp != 2'b00)
        $error("cache: write-back error response %0d", m_bresp);
      if (!WRITABLE && req && we)
        $error("cache: write to a read-only cache");
    end
  end
  // synthesis translate_on

endmodule
