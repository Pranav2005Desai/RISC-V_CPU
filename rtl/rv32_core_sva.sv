`timescale 1ns / 1ps

// Pipeline-control assertions, bound into rv32_core (see bind at bottom).
// They check the invariants the hazard logic depends on, so a control bug
// fails at the cycle it happens rather than as a wrong register value later.

module rv32_core_sva
  import rv32_pkg::*;
(
  input logic        clk,
  input logic        rst_n,

  input logic [31:0] pc,
  input logic        if_id_valid,
  input logic        id_ex_valid,
  input logic        ex_uses_a,
  input logic        ex_uses_b,
  input logic        ex_mem_valid,
  input logic        ex_mem_mem_read,
  input fwd_e        fwd_a,
  input fwd_e        fwd_b,

  input logic        stall_if,
  input logic        stall_id,
  input logic        stall_ex,
  input logic        flush_id,
  input logic        flush_ex,
  input logic        load_use,
  input logic        md_stall,
  input logic        ex_redirect,
  input logic        freeze,

  input logic        dmem_re,
  input logic        dmem_we,

  input logic        ret_valid,
  input logic [31:0] ret_pc,
  input logic        ret_illegal,
  input logic        ret_misaligned
);

  default clocking cb @(posedge clk); endclocking
  default disable iff (!rst_n);

  // A load result is not ready in EX/MEM, so it must never be forwarded from
  // there; the load-use stall exists to guarantee this.
  a_no_fwd_load_a: assert property (
    ex_uses_a && fwd_a == FWD_MEM |-> !(ex_mem_valid && ex_mem_mem_read))
    else $error("SVA: load result forwarded from EX/MEM to rs1");

  a_no_fwd_load_b: assert property (
    ex_uses_b && fwd_b == FWD_MEM |-> !(ex_mem_valid && ex_mem_mem_read))
    else $error("SVA: load result forwarded from EX/MEM to rs2");

  // A redirect squashes both younger instructions.
  a_redirect_flush: assert property (
    ex_redirect && !md_stall && !freeze |=> !if_id_valid && !id_ex_valid)
    else $error("SVA: wrong-path instruction survived a redirect");

  // A load-use stall leaves a bubble in EX.
  a_load_use_bubble: assert property (
    load_use && !md_stall && !ex_redirect && !freeze |=> !id_ex_valid)
    else $error("SVA: no bubble after load-use stall");

  // A stalled PC stays put unless it is being redirected.
  a_pc_hold: assert property (
    (stall_if && !ex_redirect) || freeze |=> pc == $past(pc))
    else $error("SVA: PC moved during a stall");

  // The divider always finishes: at most 33 consecutive stall cycles.
  a_div_bounded: assert property (
    md_stall && !freeze |-> ##[1:34] (!md_stall || freeze))
    else $error("SVA: divider stall did not end");

  // Never hold and flush the same pipeline register.
  a_ctrl_exclusive: assert property (
    !(stall_id && flush_id) && !(stall_ex && flush_ex))
    else $error("SVA: stall and flush on the same register");

  a_mem_exclusive: assert property (!(dmem_re && dmem_we))
    else $error("SVA: read and write in the same cycle");

  // Fetch is word aligned (no compressed instructions).
  a_pc_aligned: assert property (pc[1:0] == 2'b00)
    else $error("SVA: misaligned PC 0x%08h", pc);

  a_ret_legal: assert property (ret_valid |-> !ret_illegal)
    else $error("SVA: illegal instruction retired at 0x%08h", ret_pc);

  a_ret_aligned: assert property (ret_valid |-> !ret_misaligned)
    else $error("SVA: misaligned access retired at 0x%08h", ret_pc);

  // Coverage of the hazard scenarios the pipeline must handle
  c_load_use:  cover property (load_use && !md_stall && !ex_redirect);
  c_fwd_mem_a: cover property (ex_uses_a && fwd_a == FWD_MEM);
  c_fwd_wb_b:  cover property (ex_uses_b && fwd_b == FWD_WB);
  c_redirect:  cover property (ex_redirect);
  c_div_stall: cover property (md_stall ##1 !md_stall);
  c_stall_if:  cover property (stall_if);
  c_freeze:    cover property (freeze ##1 !freeze);

endmodule

bind rv32_core rv32_core_sva u_sva (
  .clk             (clk),
  .rst_n           (rst_n),
  .pc              (pc),
  .if_id_valid     (if_id.valid),
  .id_ex_valid     (id_ex.valid),
  .ex_uses_a       (ex_uses_a),
  .ex_uses_b       (ex_uses_b),
  .ex_mem_valid    (ex_mem.valid),
  .ex_mem_mem_read (ex_mem.mem_read),
  .fwd_a           (fwd_a),
  .fwd_b           (fwd_b),
  .stall_if        (stall_if),
  .stall_id        (stall_id),
  .stall_ex        (stall_ex),
  .flush_id        (flush_id),
  .flush_ex        (flush_ex),
  .load_use        (load_use),
  .md_stall        (md_stall),
  .ex_redirect     (ex_redirect),
  .freeze          (freeze),
  .dmem_re         (dmem_re),
  .dmem_we         (dmem_we),
  .ret_valid       (ret_valid),
  .ret_pc          (ret_pc),
  .ret_illegal     (ret_illegal),
  .ret_misaligned  (ret_misaligned)
);
