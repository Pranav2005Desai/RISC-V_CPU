`timescale 1ns / 1ps

// Testbench for rv32_soc (core + L1 caches + AXI4).
//
//  - AXI4 memory model: 4 MiB at 0x8000_0000, first-beat latency of MEMLAT
//    cycles, then one beat per cycle (+MEMRAND adds random stalls on every
//    channel for verification runs)
//  - Halt when the core stores to `tohost`; then the data cache is flushed so
//    memory holds every write before the signature / memory dump is taken
//
// plusargs: as tb_top, plus
//   +MEMLAT=<n>            first-beat latency (default 20)
//   +MEMRAND               random READY/VALID stalls in the memory model
//   +MEMDUMP=<file> +DUMPBEGIN=<hex> +DUMPEND=<hex>   memory after flush

module tb_soc;

  localparam int          MEM_BYTES = 1 << 22;
  localparam logic [31:0] BASE      = 32'h8000_0000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;
  always #5 clk = ~clk;

  // ------------------------------------------------------------------
  // DUT
  // ------------------------------------------------------------------
  logic        flush = 1'b0, flush_done;
  logic        m_awid, m_awvalid, m_awready, m_wlast, m_wvalid, m_wready;
  logic [31:0] m_awaddr, m_wdata, m_araddr, m_rdata;
  logic [7:0]  m_awlen, m_arlen;
  logic [2:0]  m_awsize, m_arsize;
  logic [1:0]  m_awburst, m_arburst, m_bresp, m_rresp;
  logic [3:0]  m_wstrb;
  logic        m_bid, m_bvalid, m_bready;
  logic        m_arid, m_arvalid, m_arready;
  logic        m_rid, m_rlast, m_rvalid, m_rready;

  logic        ret_valid, ret_illegal, ret_misaligned;
  logic [31:0] ret_pc, ret_inst, ret_rd_wdata, ret_mem_addr, ret_mem_wdata;
  logic [4:0]  ret_rd;
  logic [3:0]  ret_mem_wmask;

`ifndef I_SETS
  `define I_SETS 64
`endif
`ifndef I_WAYS
  `define I_WAYS 2
`endif
`ifndef I_LINE
  `define I_LINE 4
`endif
`ifndef D_SETS
  `define D_SETS 128
`endif
`ifndef D_WAYS
  `define D_WAYS 2
`endif
`ifndef D_LINE
  `define D_LINE 4
