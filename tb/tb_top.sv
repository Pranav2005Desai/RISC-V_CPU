`timescale 1ns / 1ps

// System testbench for rv32_core.
//
//  - One byte-addressed memory at 0x8000_0000 shared by the instruction and
//    data ports (loaded from an objcopy -O verilog hex file)
//  - The program ends by storing to `tohost`
//  - Optional outputs: signature dump (riscv-arch-test), retire trace (compared
//    against the reference model), performance counter report
//
// plusargs:
//   +HEX=<file>             program image (required)
//   +TOHOST=<hex addr>      halt address (required)
//   +SIG=<file> +BEGIN=<hex> +END=<hex>   signature region to dump
//   +TRACE=<file>           retire trace
//   +PERF=<file>            performance counters
//   +MAXCYC=<n>             timeout (default 2,000,000)

module tb_top;

  localparam int          MEM_BYTES = 1 << 22;     // 4 MiB
  localparam logic [31:0] BASE      = 32'h8000_0000;

  logic clk = 1'b0;
  logic rst_n = 1'b0;

  always #5 clk = ~clk;

  // DUT

  logic [31:0] imem_addr, imem_rdata;
  logic        imem_ready = 1'b1;     // ideal memory: never stalls
  logic        dmem_ready = 1'b1;
  logic        dmem_re, dmem_we;
  logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
  logic [3:0]  dmem_be;

  logic        ret_valid, ret_illegal, ret_misaligned;
  logic [31:0] ret_pc, ret_inst, ret_rd_wdata, ret_mem_addr, ret_mem_wdata;
  logic [4:0]  ret_rd;
  logic [3:0]  ret_mem_wmask;

  rv32_core #(.RESET_PC(BASE)) dut (.*);

  // Memory model

  logic [7:0] mem [0:MEM_BYTES-1];

  function automatic logic [7:0] rd8(input logic [31:0] a);
    logic [31:0] off;
    off = a - BASE;
    return (off < MEM_BYTES) ? mem[off[21:0]] : 8'h00;
  endfunction

  function automatic logic [31:0] rd32(input logic [31:0] a);
    return {rd8(a + 3), rd8(a + 2), rd8(a + 1), rd8(a)};
  endfunction

  assign imem_rdata = rd32(imem_addr);
  assign dmem_rdata = rd32(dmem_addr);

  logic [31:0] woff;
  assign woff = dmem_addr - BASE;

  always_ff @(posedge clk) begin
    if (dmem_we && woff < MEM_BYTES) begin
      for (int i = 0; i < 4; i++)
        if (dmem_be[i]) mem[woff + 32'(i)] <= dmem_wdata[8*i +: 8];
    end
  end

  // Run control

  string       hexfile, sigfile, tracefile, perffile;
  logic [31:0] tohost, sig_begin, sig_end;
  int          max_cycles, cyc;
  int          ftrace;
  int          errors;
  bit          halted;

  // retire trace: pc inst rd rd_wdata mem_addr wmask masked_wdata
  logic [31:0] lane_mask;
  always_comb
    for (int i = 0; i < 4; i++) lane_mask[8*i +: 8] = {8{ret_mem_wmask[i]}};

  always @(posedge clk) begin
    if (rst_n && ret_valid) begin
      if (ftrace != 0)
        $fdisplay(ftrace, "%08h %08h %0d %08h %08h %1h %08h",
                  ret_pc, ret_inst, ret_rd, ret_rd_wdata,
                  ret_mem_addr, ret_mem_wmask, ret_mem_wdata & lane_mask);
      if (ret_illegal) begin
        $display("ERROR: illegal instruction %08h at %08h", ret_inst, ret_pc);
        errors++;
      end
      if (ret_misaligned) begin
        $display("ERROR: misaligned access at %08h (addr %08h)", ret_pc, ret_mem_addr);
        errors++;
      end
    end
  end

  task automatic dump_signature();
    int f;
    f = $fopen(sigfile, "w");
    for (logic [31:0] a = sig_begin; a < sig_end; a += 4)
      $fdisplay(f, "%08h", rd32(a));
    $fclose(f);
  endtask

  task automatic report_perf();
    int    f;
    real   cpi;
    longint cycles, instret;
    cycles  = longint'(dut.perf_cycles);
    instret = longint'(dut.perf_instret);
    cpi     = (instret == 0) ? 0.0 : real'(cycles) / real'(instret);
    $display("cycles=%0d instret=%0d cpi=%0.3f load_use=%0d div_stall=%0d redirects=%0d branches=%0d fwd_mem=%0d fwd_wb=%0d",
             cycles, instret, cpi, dut.perf_load_use, dut.perf_div_stall,
             dut.perf_redirects, dut.perf_branches, dut.perf_fwd_mem, dut.perf_fwd_wb);
    if (perffile != "") begin
      f = $fopen(perffile, "w");
      $fdisplay(f, "cycles %0d", cycles);
      $fdisplay(f, "instret %0d", instret);
      $fdisplay(f, "load_use %0d", dut.perf_load_use);
      $fdisplay(f, "div_stall %0d", dut.perf_div_stall);
      $fdisplay(f, "redirects %0d", dut.perf_redirects);
      $fdisplay(f, "branches %0d", dut.perf_branches);
      $fdisplay(f, "fwd_mem %0d", dut.perf_fwd_mem);
      $fdisplay(f, "fwd_wb %0d", dut.perf_fwd_wb);
      $fclose(f);
    end
  endtask

  initial begin
    errors = 0;
    halted = 1'b0;
    ftrace = 0;
    perffile = "";

    for (int i = 0; i < MEM_BYTES; i++) mem[i] = 8'h00;

    if (!$value$plusargs("HEX=%s", hexfile))      $fatal(1, "+HEX= required");
    if (!$value$plusargs("TOHOST=%h", tohost))    $fatal(1, "+TOHOST= required");
    if (!$value$plusargs("MAXCYC=%d", max_cycles)) max_cycles = 2_000_000;
    if ($value$plusargs("TRACE=%s", tracefile))   ftrace = $fopen(tracefile, "w");
    void'($value$plusargs("PERF=%s", perffile));

    $readmemh(hexfile, mem);

    repeat (3) @(posedge clk);
    @(negedge clk) rst_n = 1'b1;

    for (cyc = 0; cyc < max_cycles; cyc++) begin
      @(negedge clk);
      if (dmem_we && dmem_addr == {tohost[31:2], 2'b00}) begin
        halted = 1'b1;
        repeat (2) @(negedge clk);   // let the tohost store retire and be traced
        break;
      end
    end

    if (halted) $display("HALT after %0d cycles", cyc);
    else begin
      $display("TIMEOUT after %0d cycles (pc=%08h)", cyc, imem_addr);
      errors++;
    end

    if ($value$plusargs("SIG=%s", sigfile)) begin
      if (!$value$plusargs("BEGIN=%h", sig_begin)) $fatal(1, "+BEGIN= required with +SIG");
      if (!$value$plusargs("END=%h", sig_end))     $fatal(1, "+END= required with +SIG");
      dump_signature();
    end

    report_perf();
    if (ftrace != 0) $fclose(ftrace);

    if (errors != 0) $display("FAIL: %0d error(s)", errors);
    $finish;
  end

endmodule
