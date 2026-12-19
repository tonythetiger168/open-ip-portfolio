// SPDX-License-Identifier: Apache-2.0
// Interrupt_Controller: concurrent SVA and functional coverage. The checker
// recomputes from the core's state, with its own code, the highest pending
// ID of each CPU (priority, then lowest ID), the running priority and the
// signal condition, and checks against them every irq_out, every IAR and
// HPPIR read and every acknowledge; it decodes EOIR writes itself and checks
// which IDs become active or inactive, eoi_err, the pending latch update and
// the register writes.
`include "cov_macros.svh"
module Interrupt_Controller_sva #(parameter int NCPU = 2) (
  input logic            clk, rst_n,
  input logic            wen, ren,
  input logic [5:0]      waddr, raddr,
  input logic [31:0]     wdata, rdata,
  input logic [23:0]     irq_in,
  input logic [NCPU-1:0] irq_out,
  input logic            eoi_err,
  // internal state
  input logic            dist_en,
  input logic [31:0]     enable, pend, active,
  input logic [23:0]     cfg_spi, line_q, line_d,
  input logic [32*4-1:0] prio,
  input logic [32*NCPU-1:0] target,
  input logic [NCPU-1:0] cpu_en,
  input logic [NCPU*4-1:0] pmr
);
  `COV_CLOCKING(clk, !rst_n)
  localparam int OW = (NCPU > 1) ? $clog2(NCPU) : 1;
  // owner is read through the core hierarchy (its width depends on NCPU)
  wire [32*OW-1:0] own = Interrupt_Controller_top.owner;

  function automatic logic [3:0] pr(input int i);
    pr = prio[4 * i +: 4];
  endfunction
  logic [31:0] pe;                    // pending, as the checker sees it
  assign pe = pend | {line_q & ~cfg_spi, 8'h00};

  // ---------------- per-CPU selection, recomputed ----------------
  logic [NCPU-1:0] c_v, c_sig;
  logic [4:0]      c_id [0:NCPU-1];
  int              c_rp [0:NCPU-1];
  int              c_nact [0:NCPU-1];
  int              c_nties [0:NCPU-1];
  always_comb begin
    for (int c = 0; c < NCPU; c++) begin
      int best;
      best = 99; c_v[c] = 0; c_id[c] = 0; c_rp[c] = 16; c_nact[c] = 0; c_nties[c] = 0;
      for (int i = 31; i >= 0; i--)          // scan from the top: ties go to the lower ID
        if (enable[i] && pe[i] && !active[i] && target[NCPU * i + c] && int'(pr(i)) <= best) begin
          if (int'(pr(i)) == best) c_nties[c]++; else c_nties[c] = 0;
          best = pr(i); c_v[c] = 1; c_id[c] = 5'(i);
        end
      for (int i = 0; i < 32; i++)
        if (active[i] && int'(own[OW * i +: OW]) == c) begin
          c_nact[c]++;
          if (int'(pr(i)) < c_rp[c]) c_rp[c] = pr(i);
        end
      c_sig[c] = dist_en && cpu_en[c] && c_v[c] && int'(pr(c_id[c])) < int'(pmr[4 * c +: 4]) &&
                 int'(pr(c_id[c])) < c_rp[c];
    end
  end

  // register access decode
  logic        iar_rd, eoi_wr, eoi_good;
  int          r_c, w_c;
  logic [31:0] ackmask, eoimask;
  always_comb begin
    r_c = int'(raddr[4:3]); w_c = int'(waddr[4:3]);
    iar_rd  = ren && raddr[5] && r_c < NCPU && raddr[2:0] == 3'd2;
    eoi_wr  = wen && waddr[5] && w_c < NCPU && waddr[2:0] == 3'd3;
    eoi_good = eoi_wr && wdata[9:5] == 0 && active[wdata[4:0]] && int'(own[OW * wdata[4:0] +: OW]) == w_c;
    ackmask = (iar_rd && c_sig[r_c]) ? (32'h1 << c_id[r_c]) : 32'h0;
    eoimask = eoi_good ? (32'h1 << wdata[4:0]) : 32'h0;
  end
  logic wd;
  assign wd = wen && !waddr[5];

  // ---------------- assertions ----------------
  `SVA_NXT(a_irq_out, 1'b1, irq_out == $past(c_sig))
  `SVA_IMP(a_iar_value, iar_rd, rdata == (c_sig[r_c] ? {27'h0, c_id[r_c]} : 32'd1023))
  `SVA_IMP(a_hppir_value, ren && raddr[5] && r_c < NCPU && raddr[2:0] == 3'd5,
           rdata == (c_v[r_c] ? {27'h0, c_id[r_c]} : 32'd1023))
  `SVA_IMP(a_rpr_value, ren && raddr[5] && r_c < NCPU && raddr[2:0] == 3'd4,
           rdata == ((c_rp[r_c] == 16) ? 32'hFF : 32'(c_rp[r_c] << 4)))
  `SVA_NXT(a_active_set, 1'b1, (active & ~$past(active)) == $past(ackmask))
  `SVA_NXT(a_active_clr, 1'b1, (~active & $past(active)) == $past(eoimask))
  `SVA_NXT(a_ack_owner, iar_rd && c_sig[r_c], int'(own[OW * $past(c_id[r_c]) +: OW]) == $past(r_c))
  `SVA_NXT(a_eoi_err, 1'b1, eoi_err == $past(eoi_wr && !eoi_good))
  `SVA_NXT(a_pend_next, 1'b1,
           pend == (($past(pend) & ~$past(ackmask) & ~(($past(wd) && $past(waddr) == 6'd5) ? $past(wdata) : 32'h0))
                    | {$past(line_q & ~line_d & cfg_spi), 8'h00}
                    | (($past(wd) && $past(waddr) == 6'd4) ? $past(wdata) : 32'h0)
                    | (($past(wd) && $past(waddr) == 6'd24) ? (32'h1 << $past(wdata[2:0])) : 32'h0)))
  `SVA_NXT(a_isenable, wd && waddr == 6'd2, enable == ($past(enable) | $past(wdata)))
  `SVA_NXT(a_icenable, wd && waddr == 6'd3, enable == ($past(enable) & ~$past(wdata)))
  `SVA_NXT(a_enable_hold, !(wd && (waddr == 6'd2 || waddr == 6'd3)), enable == $past(enable))
  `SVA_NXT(a_sgir_target, wd && waddr == 6'd24,
           target[NCPU * $past(wdata[2:0]) +: NCPU] == $past(wdata[16 +: NCPU]))
  `SVA_NXT(a_line_pipe, 1'b1, line_q == $past(irq_in) && line_d == $past(line_q))
  `SVA_IMP(a_level_pending, 1'b1, ((rdata == pe) || !(ren && !raddr[5] && (raddr[4:0] == 5'd4 || raddr[4:0] == 5'd5))))
  `SVA_INV(a_irq_needs_enables, (irq_out & ~{NCPU{$past(dist_en)}} & ~$past(cpu_en)) == '0)
  `SVA_RST(a_reset, 1'b1, irq_out == '0 && !eoi_err && enable == '0 && pend == '0 && active == '0 &&
                         !dist_en && cpu_en == '0 && pmr == '0 && prio == '0 && target == '0)

  // ---------------- functional coverage ----------------
  // registered copies of the events (Verilator covergroups sample registered values best)
  logic       k_ack, k_spur, k_eoi;
  int         k_cpu, k_pr, k_kind, k_pre, k_why, k_eoik, k_nact, k_tie;
  always_ff @(posedge clk) begin
    k_ack <= iar_rd && c_sig[r_c];
    k_spur <= iar_rd && !c_sig[r_c];
    k_eoi <= eoi_wr;
    k_cpu <= r_c;
    k_pr <= int'(pr(c_id[r_c]));
    k_kind <= (c_id[r_c] < 8) ? 0 : cfg_spi[c_id[r_c] - 8] ? 2 : 1;
    k_pre <= (c_rp[r_c] != 16);
    k_nact <= c_nact[r_c];
    k_tie <= (c_nties[r_c] > 0);
    // why a read of IAR returned 1023
    k_why <= !c_v[r_c] ? 0 : !dist_en ? 1 : !cpu_en[r_c] ? 2 :
             !(int'(pr(c_id[r_c])) < int'(pmr[4 * r_c +: 4])) ? 3 : 4;
    k_eoik <= eoi_good ? 0 : (wdata[9:5] != 0) ? 1 : !active[wdata[4:0]] ? 2 : 3;
  end
  covergroup cg_ack @(posedge clk);
    option.per_instance = 1;
    cp_cpu:  coverpoint k_cpu iff (k_ack) { bins cpu[] = {[0:NCPU-1]}; }
    // priority 15 is never signalled: it is not below the highest mask (0xF0)
    cp_prio: coverpoint k_pr iff (k_ack) { bins p[] = {[0:14]}; }
    cp_kind: coverpoint k_kind iff (k_ack) { bins sgi = {0}; bins level = {1}; bins edge_ = {2}; }
    cp_pre:  coverpoint k_pre iff (k_ack) { bins idle = {0}; bins preempt = {1}; }
    cp_nest: coverpoint k_nact iff (k_ack) { bins none = {0}; bins one = {1}; bins two_up = {[2:32]}; }
    cp_tie:  coverpoint k_tie iff (k_ack) { bins tie = {1}; }
    x_cpu_kind: cross cp_cpu, cp_kind;
    x_cpu_pre:  cross cp_cpu, cp_pre;
  endgroup
  covergroup cg_spur @(posedge clk);
    option.per_instance = 1;
    cp_why: coverpoint k_why iff (k_spur)
      { bins none_pending = {0}; bins dist_off = {1}; bins cpu_off = {2}; bins masked = {3}; bins running = {4}; }
  endgroup
  covergroup cg_eoi @(posedge clk);
    option.per_instance = 1;
    cp_eoi: coverpoint k_eoik iff (k_eoi)
      { bins ok = {0}; bins out_of_range = {1}; bins not_active = {2}; bins other_cpu = {3}; }
  endgroup
  cg_ack  u_cg_ack  = new;
  cg_spur u_cg_spur = new;
  cg_eoi  u_cg_eoi  = new;

  `FC(both_cpus_signalled, &irq_out)
  `FC(pending_and_active, |(pe & active))
  `FC(level_repend_after_eoi, |(eoimask & {line_q & ~cfg_spi, 8'h00}))
  `FC(edge_in_ack_clock, |(ackmask & {line_q & ~line_d & cfg_spi, 8'h00}))
  `FC(sgi_retarget, wd && waddr == 6'd24 && |target[NCPU * wdata[2:0] +: NCPU] &&
                    target[NCPU * wdata[2:0] +: NCPU] != wdata[16 +: NCPU])
endmodule

bind Interrupt_Controller_top Interrupt_Controller_sva #(.NCPU(NCPU)) u_sva (.*);
