`timescale 1ns / 1ps

// RV32M unit in the EX stage.
//
//  Multiply: single cycle. A 33x33 signed product covers MUL, MULH, MULHSU and
//            MULHU (operands are sign- or zero-extended by one bit).
//  Divide:   radix-2 restoring divider on operand magnitudes, one quotient bit
//            per cycle, signs fixed up at the end. Holds the pipeline (stall)
//            while busy. Divide-by-zero and signed overflow (INT_MIN / -1) are
//            answered in the first cycle without iterating, as the spec defines
//            their results directly.
//
//  Divide latency in EX: 1 (start) + 32 (iterate) + 1 (result) = 34 cycles.

module muldiv (
  input  logic        clk,
  input  logic        rst_n,

  input  logic        valid,     // EX holds an RV32M instruction
  input  logic        hold,      // pipeline frozen (memory stall): keep state
  input  logic [2:0]  funct3,
  input  logic [31:0] a,         // rs1 (after forwarding)
  input  logic [31:0] b,         // rs2 (after forwarding)

  output logic [31:0] result,
  output logic        stall      // hold the instruction in EX this cycle
);

  localparam logic [2:0] MUL  = 3'b000, MULH = 3'b001, MULHSU = 3'b010, MULHU = 3'b011,
                         DIV  = 3'b100, DIVU = 3'b101, REM    = 3'b110, REMU  = 3'b111;

  // ---------------- multiply ----------------

  logic        a_sign_ext, b_sign_ext;
  logic [63:0] product;

  assign a_sign_ext = (funct3 == MULH || funct3 == MULHSU) && a[31];
  assign b_sign_ext = (funct3 == MULH) && b[31];

  // Each operand is a 33-bit signed value, sign-extended to 64 bits. Only the
  // low 64 bits of the product are needed, so a 64x64 -> 64 multiply is exact.
  assign product = 64'($signed({{32{a_sign_ext}}, a}) * $signed({{32{b_sign_ext}}, b}));

  // ---------------- divide ----------------

  logic is_div, is_signed, div_by_zero, overflow, special;

  assign is_div      = funct3[2];
  assign is_signed   = !funct3[0];          // DIV, REM
  assign div_by_zero = (b == 32'd0);
  assign overflow    = is_signed && (a == 32'h8000_0000) && (b == 32'hFFFF_FFFF);
  assign special     = div_by_zero || overflow;

  logic [31:0] special_q, special_r;
  assign special_q = div_by_zero ? 32'hFFFF_FFFF : 32'h8000_0000;
  assign special_r = div_by_zero ? a             : 32'd0;

  typedef enum logic [1:0] { IDLE, BUSY, DONE } state_e;

  state_e      state;
  logic [5:0]  count;
  logic [31:0] divisor;
  logic [31:0] quo;          // dividend shifts out, quotient shifts in
  logic [31:0] rem;
  logic        neg_q, neg_r, want_rem;

  // one restoring step
  logic [32:0] rem_shift, rem_sub;
  assign rem_shift = {rem, quo[31]};
  assign rem_sub   = rem_shift - {1'b0, divisor};

  logic [31:0] a_mag, b_mag;
  assign a_mag = (is_signed && a[31]) ? -a : a;
  assign b_mag = (is_signed && b[31]) ? -b : b;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      state    <= IDLE;
      count    <= '0;
      divisor  <= '0;
      quo      <= '0;
      rem      <= '0;
      neg_q    <= 1'b0;
      neg_r    <= 1'b0;
      want_rem <= 1'b0;
    end
    else if (hold) begin
      // frozen by a memory stall: the instruction stays in EX, so keep
      // the divider exactly where it is (DONE must not fall back to IDLE)
    end
    else if (!valid) begin
      state <= IDLE;
    end
    else begin
      case (state)
        IDLE: if (is_div && !special) begin
          divisor  <= b_mag;
          quo      <= a_mag;
          rem      <= '0;
          count    <= 6'd32;
          neg_q    <= is_signed && (a[31] ^ b[31]);
          neg_r    <= is_signed && a[31];
          want_rem <= funct3[1];
          state    <= BUSY;
        end

        BUSY: begin
          if (!rem_sub[32]) begin        // remainder >= divisor
            rem <= rem_sub[31:0];
            quo <= {quo[30:0], 1'b1};
          end
          else begin
            rem <= rem_shift[31:0];
            quo <= {quo[30:0], 1'b0};
          end
          count <= count - 6'd1;
          if (count == 6'd1) state <= DONE;
        end

        DONE: state <= IDLE;              // EX advances this cycle

        default: state <= IDLE;
      endcase
    end
  end

  logic [31:0] div_result;
  always_comb begin
    if (want_rem) div_result = neg_r ? -rem : rem;
    else          div_result = neg_q ? -quo : quo;
  end

  // The operands are only guaranteed correct in the cycle the divide starts:
  // forwarding sources drain while EX is held. So the special-case check is
  // only made in IDLE, and the DONE cycle uses the latched result alone.
  assign stall = valid && is_div && ((state == IDLE && !special) || state == BUSY);

  always_comb begin
    case (funct3)
      MUL:                 result = product[31:0];
      MULH, MULHSU, MULHU: result = product[63:32];
      DIV, DIVU:           result = (state == DONE) ? div_result : special_q;
      REM, REMU:           result = (state == DONE) ? div_result : special_r;
      default:             result = '0;
    endcase
  end

endmodule