`endif

  rv32_soc #(
    .RESET_PC (BASE),
    .I_SETS (`I_SETS), .I_WAYS (`I_WAYS), .I_LINE (`I_LINE),
    .D_SETS (`D_SETS), .D_WAYS (`D_WAYS), .D_LINE (`D_LINE)
  ) dut (.*);

  axi_protocol_checker #(.ID_W(1)) u_axi_check (
    .aclk (clk), .aresetn (rst_n),
    .awid (m_awid), .awaddr (m_awaddr), .awlen (m_awlen), .awsize (m_awsize),
    .awburst (m_awburst), .awvalid (m_awvalid), .awready (m_awready),
    .wdata (m_wdata), .wstrb (m_wstrb), .wlast (m_wlast), .wvalid (m_wvalid), .wready (m_wready),
    .bid (m_bid), .bresp (m_bresp), .bvalid (m_bvalid), .bready (m_bready),
    .arid (m_arid), .araddr (m_araddr), .arlen (m_arlen), .arsize (m_arsize),
    .arburst (m_arburst), .arvalid (m_arvalid), .arready (m_arready),
    .rid (m_rid), .rdata (m_rdata), .rresp (m_rresp), .rlast (m_rlast),
    .rvalid (m_rvalid), .rready (m_rready)
  );

  // ------------------------------------------------------------------
  // Memory
  // ------------------------------------------------------------------
  logic [7:0] mem [0:MEM_BYTES-1];

  function automatic logic [7:0] rd8(input logic [31:0] a);
    logic [31:0] off;
    off = a - BASE;
    return (off < MEM_BYTES) ? mem[off[21:0]] : 8'h00;
  endfunction

  function automatic logic [31:0] rd32(input logic [31:0] a);
    return {rd8(a + 3), rd8(a + 2), rd8(a + 1), rd8(a)};
  endfunction

  int unsigned lat;
  bit          memrand;

  // stall decision per channel and cycle (random mode only)
  function automatic bit stall();
    return memrand && ($urandom_range(3) == 0);
  endfunction

  // ---------------- read channel ----------------
  logic        r_busy;
  logic [31:0] r_addr;
  logic [8:0]  r_left;
  int unsigned r_wait;
  logic        r_id;
  logic        ar_gate, r_gate;

  assign m_arready = !r_busy && ar_gate;
  assign m_rvalid  = r_busy && (r_wait == 0) && r_gate;
  assign m_rdata   = rd32(r_addr);
  assign m_rresp   = 2'b00;
  assign m_rlast   = (r_left == 9'd1);
  assign m_rid     = r_id;

  always_ff @(posedge clk) begin
    ar_gate <= !stall();
    r_gate  <= (m_rvalid && !m_rready) ? 1'b1 : !stall();   // VALID must hold until READY
    if (!rst_n) begin
      r_busy <= 1'b0;
      r_wait <= 0;
      r_left <= '0;
      r_addr <= '0;
      r_id   <= 1'b0;
    end
    else if (m_arvalid && m_arready) begin
      r_busy <= 1'b1;
      r_addr <= m_araddr;
      r_left <= 9'(m_arlen) + 9'd1;
      r_id   <= m_arid;
      r_wait <= lat;
    end
    else if (r_busy) begin
      if (r_wait != 0) r_wait <= r_wait - 1;
      else if (m_rvalid && m_rready) begin
        r_addr <= r_addr + 4;
        r_left <= r_left - 9'd1;
        if (r_left == 9'd1) r_busy <= 1'b0;
      end
    end
  end

  // ---------------- write channels ----------------
  logic        w_busy;
  logic [31:0] w_addr;
  logic [8:0]  w_left;
  int unsigned w_wait;
  logic        w_id;
  logic        aw_gate, w_gate, b_gate;
  logic [31:0] w_off;

  assign m_awready = !w_busy && aw_gate;
  assign m_wready  = w_busy && (w_left != 0) && w_gate;
  assign m_bvalid  = w_busy && (w_left == 0) && (w_wait == 0) && b_gate;
  assign m_bresp   = 2'b00;
  assign m_bid     = w_id;
  assign w_off     = w_addr - BASE;

  always_ff @(posedge clk) begin
    aw_gate <= !stall();
    w_gate  <= !stall();
    b_gate  <= (m_bvalid && !m_bready) ? 1'b1 : !stall();
    if (!rst_n) begin
      w_busy <= 1'b0;
      w_left <= '0;
      w_wait <= 0;
      w_addr <= '0;
      w_id   <= 1'b0;
    end
    else if (m_awvalid && m_awready) begin
      w_busy <= 1'b1;
      w_addr <= m_awaddr;
      w_left <= 9'(m_awlen) + 9'd1;
      w_id   <= m_awid;
    end
    else if (w_busy) begin
      if (m_wvalid && m_wready) begin
        for (int i = 0; i < 4; i++)
          if (m_wstrb[i] && w_off < MEM_BYTES) mem[w_off + 32'(i)] <= m_wdata[8*i +: 8];
        w_addr <= w_addr + 4;
        w_left <= w_left - 9'd1;
        if (w_left == 9'd1) w_wait <= lat / 2;
      end
      else if (w_left == 0) begin
        if (w_wait != 0) w_wait <= w_wait - 1;
        else if (m_bvalid && m_bready) w_busy <= 1'b0;
      end
    end
  end

  always_ff @(posedge clk)
    if (rst_n && ((m_arvalid && m_arburst != 2'b01) || (m_awvalid && m_awburst != 2'b01)))
      $error("memory model: only INCR bursts are modelled");

  // ------------------------------------------------------------------
  // Retire trace and checks
  // ------------------------------------------------------------------
  string       hexfile, sigfile, tracefile, perffile, dumpfile;
  logic [31:0] tohost, sig_begin, sig_end, d_begin, d_end;
  int          max_cycles, cyc, ftrace, errors;
  bit          halted, tracing;

  logic [31:0] lane_mask;
  always_comb
    for (int i = 0; i < 4; i++) lane_mask[8*i +: 8] = {8{ret_mem_wmask[i]}};

  always @(posedge clk) begin
    if (rst_n && ret_valid && tracing) begin
      if (ftrace != 0)
        $fdisplay(ftrace, "%08h %08h %0d %08h %08h %1h %08h",
                  ret_pc, ret_inst, ret_rd, ret_rd_wdata,
                  ret_mem_addr, ret_mem_wmask, ret_mem_wdata & lane_mask);
      if (ret_illegal)    begin $display("ERROR: illegal instruction at %08h", ret_pc); errors++; end
      if (ret_misaligned) begin $display("ERROR: misaligned access at %08h", ret_pc);   errors++; end
    end
  end

  task automatic report_perf();
    int  f;
    real cpi;
    longint cycles, instret;
    cycles  = longint'(dut.u_core.perf_cycles);
    instret = longint'(dut.u_core.perf_instret);
    cpi     = (instret == 0) ? 0.0 : real'(cycles) / real'(instret);
    $display("cycles=%0d instret=%0d cpi=%0.3f ihit=%0d imiss=%0d dhit=%0d dmiss=%0d dwb=%0d istall=%0d dstall=%0d",
             cycles, instret, cpi,
             dut.u_icache.stat_hits, dut.u_icache.stat_misses,
             dut.u_dcache.stat_hits, dut.u_dcache.stat_misses, dut.u_dcache.stat_writebacks,
             dut.u_core.perf_imem_stall, dut.u_core.perf_dmem_stall);
    if (perffile != "") begin
      f = $fopen(perffile, "w");
      $fdisplay(f, "cycles %0d", cycles);
      $fdisplay(f, "instret %0d", instret);
      $fdisplay(f, "load_use %0d", dut.u_core.perf_load_use);
      $fdisplay(f, "div_stall %0d", dut.u_core.perf_div_stall);
      $fdisplay(f, "redirects %0d", dut.u_core.perf_redirects);
      $fdisplay(f, "branches %0d", dut.u_core.perf_branches);
      $fdisplay(f, "fwd_mem %0d", dut.u_core.perf_fwd_mem);
      $fdisplay(f, "fwd_wb %0d", dut.u_core.perf_fwd_wb);
      $fdisplay(f, "imem_stall %0d", dut.u_core.perf_imem_stall);
      $fdisplay(f, "dmem_stall %0d", dut.u_core.perf_dmem_stall);
      $fdisplay(f, "ic_hits %0d", dut.u_icache.stat_hits);
      $fdisplay(f, "ic_misses %0d", dut.u_icache.stat_misses);
      $fdisplay(f, "dc_hits %0d", dut.u_dcache.stat_hits);
      $fdisplay(f, "dc_misses %0d", dut.u_dcache.stat_misses);
      $fdisplay(f, "dc_writebacks %0d", dut.u_dcache.stat_writebacks);
      $fclose(f);
    end
  endtask

  initial begin
    errors   = 0;
    halted   = 1'b0;
    tracing  = 1'b1;
    ftrace   = 0;
    perffile = "";
    memrand  = $test$plusargs("MEMRAND");
    if (!$value$plusargs("MEMLAT=%d", lat)) lat = 20;

    for (int i = 0; i < MEM_BYTES; i++) mem[i] = 8'h00;

    if (!$value$plusargs("HEX=%s", hexfile))       $fatal(1, "+HEX= required");
    if (!$value$plusargs("TOHOST=%h", tohost))     $fatal(1, "+TOHOST= required");
    if (!$value$plusargs("MAXCYC=%d", max_cycles)) max_cycles = 5_000_000;
    if ($value$plusargs("TRACE=%s", tracefile))    ftrace = $fopen(tracefile, "w");
    void'($value$plusargs("PERF=%s", perffile));

    $readmemh(hexfile, mem);

    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;

    for (cyc = 0; cyc < max_cycles; cyc++) begin
      @(negedge clk);
      if (dut.u_core.dmem_we && dut.u_core.dmem_ready &&
          dut.u_core.dmem_addr == {tohost[31:2], 2'b00}) begin
        halted = 1'b1;
        repeat (2) @(negedge clk);   // let the tohost store retire and be traced
        tracing = 1'b0;
        break;
      end
    end

    if (halted) $display("HALT after %0d cycles", cyc);
    else begin
      $display("TIMEOUT after %0d cycles (pc=%08h)", cyc, dut.u_core.pc);
      errors++;
    end

    // write every dirty line back so memory is complete
    flush = 1'b1;
    for (int i = 0; i < 1_000_000 && !flush_done; i++) @(negedge clk);
    if (!flush_done) begin
      $display("ERROR: cache flush did not complete");
      errors++;
    end
    flush = 1'b0;

    if ($value$plusargs("SIG=%s", sigfile)) begin
      int f;
      if (!$value$plusargs("BEGIN=%h", sig_begin)) $fatal(1, "+BEGIN= required with +SIG");
      if (!$value$plusargs("END=%h", sig_end))     $fatal(1, "+END= required with +SIG");
      f = $fopen(sigfile, "w");
      for (logic [31:0] a = sig_begin; a < sig_end; a += 4) $fdisplay(f, "%08h", rd32(a));
      $fclose(f);
    end

    if ($value$plusargs("MEMDUMP=%s", dumpfile)) begin
      int f;
      if (!$value$plusargs("DUMPBEGIN=%h", d_begin)) $fatal(1, "+DUMPBEGIN= required");
      if (!$value$plusargs("DUMPEND=%h", d_end))     $fatal(1, "+DUMPEND= required");
      f = $fopen(dumpfile, "w");
      for (logic [31:0] a = d_begin; a < d_end; a += 4) $fdisplay(f, "%08h", rd32(a));
      $fclose(f);
    end

    report_perf();
    if (ftrace != 0) $fclose(ftrace);
    if (errors != 0) $display("FAIL: %0d error(s)", errors);
    $finish;
  end

endmodule
