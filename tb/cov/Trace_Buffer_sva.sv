// SPDX-License-Identifier: Apache-2.0
// Trace_Buffer: concurrent SVA and functional coverage. The checker keeps
// its own trigger state (triggered, words left, acquisition complete) from
// the ports and checks the core's flags and acq_comp against it, and checks
// every RAM write (address and content), the write pointer, FULL, the
// read-out (RRD data, RRP advance, RID), the flush handshake and the reset
// state.
`include "cov_macros.svh"
module Trace_Buffer_sva #(parameter int DEPTH = 64, parameter int AW = 6) (
  input logic          clk, rst_n,
  input logic          wen, ren,
  input logic [3:0]    waddr, raddr,
  input logic [31:0]   wdata, rdata,
  input logic          atvalid, atready,
  input logic [31:0]   atdata,
  input logic [6:0]    atid,
  input logic [1:0]    atbytes,
  input logic          afvalid, afready, trig_in, acq_comp, full_evt,
  // internal
  input logic          en, full, trigd, acq, stop_trg, flush_trg,
  input logic [AW-1:0] rwp, rrp,
  input logic [AW:0]   trg,
  input logic [8:0]    rid
);
  `COV_CLOCKING(clk, !rst_n)
  wire [40:0] mem_rrp = Trace_Buffer_top.mem[rrp];

  logic cap, beat, w_ctrl_on, w_rwp, w_rrp, rrd;
  assign cap       = en && !acq;
  assign beat      = cap && atvalid;
  assign w_ctrl_on = wen && waddr == 4'd0 && wdata[0] && !en;
  assign w_rwp     = wen && waddr == 4'd5;
  assign w_rrp     = wen && waddr == 4'd4;
  assign rrd       = ren && raddr == 4'd2;

  // ---------------- the checker's trigger state ----------------
  logic c_tq, c_trigd, c_acq;
  int   c_left;
  logic c_tev, c_done;
  assign c_tev  = cap && !c_trigd && trig_in && !c_tq;
  assign c_done = stop_trg && ((c_tev && trg == '0) || (c_trigd && beat && c_left == 1));
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      c_tq <= 1'b0; c_trigd <= 1'b0; c_acq <= 1'b0; c_left <= 0;
    end else begin
      c_tq <= trig_in;
      if (c_tev) begin c_trigd <= 1'b1; c_left <= int'(trg); end
      else if (c_trigd && beat && c_left > 0) c_left <= c_left - 1;
      if (c_done) c_acq <= 1'b1;
      if (w_ctrl_on) begin c_trigd <= 1'b0; c_acq <= 1'b0; end
    end
  end

  `SVA_INV(a_atready, atready)
  `SVA_INV(a_trigger_state, trigd == c_trigd && acq == c_acq)
  `SVA_NXT(a_acq_comp, 1'b1, acq_comp == $past(c_done))
  `SVA_NXT(a_ram_write, beat, Trace_Buffer_top.mem[$past(rwp)] == $past({atbytes, atid, atdata}))
  `SVA_NXT(a_rwp_step, beat && !w_rwp, rwp == $past(rwp) + 1'b1)
  `SVA_NXT(a_rwp_hold, !beat && !w_rwp, rwp == $past(rwp))
  `SVA_NXT(a_rwp_write, w_rwp, rwp == $past(wdata[AW-1:0]) && !full)
  `SVA_NXT(a_full_set, beat && &rwp && !w_rwp && !w_ctrl_on, full)
  `SVA_NXT(a_full_evt, 1'b1, full_evt == $past(beat && &rwp && !full))
  `SVA_IMP(a_rrd_data, rrd, rdata == mem_rrp[31:0])
  `SVA_NXT(a_rrd_step, rrd && !w_rrp, rrp == $past(rrp) + 1'b1 && rid == $past(mem_rrp[40:32]))
  `SVA_NXT(a_rrp_hold, !rrd && !w_rrp, rrp == $past(rrp))
  `SVA_NXT(a_flush_end, afvalid && afready, !afvalid)
  `SVA_NXT(a_flush_start, !afvalid && ((c_tev && flush_trg) || (wen && waddr == 4'd7 && wdata[2])), afvalid)
  `SVA_NXT(a_flush_hold, afvalid && !afready, afvalid)
  `SVA_NXT(a_flush_idle, !afvalid && !((c_tev && flush_trg) || (wen && waddr == 4'd7 && wdata[2])), !afvalid)
  `SVA_IMP(a_sts_read, raddr == 4'd1, rdata == {28'h0, afvalid, acq, trigd, full})
  `SVA_RST(a_reset, 1'b1, !en && !full && !trigd && !acq && rwp == '0 && rrp == '0 && trg == '0 && !afvalid &&
                         !acq_comp && !full_evt && rid == '0 && !stop_trg && !flush_trg)

  // ---------------- functional coverage ----------------
  int   k_trg, k_wrap;
  logic k_acq;
  always_ff @(posedge clk) begin
    k_acq  <= c_done;
    k_trg  <= (int'(trg) == 0) ? 0 : (int'(trg) == 1) ? 1 : (int'(trg) < DEPTH) ? 2 : (int'(trg) == DEPTH) ? 3 : 4;
    k_wrap <= full;
  end
  covergroup cg_tbuf @(posedge clk);
    option.per_instance = 1;
    cp_trg:  coverpoint k_trg iff (k_acq) { bins zero = {0}; bins one = {1}; bins mid = {2}; bins depth = {3}; bins over = {4}; }
    cp_wrap: coverpoint k_wrap iff (k_acq) { bins no_wrap = {0}; bins wrapped = {1}; }
  endgroup
  cg_tbuf u_cg = new;
  `FC(acq_after_wrap_trg0, k_acq && k_wrap && k_trg == 0)
  `FC(acq_after_wrap_trg1, k_acq && k_wrap && k_trg == 1)
  `FC(trigger_with_beat, c_tev && beat)
  `FC(trigger_ignored_triggered, cap && c_trigd && trig_in && !c_tq)
  `FC(trigger_ignored_disabled, !en && trig_in && !c_tq)
  `FC(trigger_ignored_complete, en && acq && trig_in && !c_tq)
  `FC(beat_dropped_complete, en && acq && atvalid)
  `FC(beat_dropped_disabled, !en && atvalid)
  `FC(trigger_no_stop, c_tev && !stop_trg)
  `FC(flush_on_trigger, !afvalid && c_tev && flush_trg)
  `FC(flush_by_hand, !afvalid && wen && waddr == 4'd7 && wdata[2])
  `FC(flush_request_while_flushing, afvalid && !afready && wen && waddr == 4'd7 && wdata[2])
  `FC(flush_answer_at_once, $rose(afvalid) && afready)
  `FC(rrp_wraps, rrd && &rrp)
  `FC(rwp_written_capturing, w_rwp && cap)
  `FC(rwp_write_with_beat, w_rwp && beat)
  `FC(reenable_after_complete, w_ctrl_on && acq)
  `FC(full_then_reenable, w_ctrl_on && full)
endmodule

bind Trace_Buffer_top Trace_Buffer_sva #(.DEPTH(DEPTH), .AW(AW)) u_sva (.*);
