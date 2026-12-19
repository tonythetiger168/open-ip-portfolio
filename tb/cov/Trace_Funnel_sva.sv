// SPDX-License-Identifier: Apache-2.0
// Trace_Funnel: concurrent SVA and functional coverage. The checker keeps
// its own count of the beats of the current tenure and from it decides
// when the funnel may arbitrate; at every arbitration it checks that the
// granted port is the best requesting enabled port (priority, then lowest
// number), that a tenure never exceeds hold_time + 1 beats while others
// wait, that a stalled beat is held unchanged on the same port, the master
// payload mux and the one-hot s_atready, and the flush handshake on both
// sides.
`include "cov_macros.svh"
module Trace_Funnel_sva #(parameter int NP = 4, parameter int DW = 32, parameter int IW = 2) (
  input logic             clk, rst_n,
  input logic [NP-1:0]    port_en,
  input logic [NP*3-1:0]  port_pri,
  input logic [3:0]       hold_time,
  input logic [NP-1:0]    s_atvalid, s_atready, s_afvalid, s_afready,
  input logic [NP*DW-1:0] s_atdata,
  input logic [NP*7-1:0]  s_atid,
  input logic [NP*2-1:0]  s_atbytes,
  input logic             m_atvalid, m_atready, m_afvalid, m_afready,
  input logic [DW-1:0]    m_atdata,
  input logic [6:0]       m_atid,
  input logic [1:0]       m_atbytes,
  input logic [IW-1:0]    grant,
  input logic             busy, flushing, flush_done,
  // internal
  input logic             stall,
  input logic [4:0]       cnt,
  input logic [NP-1:0]    acked
);
  `COV_CLOCKING(clk, !rst_n)

  // ---------------- checker's own tenure model ----------------
  logic          c_stall;          // previous clock offered a beat that was not taken
  int            c_cnt;            // beats of the current tenure
  logic [IW-1:0] c_cur;
  logic [NP-1:0] req;
  logic          c_keep, c_arb;
  assign req    = s_atvalid & port_en;
  assign c_keep = req[c_cur] && c_cnt >= 1 && c_cnt <= int'(hold_time);
  assign c_arb  = !c_stall && !c_keep;        // the funnel picks the best port now
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      c_stall <= 1'b0; c_cnt <= 0; c_cur <= '0;
    end else begin
      c_stall <= m_atvalid && !m_atready;
      if (!m_atvalid) c_cnt <= 0;
      else if (c_arb) c_cnt <= int'(m_atready);
      else if (m_atready) c_cnt <= c_cnt + 1;
      if (m_atvalid) c_cur <= grant;
    end
  end
  // is port p the best requester (priority, then lowest number)?
  function automatic logic best(input int p);
    best = req[p];
    for (int i = 0; i < NP; i++)
      if (req[i] && (port_pri[3 * i +: 3] < port_pri[3 * p +: 3] || (port_pri[3 * i +: 3] == port_pri[3 * p +: 3] && i < p)))
        best = 1'b0;
  endfunction

  `SVA_INV(a_model_matches, stall == c_stall && int'(cnt) == c_cnt)
  `SVA_IMP(a_arb_best, m_atvalid && c_arb, best(int'(grant)))
  `SVA_IMP(a_arb_any, c_arb && |req, m_atvalid)
  `SVA_IMP(a_keep_same, c_keep && !c_stall, m_atvalid && grant == c_cur)
  `SVA_INV(a_hold_limit, c_cnt <= int'(hold_time) + 1)
  `SVA_NXT(a_stall_hold, m_atvalid && !m_atready,
           m_atvalid && grant == $past(grant) && m_atdata == $past(m_atdata) && m_atid == $past(m_atid) &&
           m_atbytes == $past(m_atbytes))
  `SVA_IMP(a_idle, !c_stall && req == '0, !m_atvalid)
  `SVA_INV(a_payload_mux, !m_atvalid || (m_atdata == s_atdata[DW * grant +: DW] && m_atid == s_atid[7 * grant +: 7] &&
                                         m_atbytes == s_atbytes[2 * grant +: 2]))
  `SVA_INV(a_ready_onehot, s_atready == ((m_atvalid && m_atready) ? (NP'(1) << grant) : '0))
  `SVA_INV(a_status, busy == m_atvalid && flush_done == m_afready)
  `SVA_NXT(a_flush_start, !flushing && m_afvalid, flushing)
  `SVA_IMP(a_flush_valid, 1'b1, s_afvalid == (flushing ? (port_en & ~acked) : '0))
  `SVA_IMP(a_flush_done, m_afready, flushing && ((acked | (s_afvalid & s_afready) | ~port_en) == '1))
  `SVA_IMP(a_flush_wait, flushing && |(port_en & ~acked & ~(s_afvalid & s_afready)), !m_afready)
  `SVA_NXT(a_flush_end, m_afready, !flushing && acked == '0)
  `SVA_NXT(a_flush_answered, flushing && !m_afready && |(s_afvalid & s_afready), (acked & $past(s_afvalid & s_afready)) == $past(s_afvalid & s_afready))
  `SVA_RST(a_reset, 1'b1, !stall && cnt == 0 && !flushing && acked == '0 && !m_afready && s_afvalid == '0)

  // ---------------- functional coverage ----------------
  int k_g, k_why, k_ten, k_ht, k_st, k_nwait;
  logic k_fl_dis, k_fl_traffic, k_dis_stall, k_partial;
  int   st_len;
  always_ff @(posedge clk) begin
    k_g <= int'(grant);
    // why the master port carries this port: 0 sole requester, 1 won on priority, 2 won a tie, 3 held (hold time), 4 stalled
    k_why <= -1;
    if (m_atvalid) begin
      int n_req, n_eq;
      n_req = 0; n_eq = 0;
      for (int i = 0; i < NP; i++) if (req[i]) begin
        n_req++;
        if (port_pri[3 * i +: 3] == port_pri[3 * grant +: 3]) n_eq++;
      end
      k_why <= c_stall ? 4 : c_keep ? 3 : (n_req == 1) ? 0 : (n_eq > 1) ? 2 : 1;
    end
    // a tenure ended by the hold limit while the port still had data
    k_ten <= (m_atvalid && c_arb && req[c_cur] && c_cnt == int'(hold_time) + 1) ? int'(hold_time) : -1;
    k_ht  <= int'(hold_time);
    if (m_atvalid && !m_atready) st_len <= st_len + 1; else st_len <= 0;
    k_st <= (m_atvalid && m_atready) ? st_len : -1;
    k_nwait <= m_afready ? $countones(port_en) : -1;
    k_fl_dis <= m_afready && port_en != '1;
    k_fl_traffic <= flushing && m_atvalid && m_atready;
    k_dis_stall <= c_stall && !port_en[grant];
    k_partial <= flushing && |(s_afvalid & s_afready) && |(port_en & ~acked & ~(s_afvalid & s_afready));
  end
  covergroup cg_funnel @(posedge clk);
    option.per_instance = 1;
    cp_g:   coverpoint k_g iff (k_why >= 0) { bins port[] = {[0:NP-1]}; }
    cp_why: coverpoint k_why iff (k_why >= 0)
      { bins sole = {0}; bins priority_ = {1}; bins tie_low = {2}; bins held = {3}; bins stalled = {4}; }
    // the highest port never wins a tie, so the cross leaves ties out
    cp_why_nt: coverpoint k_why iff (k_why >= 0)
      { bins sole = {0}; bins priority_ = {1}; bins held = {3}; bins stalled = {4}; }
    x_g_why: cross cp_g, cp_why_nt;
    cp_hold_end: coverpoint k_ten iff (k_ten >= 0) { bins h0 = {0}; bins h1 = {1}; bins mid = {[2:14]}; bins h15 = {15}; }
    cp_stall: coverpoint k_st iff (k_st >= 0) { bins none = {0}; bins one = {1}; bins few = {[2:7]}; bins long_ = {[8:$]}; }
    cp_flush_ports: coverpoint k_nwait iff (k_nwait >= 0) { bins none = {0}; bins some = {[1:NP-1]}; bins all = {NP}; }
  endgroup
  cg_funnel u_cg = new;
  `FC(flush_with_disabled_port, k_fl_dis)
  `FC(trace_during_flush, k_fl_traffic)
  `FC(port_disabled_while_stalled, k_dis_stall)
  `FC(flush_partly_answered, k_partial)
  `FC(answer_in_done_clock, m_afready && |(s_afvalid & s_afready))
endmodule

bind Trace_Funnel_top Trace_Funnel_sva #(.NP(NP), .DW(DW), .IW(IW)) u_sva (.*);
