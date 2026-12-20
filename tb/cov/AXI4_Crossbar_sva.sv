// SPDX-License-Identifier: Apache-2.0
// AXI4_Crossbar: concurrent SVA and functional coverage. The checker
// decodes every request with its own map logic, keeps its own count of
// each manager's outstanding writes and reads per target and its own
// per-subordinate order of accepted AWs, and from those checks: AW / AR
// routing, payload and ID extension; VALID and payload held while not
// ready on every manager-port channel; W in AW order; B and R routed to
// the manager in the ID; the one-target rule and the MAXOUT limit; the
// decode-error subordinate (B DECERR, arlen + 1 R beats of 0 with RLAST
// on the last); dec_err and the reset state.
`include "cov_macros.svh"
module AXI4_Crossbar_sva #(
  parameter int NM = 2, parameter int NS = 2, parameter int IDW = 4, parameter int MAXOUT = 4,
  parameter int MW = 1, parameter int SW = 2, parameter int OW = 5
) (
  input logic              clk, rst_n,
  input logic [NS*32-1:0]  map_base, map_mask,
  input logic [NS-1:0]     map_en,
  input logic [NM*IDW-1:0] s_awid, s_arid, s_bid, s_rid,
  input logic [NM*32-1:0]  s_awaddr, s_araddr, s_wdata, s_rdata,
  input logic [NM*8-1:0]   s_awlen, s_arlen,
  input logic [NM*3-1:0]   s_awsize, s_arsize,
  input logic [NM*2-1:0]   s_awburst, s_arburst, s_bresp, s_rresp,
  input logic [NM*4-1:0]   s_wstrb,
  input logic [NM-1:0]     s_awvalid, s_awready, s_wlast, s_wvalid, s_wready,
  input logic [NM-1:0]     s_bvalid, s_bready, s_arvalid, s_arready, s_rlast, s_rvalid, s_rready,
  input logic [NS*OW-1:0]  m_awid, m_bid, m_arid, m_rid,
  input logic [NS*32-1:0]  m_awaddr, m_wdata, m_araddr, m_rdata,
  input logic [NS*8-1:0]   m_awlen, m_arlen,
  input logic [NS*3-1:0]   m_awsize, m_arsize,
  input logic [NS*2-1:0]   m_awburst, m_arburst, m_bresp, m_rresp,
  input logic [NS*4-1:0]   m_wstrb,
  input logic [NS-1:0]     m_awvalid, m_awready, m_wlast, m_wvalid, m_wready,
  input logic [NS-1:0]     m_bvalid, m_bready, m_arvalid, m_arready, m_rlast, m_rvalid, m_rready,
  input logic              dec_err
);
  `COV_CLOCKING(clk, !rst_n)
  // the decode-error subordinate's "B pending" flags, read through the core hierarchy
  wire [NM-1:0] dw_b_i = AXI4_Crossbar_top.dw_b;

  function automatic int cdec(input logic [31:0] a);
    cdec = NS;
    for (int s = NS - 1; s >= 0; s--)
      if (map_en[s] && ((a ^ map_base[32 * s +: 32]) & map_mask[32 * s +: 32]) == 32'h0) cdec = s;
  endfunction

  // ---------------- the checker's bookkeeping ----------------
  int c_wout [0:NM-1][0:NS];          // outstanding writes per manager and target (NS: decode error)
  int c_rout [0:NM-1][0:NS];
  int c_wf   [0:NS-1][0:15];          // per subordinate: managers of accepted AWs, in order
  int c_wfn  [0:NS-1];
  int c_dr   [0:NM-1];                // decode-error R beats sent of the current burst
  logic [NM-1:0] aw_hs, ar_hs, b_hs, r_hs, aw_dec_hs, ar_dec_hs;
  int  mtgt_w [0:NM-1], mtgt_r [0:NM-1];
  always_comb begin
    for (int m = 0; m < NM; m++) begin
      aw_hs[m] = s_awvalid[m] && s_awready[m];
      ar_hs[m] = s_arvalid[m] && s_arready[m];
      b_hs[m]  = s_bvalid[m] && s_bready[m];
      r_hs[m]  = s_rvalid[m] && s_rready[m] && s_rlast[m];
      aw_dec_hs[m] = aw_hs[m] && cdec(s_awaddr[32 * m +: 32]) == NS;
      ar_dec_hs[m] = ar_hs[m] && cdec(s_araddr[32 * m +: 32]) == NS;
      // the target with outstanding requests (NS + 1: none)
      mtgt_w[m] = NS + 1; mtgt_r[m] = NS + 1;
      for (int t = 0; t <= NS; t++) begin
        if (c_wout[m][t] > 0) mtgt_w[m] = t;
        if (c_rout[m][t] > 0) mtgt_r[m] = t;
      end
    end
  end
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      for (int m = 0; m < NM; m++) begin
        for (int t = 0; t <= NS; t++) begin c_wout[m][t] <= 0; c_rout[m][t] <= 0; end
        c_dr[m] <= 0;
      end
      for (int s = 0; s < NS; s++) c_wfn[s] <= 0;
    end else begin
      for (int m = 0; m < NM; m++) begin
        int ta, tr;
        ta = cdec(s_awaddr[32 * m +: 32]); tr = cdec(s_araddr[32 * m +: 32]);
        for (int t = 0; t <= NS; t++) begin
          c_wout[m][t] <= c_wout[m][t] + ((aw_hs[m] && ta == t) ? 1 : 0) - ((b_hs[m] && mtgt_w[m] == t) ? 1 : 0);
          c_rout[m][t] <= c_rout[m][t] + ((ar_hs[m] && tr == t) ? 1 : 0) - ((r_hs[m] && mtgt_r[m] == t) ? 1 : 0);
        end
        if (s_rvalid[m] && s_rready[m] && mtgt_r[m] == NS) c_dr[m] <= s_rlast[m] ? 0 : c_dr[m] + 1;
      end
      for (int s = 0; s < NS; s++) begin
        int n;
        n = c_wfn[s];
        if (m_wvalid[s] && m_wready[s] && m_wlast[s]) begin
          for (int i = 0; i < 15; i++) c_wf[s][i] <= c_wf[s][i + 1];
          n--;
        end
        if (m_awvalid[s] && m_awready[s]) c_wf[s][n] <= int'(m_awid[OW * s + IDW +: MW]);
        if (m_awvalid[s] && m_awready[s]) n++;
        c_wfn[s] <= n;
      end
    end
  end

  // ---------------- assertions ----------------
  for (genvar s = 0; s < NS; s++) begin : g_s
    wire [MW-1:0] awm = m_awid[OW * s + IDW +: MW];
    wire [MW-1:0] arm = m_arid[OW * s + IDW +: MW];
    `SVA_IMP(a_aw_route, m_awvalid[s], cdec(m_awaddr[32 * s +: 32]) == s && s_awvalid[awm] &&
             m_awaddr[32 * s +: 32] == s_awaddr[32 * awm +: 32] && m_awid[OW * s +: IDW] == s_awid[IDW * awm +: IDW] &&
             m_awlen[8 * s +: 8] == s_awlen[8 * awm +: 8] && m_awsize[3 * s +: 3] == s_awsize[3 * awm +: 3] &&
             m_awburst[2 * s +: 2] == s_awburst[2 * awm +: 2])
    `SVA_IMP(a_ar_route, m_arvalid[s], cdec(m_araddr[32 * s +: 32]) == s && s_arvalid[arm] &&
             m_araddr[32 * s +: 32] == s_araddr[32 * arm +: 32] && m_arid[OW * s +: IDW] == s_arid[IDW * arm +: IDW] &&
             m_arlen[8 * s +: 8] == s_arlen[8 * arm +: 8] && m_arsize[3 * s +: 3] == s_arsize[3 * arm +: 3] &&
             m_arburst[2 * s +: 2] == s_arburst[2 * arm +: 2])
    `SVA_NXT(a_aw_hold, m_awvalid[s] && !m_awready[s], m_awvalid[s] && $stable(m_awid[OW * s +: OW]) &&
             $stable(m_awaddr[32 * s +: 32]) && $stable(m_awlen[8 * s +: 8]))
    `SVA_NXT(a_ar_hold, m_arvalid[s] && !m_arready[s], m_arvalid[s] && $stable(m_arid[OW * s +: OW]) &&
             $stable(m_araddr[32 * s +: 32]) && $stable(m_arlen[8 * s +: 8]))
    `SVA_IMP(a_w_order, m_wvalid[s], c_wfn[s] > 0 && s_wvalid[c_wf[s][0]] && m_wdata[32 * s +: 32] == s_wdata[32 * c_wf[s][0] +: 32] &&
             m_wstrb[4 * s +: 4] == s_wstrb[4 * c_wf[s][0] +: 4] && m_wlast[s] == s_wlast[c_wf[s][0]])
    `SVA_IMP(a_w_ready, m_wready[s] && c_wfn[s] > 0 && s_wvalid[c_wf[s][0]] && mtgt_w[c_wf[s][0]] == s,
             s_wready[c_wf[s][0]] && m_wvalid[s])
  end
  for (genvar m = 0; m < NM; m++) begin : g_m
    `SVA_INV(a_one_target, (c_wout[m][0] == 0 ? 0 : 1) + (c_wout[m][1] == 0 ? 0 : 1) + (c_wout[m][NS] == 0 ? 0 : 1) <= 1 &&
                           (c_rout[m][0] == 0 ? 0 : 1) + (c_rout[m][1] == 0 ? 0 : 1) + (c_rout[m][NS] == 0 ? 0 : 1) <= 1)
    `SVA_INV(a_max_out, c_wout[m][0] + c_wout[m][1] + c_wout[m][NS] <= MAXOUT &&
                        c_rout[m][0] + c_rout[m][1] + c_rout[m][NS] <= MAXOUT && c_wout[m][NS] <= 1 && c_rout[m][NS] <= 1)
    `SVA_IMP(a_b_route, s_bvalid[m] && mtgt_w[m] < NS,
             m_bvalid[mtgt_w[m]] && int'(m_bid[OW * mtgt_w[m] + IDW +: MW]) == m &&
             s_bid[IDW * m +: IDW] == m_bid[OW * mtgt_w[m] +: IDW] && s_bresp[2 * m +: 2] == m_bresp[2 * mtgt_w[m] +: 2] &&
             m_bready[mtgt_w[m]] == s_bready[m])
    `SVA_IMP(a_r_route, s_rvalid[m] && mtgt_r[m] < NS,
             m_rvalid[mtgt_r[m]] && int'(m_rid[OW * mtgt_r[m] + IDW +: MW]) == m &&
             s_rid[IDW * m +: IDW] == m_rid[OW * mtgt_r[m] +: IDW] && s_rdata[32 * m +: 32] == m_rdata[32 * mtgt_r[m] +: 32] &&
             s_rresp[2 * m +: 2] == m_rresp[2 * mtgt_r[m] +: 2] && s_rlast[m] == m_rlast[mtgt_r[m]] &&
             m_rready[mtgt_r[m]] == s_rready[m])
    `SVA_IMP(a_no_b_idle, mtgt_w[m] == NS + 1, !s_bvalid[m])
    `SVA_IMP(a_no_r_idle, mtgt_r[m] == NS + 1, !s_rvalid[m])
    `SVA_IMP(a_dec_b, s_bvalid[m] && mtgt_w[m] == NS, s_bresp[2 * m +: 2] == 2'b11)
    `SVA_IMP(a_dec_r, s_rvalid[m] && mtgt_r[m] == NS, s_rresp[2 * m +: 2] == 2'b11 && s_rdata[32 * m +: 32] == 32'h0)
    `SVA_NXT(a_dec_ar_len, ar_dec_hs[m], s_rvalid[m])
    `SVA_IMP(a_dec_wready, s_wvalid[m] && mtgt_w[m] == NS && !s_bvalid[m] && c_wout[m][NS] == 1 &&
             !dw_b_i[m], s_wready[m])
    `SVA_IMP(a_aw_target_wait, s_awvalid[m] && mtgt_w[m] <= NS && cdec(s_awaddr[32 * m +: 32]) != mtgt_w[m], !s_awready[m])
    `SVA_IMP(a_ar_target_wait, s_arvalid[m] && mtgt_r[m] <= NS && cdec(s_araddr[32 * m +: 32]) != mtgt_r[m], !s_arready[m])
  end
  // decode-error R: RLAST exactly on beat arlen + 1 (arlen latched at the AR)
  logic [7:0] c_dlen [0:NM-1];
  always_ff @(posedge clk) for (int m = 0; m < NM; m++) if (ar_dec_hs[m]) c_dlen[m] <= s_arlen[8 * m +: 8];
  for (genvar m = 0; m < NM; m++) begin : g_dr
    `SVA_IMP(a_dec_rlast, s_rvalid[m] && mtgt_r[m] == NS, s_rlast[m] == (c_dr[m] == int'(c_dlen[m])))
  end
  `SVA_NXT(a_dec_err, 1'b1, dec_err == $past(|aw_dec_hs || |ar_dec_hs))
  `SVA_RST(a_reset, 1'b1, m_awvalid == '0 && m_arvalid == '0 && m_wvalid == '0 && s_bvalid == '0 && s_rvalid == '0 &&
                         s_awready == '0 && s_arready == '0 && !dec_err)

  // ---------------- functional coverage ----------------
  int k_awg, k_arg, k_cont, k_len, k_dlen, k_wait;
  logic k_maxw, k_maxr, k_wfirst, k_bbp, k_rbp, k_ovl, k_dis, k_wbp;
  always_ff @(posedge clk) begin
    k_awg <= -1; k_arg <= -1; k_cont <= -1; k_len <= -1; k_dlen <= -1; k_wait <= -1;
    for (int s = 0; s < NS; s++) begin
      if (m_awvalid[s] && m_awready[s]) begin
        k_awg <= 2 * s + int'(m_awid[OW * s + IDW +: MW]);
        k_len <= (m_awlen[8 * s +: 8] == 0) ? 0 : (m_awlen[8 * s +: 8] < 15) ? 1 : (m_awlen[8 * s +: 8] < 255) ? 2 : 3;
      end
      if (m_arvalid[s] && m_arready[s]) k_arg <= 2 * s + int'(m_arid[OW * s + IDW +: MW]);
    end
    // both managers want the same subordinate (contention), per subordinate and winner
    for (int s = 0; s < NS; s++)
      if (s_awvalid == '1 && cdec(s_awaddr[31:0]) == s && cdec(s_awaddr[63:32]) == s && m_awvalid[s] && m_awready[s])
        k_cont <= 2 * s + int'(m_awid[OW * s + IDW +: MW]);
    for (int m = 0; m < NM; m++) begin
      if (ar_dec_hs[m]) k_dlen <= (s_arlen[8 * m +: 8] == 0) ? 0 : (s_arlen[8 * m +: 8] == 255) ? 2 : 1;
      if (s_awvalid[m] && mtgt_w[m] <= NS && cdec(s_awaddr[32 * m +: 32]) != mtgt_w[m]) k_wait <= mtgt_w[m];
    end
    k_maxw <= (c_wout[0][0] + c_wout[0][1] == MAXOUT && s_awvalid[0]) || (c_wout[1][0] + c_wout[1][1] == MAXOUT && s_awvalid[1]);
    k_maxr <= (c_rout[0][0] + c_rout[0][1] == MAXOUT && s_arvalid[0]) || (c_rout[1][0] + c_rout[1][1] == MAXOUT && s_arvalid[1]);
    k_wfirst <= (s_wvalid[0] && !s_awvalid[0] && mtgt_w[0] == NS + 1) || (s_wvalid[1] && !s_awvalid[1] && mtgt_w[1] == NS + 1);
    k_bbp <= |(s_bvalid & ~s_bready);
    k_rbp <= |(s_rvalid & ~s_rready);
    k_wbp <= |(m_wvalid & ~m_wready);
    k_ovl <= map_en == '1 && |(s_awvalid & s_awready) &&
             (((s_awaddr[31:0] ^ map_base[63:32]) & map_mask[63:32]) == 0) && cdec(s_awaddr[31:0]) == 0;
    k_dis <= map_en != '1 && |aw_dec_hs;
  end
  covergroup cg_xbar @(posedge clk);
    option.per_instance = 1;
    cp_awg:  coverpoint k_awg iff (k_awg >= 0) { bins sub_mgr[] = {[0:3]}; }
    cp_arg:  coverpoint k_arg iff (k_arg >= 0) { bins sub_mgr[] = {[0:3]}; }
    cp_cont: coverpoint k_cont iff (k_cont >= 0) { bins sub_winner[] = {[0:3]}; }
    cp_len:  coverpoint k_len iff (k_len >= 0) { bins single = {0}; bins short_ = {1}; bins long_ = {2}; bins max = {3}; }
    cp_dlen: coverpoint k_dlen iff (k_dlen >= 0) { bins one = {0}; bins mid = {1}; bins max = {2}; }
    cp_wait: coverpoint k_wait iff (k_wait >= 0) { bins on_sub0 = {0}; bins on_sub1 = {1}; bins on_decerr = {2}; }
  endgroup
  cg_xbar u_cg = new;
  `FC(write_limit_reached, k_maxw)
  `FC(read_limit_reached, k_maxr)
  `FC(w_before_aw, k_wfirst)
  `FC(b_backpressure, k_bbp)
  `FC(r_backpressure, k_rbp)
  `FC(w_backpressure, k_wbp)
  `FC(overlap_lowest_wins, k_ovl)
  `FC(disabled_region_decerr, k_dis)
  `FC(both_aw_granted, m_awvalid == '1 && m_awready == '1)
  `FC(both_ar_granted, m_arvalid == '1 && m_arready == '1)
endmodule

bind AXI4_Crossbar_top AXI4_Crossbar_sva #(.NM(NM), .NS(NS), .IDW(IDW), .MAXOUT(MAXOUT), .MW(MW), .SW(SW), .OW(OW)) u_sva (.*);
