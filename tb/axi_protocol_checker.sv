`timescale 1ns / 1ps

// AXI4 protocol checker (shared with the AXI4 UVM verification project).
// Independent of any testbench
// environment: it flags a rule violation at the cycle it happens, whoever
// caused it (master or slave).

module axi_protocol_checker #(parameter int ID_W = 4) (
  input logic            aclk,
  input logic            aresetn,
  input logic [ID_W-1:0] awid,
  input logic [31:0]     awaddr,
  input logic [7:0]      awlen,
  input logic [2:0]      awsize,
  input logic [1:0]      awburst,
  input logic            awvalid,
  input logic            awready,
  input logic [31:0]     wdata,
  input logic [3:0]      wstrb,
  input logic            wlast,
  input logic            wvalid,
  input logic            wready,
  input logic [ID_W-1:0] bid,
  input logic [1:0]      bresp,
  input logic            bvalid,
  input logic            bready,
  input logic [ID_W-1:0] arid,
  input logic [31:0]     araddr,
  input logic [7:0]      arlen,
  input logic [2:0]      arsize,
  input logic [1:0]      arburst,
  input logic            arvalid,
  input logic            arready,
  input logic [ID_W-1:0] rid,
  input logic [31:0]     rdata,
  input logic [1:0]      rresp,
  input logic            rlast,
  input logic            rvalid,
  input logic            rready
);

  default clocking cb @(posedge aclk); endclocking
  default disable iff (!aresetn);

  // ---------------- handshake rules (A3.2.1) ----------------
  // once VALID is high it stays high, with stable payload, until READY

  a_aw_hold: assert property (awvalid && !awready |=> awvalid &&
                              $stable({awid, awaddr, awlen, awsize, awburst}))
    else $error("AXI: AW changed before AWREADY");
  a_w_hold:  assert property (wvalid && !wready |=> wvalid && $stable({wdata, wstrb, wlast}))
    else $error("AXI: W changed before WREADY");
  a_b_hold:  assert property (bvalid && !bready |=> bvalid && $stable({bid, bresp}))
    else $error("AXI: B changed before BREADY");
  a_ar_hold: assert property (arvalid && !arready |=> arvalid &&
                              $stable({arid, araddr, arlen, arsize, arburst}))
    else $error("AXI: AR changed before ARREADY");
  a_r_hold:  assert property (rvalid && !rready |=> rvalid && $stable({rid, rdata, rresp, rlast}))
    else $error("AXI: R changed before RREADY");

  // ---------------- request legality ----------------
  a_aw_burst: assert property (awvalid |-> awburst != 2'b11)
    else $error("AXI: reserved AWBURST");
  a_ar_burst: assert property (arvalid |-> arburst != 2'b11)
    else $error("AXI: reserved ARBURST");
  a_aw_size:  assert property (awvalid |-> awsize <= 3'd2)
    else $error("AXI: AWSIZE wider than the 32-bit bus");
  a_ar_size:  assert property (arvalid |-> arsize <= 3'd2)
    else $error("AXI: ARSIZE wider than the 32-bit bus");
  a_aw_wrap:  assert property (awvalid && awburst == 2'b10 |->
                               awlen inside {8'd1, 8'd3, 8'd7, 8'd15} &&
                               (awaddr & ((32'd1 << awsize) - 1)) == 0)
    else $error("AXI: illegal WRAP write burst");
  a_ar_wrap:  assert property (arvalid && arburst == 2'b10 |->
                               arlen inside {8'd1, 8'd3, 8'd7, 8'd15} &&
                               (araddr & ((32'd1 << arsize) - 1)) == 0)
    else $error("AXI: illegal WRAP read burst");
  a_aw_fixed: assert property (awvalid && awburst == 2'b00 |-> awlen <= 8'd15)
    else $error("AXI: FIXED write burst longer than 16");
  a_ar_fixed: assert property (arvalid && arburst == 2'b00 |-> arlen <= 8'd15)
    else $error("AXI: FIXED read burst longer than 16");

  function automatic logic crosses_4k(logic [31:0] a, logic [7:0] len, logic [2:0] size);
    logic [31:0] first, last;
    first = a & ~((32'd1 << size) - 1);
    last  = first + ((32'(len) + 1) << size) - 1;
    return first[31:12] != last[31:12];
  endfunction

  a_aw_4k: assert property (awvalid && awburst == 2'b01 |-> !crosses_4k(awaddr, awlen, awsize))
    else $error("AXI: INCR write burst crosses a 4 KB boundary");
  a_ar_4k: assert property (arvalid && arburst == 2'b01 |-> !crosses_4k(araddr, arlen, arsize))
    else $error("AXI: INCR read burst crosses a 4 KB boundary");

  // ---------------- no X on control while out of reset ----------------
  a_no_x_valid: assert property (!$isunknown({awvalid, wvalid, bvalid, arvalid, rvalid}))
    else $error("AXI: X on a VALID signal");

  // ---------------- burst-length bookkeeping ----------------
  // WLAST must mark the final beat of each write burst (data in AW order),
  // a B response needs a completed write burst, and RLAST must close each
  // read burst for its ID.

  int unsigned aw_lens[$];
  int unsigned w_count;
  int unsigned w_bursts_done, b_seen;
  int unsigned r_count [1 << ID_W];
  int unsigned ar_lens [1 << ID_W][$];

  always @(posedge aclk) begin
    if (!aresetn) begin
      aw_lens.delete();
      w_count       <= 0;
      w_bursts_done <= 0;
      b_seen        <= 0;
      for (int i = 0; i < (1 << ID_W); i++) begin
        r_count[i] <= 0;
        ar_lens[i].delete();
      end
    end
    else begin
      if (awvalid && awready) aw_lens.push_back(awlen);

      if (wvalid && wready) begin
        if (aw_lens.size() > 0) begin
          a_wlast: assert (wlast == (w_count == aw_lens[0]))
            else $error("AXI: WLAST=%0b on beat %0d, burst has %0d beats",
                        wlast, w_count, aw_lens[0] + 1);
        end
        if (wlast) begin
          w_count <= 0;
          w_bursts_done <= w_bursts_done + 1;
          if (aw_lens.size() > 0) void'(aw_lens.pop_front());
        end
        else w_count <= w_count + 1;
      end

      if (bvalid && bready) begin
        a_b_after_data: assert (b_seen < w_bursts_done)
          else $error("AXI: B response before the write data completed");
        b_seen <= b_seen + 1;
      end

      if (arvalid && arready) ar_lens[arid].push_back(arlen);

      if (rvalid && rready) begin
        a_r_known: assert (ar_lens[rid].size() > 0)
          else $error("AXI: read data for ID %0d with nothing outstanding", rid);
        if (ar_lens[rid].size() > 0) begin
          a_rlast: assert (rlast == (r_count[rid] == ar_lens[rid][0]))
            else $error("AXI: RLAST=%0b on beat %0d, burst has %0d beats",
                        rlast, r_count[rid], ar_lens[rid][0] + 1);
          if (r_count[rid] == ar_lens[rid][0]) begin
            r_count[rid] <= 0;
            void'(ar_lens[rid].pop_front());
          end
          else r_count[rid] <= r_count[rid] + 1;
        end
      end
    end
  end

  // ---------------- coverage of handshake situations ----------------
  c_aw_stall:  cover property (awvalid && !awready ##1 awvalid && awready);
  c_w_stall:   cover property (wvalid && !wready ##1 wvalid && wready);
  c_b_stall:   cover property (bvalid && !bready ##1 bvalid && bready);
  c_ar_stall:  cover property (arvalid && !arready ##1 arvalid && arready);
  c_r_stall:   cover property (rvalid && !rready ##1 rvalid && rready);
  c_aw_b2b:    cover property (awvalid && awready ##1 awvalid && awready);

endmodule
