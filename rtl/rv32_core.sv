`timescale 1ns / 1ps

// 5-stage in-order RV32IM pipeline: IF -> ID -> EX -> MEM -> WB
//
//  - Full forwarding into EX (EX/MEM and MEM/WB), register-file write-through
//  - 1-cycle load-use stall
//  - Branches and jumps resolved in EX, predict not-taken, 2-cycle flush
//  - Single-cycle multiplier, iterative divider that stalls EX
//  - Harvard memory interface with combinational read and a READY per port:
//    READY low on fetch inserts bubbles into ID; READY low on a load/store
//    in MEM freezes the whole pipeline until the access completes
//    (ideal memory: tie both READYs high)
//  - Retire port in WB (PC, instruction, register and memory effects) used by
//    the testbench to compare every retired instruction against a reference
//    model, plus performance counters

module rv32_core
  import rv32_pkg::*;
#(
  parameter logic [31:0] RESET_PC = 32'h8000_0000
)(
  input  logic        clk,
  input  logic        rst_n,

  // instruction memory
  output logic [31:0] imem_addr,
  input  logic [31:0] imem_rdata,
  input  logic        imem_ready,

  // data memory
  output logic        dmem_re,
  output logic        dmem_we,
  output logic [31:0] dmem_addr,
  output logic [3:0]  dmem_be,
  output logic [31:0] dmem_wdata,
  input  logic [31:0] dmem_rdata,
  input  logic        dmem_ready,

  // retire port (one instruction per cycle at most)
  output logic        ret_valid,
  output logic [31:0] ret_pc,
  output logic [31:0] ret_inst,
  output logic [4:0]  ret_rd,
  output logic [31:0] ret_rd_wdata,   // 0 when no register is written
  output logic [31:0] ret_mem_addr,
  output logic [3:0]  ret_mem_wmask,  // byte lanes written, 0 for non-stores
  output logic [31:0] ret_mem_wdata,
  output logic        ret_illegal,
  output logic        ret_misaligned
);

  // =====================================================================
  // Pipeline registers
  // =====================================================================

  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] inst;
  } if_id_t;

  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] inst;
    ctrl_t       ctrl;
    logic [4:0]  rs1;
    logic [4:0]  rs2;
    logic [4:0]  rd;
    logic [2:0]  funct3;
    logic [31:0] rs1_data;
    logic [31:0] rs2_data;
    logic [31:0] imm;
  } id_ex_t;

  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] inst;
    logic        reg_write;
    logic        mem_read;
    logic        mem_write;
    logic        illegal;
    logic [4:0]  rd;
    logic [2:0]  funct3;
    logic [31:0] result;       // ALU / link / mul-div result, or memory address
    logic [31:0] store_data;
  } ex_mem_t;

  typedef struct packed {
    logic        valid;
    logic [31:0] pc;
    logic [31:0] inst;
    logic        reg_write;
    logic        illegal;
    logic        misaligned;
    logic [4:0]  rd;
    logic [31:0] wb_data;
    logic [31:0] mem_addr;
    logic [3:0]  mem_wmask;
    logic [31:0] mem_wdata;
  } mem_wb_t;

  if_id_t  if_id;
  id_ex_t  id_ex;
  ex_mem_t ex_mem;
  mem_wb_t mem_wb;

  // hazard control
  fwd_e fwd_a, fwd_b;
  logic stall_if, stall_id, stall_ex;
  logic flush_id, flush_ex, flush_mem;
  logic load_use;

  // memory stall: a load/store in MEM is waiting for the data port
  logic freeze;

  // EX results needed by IF
  logic        ex_redirect;
  logic [31:0] ex_target;
  logic        md_stall;

  // =====================================================================
  // IF
  // =====================================================================

  logic [31:0] pc;
  logic [31:0] pc_next;

  always_comb begin
    if (freeze)                        pc_next = pc;
    else if (ex_redirect)              pc_next = ex_target;
    else if (stall_if || !imem_ready)  pc_next = pc;
    else                               pc_next = pc + 32'd4;
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) pc <= RESET_PC;
    else        pc <= pc_next;
  end

  assign imem_addr = pc;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      if_id <= '{valid: 1'b0, pc: '0, inst: NOP};
    end
    else if (freeze) begin
      // hold
    end
    else if (flush_id) begin
      if_id <= '{valid: 1'b0, pc: '0, inst: NOP};
    end
    else if (stall_id) begin
      // hold
    end
    else if (!imem_ready) begin
      if_id <= '{valid: 1'b0, pc: '0, inst: NOP};   // fetch miss: bubble
    end
    else begin
      if_id <= '{valid: 1'b1, pc: pc, inst: imem_rdata};
    end
  end

  // =====================================================================
  // ID
  // =====================================================================

  ctrl_t       id_ctrl;
  logic [31:0] id_imm;
  logic [4:0]  id_rs1, id_rs2, id_rd;
  logic [31:0] id_rs1_data, id_rs2_data;

  assign id_rs1 = if_id.inst[19:15];
  assign id_rs2 = if_id.inst[24:20];
  assign id_rd  = if_id.inst[11:7];

  decoder u_decoder (
    .inst (if_id.inst),
    .ctrl (id_ctrl),
    .imm  (id_imm)
  );

  logic        wb_we;
  assign wb_we = mem_wb.valid && mem_wb.reg_write;

  regfile u_regfile (
    .clk      (clk),
    .rst_n    (rst_n),
    .rs1_addr (id_rs1),
    .rs1_data (id_rs1_data),
    .rs2_addr (id_rs2),
    .rs2_data (id_rs2_data),
    .we       (wb_we),
    .rd_addr  (mem_wb.rd),
    .rd_data  (mem_wb.wb_data)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      id_ex <= '0;
      id_ex.ctrl <= CTRL_NOP;
    end
    else if (freeze) begin
      // hold
    end
    else if (flush_ex) begin
      id_ex.valid <= 1'b0;
      id_ex.ctrl  <= CTRL_NOP;
      id_ex.inst  <= NOP;
    end
    else if (!stall_ex) begin
      id_ex.valid    <= if_id.valid;
      id_ex.pc       <= if_id.pc;
      id_ex.inst     <= if_id.inst;
      id_ex.ctrl     <= if_id.valid ? id_ctrl : CTRL_NOP;
      id_ex.rs1      <= id_rs1;
      id_ex.rs2      <= id_rs2;
      id_ex.rd       <= id_rd;
      id_ex.funct3   <= if_id.inst[14:12];
      id_ex.rs1_data <= id_rs1_data;
      id_ex.rs2_data <= id_rs2_data;
      id_ex.imm      <= id_imm;
    end
  end

  // =====================================================================
  // EX
  // =====================================================================

  logic [31:0] ex_a, ex_b;          // forwarded rs1 / rs2
  logic [31:0] alu_a, alu_b, alu_y;
  logic [31:0] md_result;
  logic        br_taken;
  logic [31:0] ex_result;

  always_comb begin
    case (fwd_a)
      FWD_MEM: ex_a = ex_mem.result;
      FWD_WB:  ex_a = mem_wb.wb_data;
      default: ex_a = id_ex.rs1_data;
    endcase
    case (fwd_b)
      FWD_MEM: ex_b = ex_mem.result;
      FWD_WB:  ex_b = mem_wb.wb_data;
      default: ex_b = id_ex.rs2_data;
    endcase
  end

  always_comb begin
    case (id_ex.ctrl.a_sel)
      A_PC:    alu_a = id_ex.pc;
      A_ZERO:  alu_a = 32'd0;
      default: alu_a = ex_a;
    endcase
  end

  assign alu_b = id_ex.ctrl.b_imm ? id_ex.imm : ex_b;

  alu u_alu (
    .a  (alu_a),
    .b  (alu_b),
    .op (id_ex.ctrl.alu_op),
    .y  (alu_y)
  );

  branch_unit u_branch (
    .funct3 (id_ex.funct3),
    .rs1    (ex_a),
    .rs2    (ex_b),
    .taken  (br_taken)
  );

  muldiv u_muldiv (
    .clk    (clk),
    .rst_n  (rst_n),
    .valid  (id_ex.valid && id_ex.ctrl.is_md),
    .hold   (freeze),
    .funct3 (id_ex.funct3),
    .a      (ex_a),
    .b      (ex_b),
    .result (md_result),
    .stall  (md_stall)
  );

  // JAL, JALR and branch targets all come from the ALU (PC+imm or rs1+imm).
  // JALR clears bit 0 as the spec requires; for the others it is already 0.
  assign ex_target   = {alu_y[31:1], 1'b0};
  assign ex_redirect = id_ex.valid &&
                       (id_ex.ctrl.is_jal || id_ex.ctrl.is_jalr ||
                        (id_ex.ctrl.is_branch && br_taken));

  always_comb begin
    case (id_ex.ctrl.wb_sel)
      WB_PC4:  ex_result = id_ex.pc + 32'd4;
      WB_MD:   ex_result = md_result;
      default: ex_result = alu_y;        // ALU result, or load/store address
    endcase
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      ex_mem <= '0;
    end
    else if (freeze) begin
      // hold
    end
    else if (flush_mem) begin
      ex_mem.valid     <= 1'b0;
      ex_mem.reg_write <= 1'b0;
      ex_mem.mem_read  <= 1'b0;
      ex_mem.mem_write <= 1'b0;
    end
    else begin
      ex_mem.valid      <= id_ex.valid;
      ex_mem.pc         <= id_ex.pc;
      ex_mem.inst       <= id_ex.inst;
      ex_mem.reg_write  <= id_ex.valid && id_ex.ctrl.reg_write;
      ex_mem.mem_read   <= id_ex.valid && id_ex.ctrl.mem_read;
      ex_mem.mem_write  <= id_ex.valid && id_ex.ctrl.mem_write;
      ex_mem.illegal    <= id_ex.valid && id_ex.ctrl.illegal;
      ex_mem.rd         <= id_ex.rd;
      ex_mem.funct3     <= id_ex.funct3;
      ex_mem.result     <= ex_result;
      ex_mem.store_data <= ex_b;
    end
  end

  // =====================================================================
  // MEM
  // =====================================================================

  logic [31:0] load_data;
  logic        mem_misaligned;
  logic [3:0]  store_be;

  lsu u_lsu (
    .funct3     (ex_mem.funct3),
    .addr_lo    (ex_mem.result[1:0]),
    .store_data (ex_mem.store_data),
    .wdata      (dmem_wdata),
    .be         (store_be),
    .rdata      (dmem_rdata),
    .load_data  (load_data),
    .misaligned (mem_misaligned)
  );

  assign dmem_addr = {ex_mem.result[31:2], 2'b00};
  assign dmem_re   = ex_mem.valid && ex_mem.mem_read;
  assign dmem_we   = ex_mem.valid && ex_mem.mem_write;
  assign dmem_be   = dmem_we ? store_be : 4'b0000;

  assign freeze = (dmem_re || dmem_we) && !dmem_ready;

  // MEM/WB is held during a freeze too, so its value stays available for
  // forwarding; wb_fresh makes sure each instruction retires only once.
  logic wb_fresh;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      mem_wb   <= '0;
      wb_fresh <= 1'b0;
    end
    else if (freeze) begin
      wb_fresh <= 1'b0;
    end
    else begin
      wb_fresh          <= 1'b1;
      mem_wb.valid      <= ex_mem.valid;
      mem_wb.pc         <= ex_mem.pc;
      mem_wb.inst       <= ex_mem.inst;
      mem_wb.reg_write  <= ex_mem.valid && ex_mem.reg_write;
      mem_wb.illegal    <= ex_mem.illegal;
      mem_wb.misaligned <= ex_mem.valid && (ex_mem.mem_read || ex_mem.mem_write) &&
                           mem_misaligned;
      mem_wb.rd         <= ex_mem.rd;
      mem_wb.wb_data    <= ex_mem.mem_read ? load_data : ex_mem.result;
      mem_wb.mem_addr   <= (ex_mem.mem_read || ex_mem.mem_write) ? ex_mem.result : 32'd0;
      mem_wb.mem_wmask  <= dmem_be;
      mem_wb.mem_wdata  <= dmem_we ? dmem_wdata : 32'd0;
    end
  end

  // =====================================================================
  // WB / retire
  // =====================================================================

  assign ret_valid      = mem_wb.valid && wb_fresh;
  assign ret_pc         = mem_wb.pc;
  assign ret_inst       = mem_wb.inst;
  assign ret_rd         = mem_wb.reg_write ? mem_wb.rd : 5'd0;
  assign ret_rd_wdata   = (mem_wb.reg_write && mem_wb.rd != 5'd0) ? mem_wb.wb_data : 32'd0;
  assign ret_mem_addr   = mem_wb.mem_addr;
  assign ret_mem_wmask  = mem_wb.mem_wmask;
  assign ret_mem_wdata  = mem_wb.mem_wdata;
  assign ret_illegal    = mem_wb.illegal;
  assign ret_misaligned = mem_wb.misaligned;

  // =====================================================================
  // Hazard unit
  // =====================================================================

  hazard_unit u_hazard (
    .id_valid      (if_id.valid),
    .id_rs1        (id_rs1),
    .id_rs2        (id_rs2),
    .id_uses_rs1   (id_ctrl.uses_rs1),
    .id_uses_rs2   (id_ctrl.uses_rs2),
    .ex_valid      (id_ex.valid),
    .ex_rs1        (id_ex.rs1),
    .ex_rs2        (id_ex.rs2),
    .ex_rd         (id_ex.rd),
    .ex_reg_write  (id_ex.ctrl.reg_write),
    .ex_mem_read   (id_ex.ctrl.mem_read),
    .ex_md_stall   (md_stall),
    .ex_redirect   (ex_redirect),
    .mem_valid     (ex_mem.valid),
    .mem_rd        (ex_mem.rd),
    .mem_reg_write (ex_mem.reg_write),
    .wb_valid      (mem_wb.valid),
    .wb_rd         (mem_wb.rd),
    .wb_reg_write  (mem_wb.reg_write),
    .fwd_a         (fwd_a),
    .fwd_b         (fwd_b),
    .stall_if      (stall_if),
    .stall_id      (stall_id),
    .stall_ex      (stall_ex),
    .flush_id      (flush_id),
    .flush_ex      (flush_ex),
    .flush_mem     (flush_mem),
    .load_use      (load_use)
  );

  // =====================================================================
  // Performance counters
  // =====================================================================

  logic [63:0] perf_cycles;
  logic [63:0] perf_instret;
  logic [31:0] perf_load_use;     // cycles lost to load-use stalls
  logic [31:0] perf_div_stall;    // cycles EX was held by the divider
  logic [31:0] perf_redirects;    // taken branches + jumps (2 cycles each)
  logic [31:0] perf_branches;     // conditional branches executed
  logic [31:0] perf_fwd_mem;      // EX operands taken from EX/MEM
  logic [31:0] perf_fwd_wb;       // EX operands taken from MEM/WB
  logic [31:0] perf_imem_stall;   // cycles fetch was waiting (bubble into ID)
  logic [31:0] perf_dmem_stall;   // cycles the pipeline was frozen on a load/store

  logic ex_uses_a, ex_uses_b;
  assign ex_uses_a = id_ex.valid && id_ex.ctrl.uses_rs1;
  assign ex_uses_b = id_ex.valid && id_ex.ctrl.uses_rs2;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      perf_cycles    <= '0;
      perf_instret   <= '0;
      perf_load_use  <= '0;
      perf_div_stall <= '0;
      perf_redirects <= '0;
      perf_branches  <= '0;
      perf_fwd_mem   <= '0;
      perf_fwd_wb    <= '0;
      perf_imem_stall <= '0;
      perf_dmem_stall <= '0;
    end
    else begin
      perf_cycles <= perf_cycles + 64'd1;
      if (ret_valid) perf_instret <= perf_instret + 64'd1;

      if (freeze) begin
        perf_dmem_stall <= perf_dmem_stall + 32'd1;
      end
      else begin
        if (!imem_ready && !stall_if && !ex_redirect)
                                                    perf_imem_stall <= perf_imem_stall + 32'd1;
        if (load_use && !md_stall && !ex_redirect)  perf_load_use  <= perf_load_use + 32'd1;
        if (md_stall)                               perf_div_stall <= perf_div_stall + 32'd1;
        if (ex_redirect && !md_stall)               perf_redirects <= perf_redirects + 32'd1;
        if (id_ex.valid && id_ex.ctrl.is_branch && !md_stall)
                                                    perf_branches  <= perf_branches + 32'd1;
        if (!md_stall) begin
          perf_fwd_mem <= perf_fwd_mem + 32'(ex_uses_a && fwd_a == FWD_MEM)
                                       + 32'(ex_uses_b && fwd_b == FWD_MEM);
          perf_fwd_wb  <= perf_fwd_wb  + 32'(ex_uses_a && fwd_a == FWD_WB)
                                       + 32'(ex_uses_b && fwd_b == FWD_WB);
        end
      end
    end
  end

endmodule
