// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// AXI4_Crossbar_top v1.0: an NM x NS AXI4 crossbar interconnect with a
// programmable address map, round-robin arbitration and a built-in
// decode-error subordinate.
// ----------------------------------------------------------------------------
//  - Subordinate ports s_* (one per manager, port m in bits [m*W +: W]) and
//    manager ports m_* (one per subordinate, port s in bits [s*W +: W]), one
//    clock. 32-bit address and data, IDW-bit IDs on the s side; on the m side
//    the ID is {manager index, ID} (IDW + MW bits), which routes B and R back.
//  - Address map: an address goes to the lowest subordinate s with
//    map_en[s] and ((addr ^ map_base[s]) & map_mask[s]) == 0; with no match
//    to the decode-error subordinate.
//  - Ordering: a manager may have up to MAXOUT writes (and MAXOUT reads)
//    outstanding, all to one subordinate at a time: an AW (AR) to another
//    subordinate waits until the earlier ones have their responses. So
//    responses of one manager come back in order without reordering logic.
//  - Per subordinate and channel (AW, AR) a round-robin arbiter: the
//    granted manager keeps the channel while its AW (AR) is not accepted
//    (VALID and payload are held as AXI requires). W follows AW: each
//    subordinate keeps the order of the AWs it accepted in a FIFO and takes
//    W bursts in that order (no interleaving). W beats may arrive before
//    their AW: they wait until it is accepted.
//  - Decode error: an unmapped AW is accepted when the manager has nothing
//    outstanding; its W burst is taken and dropped and one B with DECERR
//    returned. An unmapped AR returns arlen + 1 beats with RRESP DECERR,
//    RDATA 0 and RLAST on the last. dec_err pulses when either is accepted.
//  - AXI4 subset: no QoS, region, cache, prot, lock or user signals.
// ============================================================================
module AXI4_Crossbar_top #(
  parameter int NM     = 2,          // managers (s ports), 2..4
  parameter int NS     = 2,          // subordinates (m ports), 1..4
  parameter int IDW    = 4,          // ID width on the s side
  parameter int MAXOUT = 4,          // outstanding writes / reads per manager, 1..7
  localparam int MW    = (NM > 1) ? $clog2(NM) : 1,
  localparam int SW    = $clog2(NS + 1),
  localparam int OW    = IDW + MW
) (
  input  logic              clk,
  input  logic              rst_n,
  // address map
  input  logic [NS*32-1:0]  map_base,
  input  logic [NS*32-1:0]  map_mask,
  input  logic [NS-1:0]     map_en,
  // subordinate ports (from the managers)
  input  logic [NM*IDW-1:0] s_awid,
  input  logic [NM*32-1:0]  s_awaddr,
  input  logic [NM*8-1:0]   s_awlen,
  input  logic [NM*3-1:0]   s_awsize,
  input  logic [NM*2-1:0]   s_awburst,
  input  logic [NM-1:0]     s_awvalid,
  output logic [NM-1:0]     s_awready,
  input  logic [NM*32-1:0]  s_wdata,
  input  logic [NM*4-1:0]   s_wstrb,
  input  logic [NM-1:0]     s_wlast,
  input  logic [NM-1:0]     s_wvalid,
  output logic [NM-1:0]     s_wready,
  output logic [NM*IDW-1:0] s_bid,
  output logic [NM*2-1:0]   s_bresp,
  output logic [NM-1:0]     s_bvalid,
  input  logic [NM-1:0]     s_bready,
  input  logic [NM*IDW-1:0] s_arid,
  input  logic [NM*32-1:0]  s_araddr,
  input  logic [NM*8-1:0]   s_arlen,
  input  logic [NM*3-1:0]   s_arsize,
  input  logic [NM*2-1:0]   s_arburst,
  input  logic [NM-1:0]     s_arvalid,
  output logic [NM-1:0]     s_arready,
  output logic [NM*IDW-1:0] s_rid,
  output logic [NM*32-1:0]  s_rdata,
  output logic [NM*2-1:0]   s_rresp,
  output logic [NM-1:0]     s_rlast,
  output logic [NM-1:0]     s_rvalid,
  input  logic [NM-1:0]     s_rready,
  // manager ports (to the subordinates)
  output logic [NS*OW-1:0]  m_awid,
  output logic [NS*32-1:0]  m_awaddr,
  output logic [NS*8-1:0]   m_awlen,
  output logic [NS*3-1:0]   m_awsize,
  output logic [NS*2-1:0]   m_awburst,
  output logic [NS-1:0]     m_awvalid,
  input  logic [NS-1:0]     m_awready,
  output logic [NS*32-1:0]  m_wdata,
  output logic [NS*4-1:0]   m_wstrb,
  output logic [NS-1:0]     m_wlast,
  output logic [NS-1:0]     m_wvalid,
  input  logic [NS-1:0]     m_wready,
  input  logic [NS*OW-1:0]  m_bid,
  input  logic [NS*2-1:0]   m_bresp,
  input  logic [NS-1:0]     m_bvalid,
  output logic [NS-1:0]     m_bready,
  output logic [NS*OW-1:0]  m_arid,
  output logic [NS*32-1:0]  m_araddr,
  output logic [NS*8-1:0]   m_arlen,
  output logic [NS*3-1:0]   m_arsize,
  output logic [NS*2-1:0]   m_arburst,
  output logic [NS-1:0]     m_arvalid,
  input  logic [NS-1:0]     m_arready,
  input  logic [NS*OW-1:0]  m_rid,
  input  logic [NS*32-1:0]  m_rdata,
  input  logic [NS*2-1:0]   m_rresp,
  input  logic [NS-1:0]     m_rlast,
  input  logic [NS-1:0]     m_rvalid,
  output logic [NS-1:0]     m_rready,
  // status
  output logic              dec_err
);
  localparam int CW = $clog2(MAXOUT + 1);
  localparam int FD = NM * MAXOUT;           // W order FIFO depth per subordinate
  localparam int FW = $clog2(FD + 1);
  localparam logic [SW-1:0] DEC = SW'(NS);

  // ---------------- address decode ----------------
  function automatic logic [SW-1:0] decode(input logic [31:0] a, input logic [NS*32-1:0] base,
                                           input logic [NS*32-1:0] mask, input logic [NS-1:0] men);
    decode = DEC;
    for (int s = NS - 1; s >= 0; s--)
      if (men[s] && ((a ^ base[32 * s +: 32]) & mask[32 * s +: 32]) == 32'h0) decode = SW'(s);
  endfunction

  // ---------------- per-manager state ----------------
  logic [NM*CW-1:0] wcnt, rcnt;
  logic [NM*SW-1:0] wtgt, rtgt;
  // decode-error subordinate, per manager
  logic [NM-1:0]     dw_act, dw_b, dr_act;
  logic [NM*IDW-1:0] dw_id, dr_id;
  logic [NM*8-1:0]   dr_left;

  logic [NM*SW-1:0] aw_t, ar_t;
  logic [NM-1:0]    aw_ok, ar_ok, aw_dec, ar_dec;
  always_comb begin
    for (int m = 0; m < NM; m++) begin
      aw_t[SW * m +: SW] = decode(s_awaddr[32 * m +: 32], map_base, map_mask, map_en);
      ar_t[SW * m +: SW] = decode(s_araddr[32 * m +: 32], map_base, map_mask, map_en);
      aw_ok[m] = s_awvalid[m] && aw_t[SW * m +: SW] != DEC && 32'(wcnt[CW * m +: CW]) < MAXOUT &&
                 (wcnt[CW * m +: CW] == '0 || wtgt[SW * m +: SW] == aw_t[SW * m +: SW]);
      ar_ok[m] = s_arvalid[m] && ar_t[SW * m +: SW] != DEC && 32'(rcnt[CW * m +: CW]) < MAXOUT &&
                 (rcnt[CW * m +: CW] == '0 || rtgt[SW * m +: SW] == ar_t[SW * m +: SW]);
      aw_dec[m] = s_awvalid[m] && aw_t[SW * m +: SW] == DEC && wcnt[CW * m +: CW] == '0 && !dw_act[m] && !dw_b[m];
      ar_dec[m] = s_arvalid[m] && ar_t[SW * m +: SW] == DEC && rcnt[CW * m +: CW] == '0 && !dr_act[m];
    end
  end

  // ---------------- AW / AR arbitration per subordinate ----------------
  logic [NS*MW-1:0] aw_last, ar_last, aw_g, ar_g;
  logic [NS-1:0]    aw_lock, ar_lock, aw_gv, ar_gv;
  logic [NS*MW-1:0] aw_lm, ar_lm;
  logic [NS*FW-1:0] wf_cnt;
  logic [NS*FD*MW-1:0] wf_q;
  always_comb begin : p_arb
    int m;
    m = 0;
    for (int s = 0; s < NS; s++) begin
      aw_gv[s] = 1'b0; aw_g[MW * s +: MW] = '0;
      ar_gv[s] = 1'b0; ar_g[MW * s +: MW] = '0;
      if (aw_lock[s]) begin
        aw_gv[s] = 1'b1; aw_g[MW * s +: MW] = aw_lm[MW * s +: MW];
      end else begin
        // (the W order FIFO cannot overflow: at most MAXOUT writes per manager)
        for (int k = NM; k >= 1; k--) begin
          m = (32'(aw_last[MW * s +: MW]) + k) % NM;
          if (aw_ok[m] && aw_t[SW * m +: SW] == SW'(s)) begin aw_gv[s] = 1'b1; aw_g[MW * s +: MW] = MW'(m); end
        end
      end
      if (ar_lock[s]) begin
        ar_gv[s] = 1'b1; ar_g[MW * s +: MW] = ar_lm[MW * s +: MW];
      end else begin
        for (int k = NM; k >= 1; k--) begin
          m = (32'(ar_last[MW * s +: MW]) + k) % NM;
          if (ar_ok[m] && ar_t[SW * m +: SW] == SW'(s)) begin ar_gv[s] = 1'b1; ar_g[MW * s +: MW] = MW'(m); end
        end
      end
    end
  end

  // manager ports: AW, AR
  always_comb begin : p_mux
    int m, a;
    m = 0; a = 0;
    for (int s = 0; s < NS; s++) begin
      m = 32'(aw_g[MW * s +: MW]);
      m_awvalid[s]              = aw_gv[s];
      m_awid[OW * s +: OW]      = {MW'(m), s_awid[IDW * m +: IDW]};
      m_awaddr[32 * s +: 32]    = s_awaddr[32 * m +: 32];
      m_awlen[8 * s +: 8]       = s_awlen[8 * m +: 8];
      m_awsize[3 * s +: 3]      = s_awsize[3 * m +: 3];
      m_awburst[2 * s +: 2]     = s_awburst[2 * m +: 2];
      a = 32'(ar_g[MW * s +: MW]);
      m_arvalid[s]              = ar_gv[s];
      m_arid[OW * s +: OW]      = {MW'(a), s_arid[IDW * a +: IDW]};
      m_araddr[32 * s +: 32]    = s_araddr[32 * a +: 32];
      m_arlen[8 * s +: 8]       = s_arlen[8 * a +: 8];
      m_arsize[3 * s +: 3]      = s_arsize[3 * a +: 3];
      m_arburst[2 * s +: 2]     = s_arburst[2 * a +: 2];
    end
  end

  // ---------------- W: in AW order per subordinate ----------------
  logic [NS-1:0]    wf_ne;
  logic [NS*MW-1:0] wf_head;
  always_comb begin
    for (int s = 0; s < NS; s++) begin
      wf_ne[s] = wf_cnt[FW * s +: FW] != '0;
      wf_head[MW * s +: MW] = wf_q[MW * FD * s +: MW];
    end
  end
  always_comb begin : p_w
    int m, t;
    m = 0; t = 0;
    for (int s = 0; s < NS; s++) begin
      m = 32'(wf_head[MW * s +: MW]);
      m_wvalid[s]           = wf_ne[s] && s_wvalid[m];
      m_wdata[32 * s +: 32] = s_wdata[32 * m +: 32];
      m_wstrb[4 * s +: 4]   = s_wstrb[4 * m +: 4];
      m_wlast[s]            = s_wlast[m];
    end
    for (int mm = 0; mm < NM; mm++) begin
      t = 32'(wtgt[SW * mm +: SW]);
      s_wready[mm] = 1'b0;
      if (dw_act[mm]) s_wready[mm] = 1'b1;
      else
        for (int s = 0; s < NS; s++)
          if (t == s && wcnt[CW * mm +: CW] != '0 && wf_ne[s] && 32'(wf_head[MW * s +: MW]) == mm)
            s_wready[mm] = m_wready[s];
    end
  end

  // ---------------- AW / AR ready back to the managers ----------------
  always_comb begin
    for (int m = 0; m < NM; m++) begin
      s_awready[m] = aw_dec[m];
      s_arready[m] = ar_dec[m];
      for (int s = 0; s < NS; s++) begin
        if (aw_gv[s] && 32'(aw_g[MW * s +: MW]) == m && m_awready[s]) s_awready[m] = 1'b1;
        if (ar_gv[s] && 32'(ar_g[MW * s +: MW]) == m && m_arready[s]) s_arready[m] = 1'b1;
      end
    end
  end

  // ---------------- B and R back to the managers ----------------
  always_comb begin : p_resp
    int t, u, bm, rm;
    t = 0; u = 0; bm = 0; rm = 0;
    for (int m = 0; m < NM; m++) begin
      t = 32'(wtgt[SW * m +: SW]);
      u = 32'(rtgt[SW * m +: SW]);
      s_bvalid[m] = 1'b0; s_bid[IDW * m +: IDW] = dw_id[IDW * m +: IDW]; s_bresp[2 * m +: 2] = 2'b11;
      if (dw_b[m]) s_bvalid[m] = 1'b1;
      else
        for (int s = 0; s < NS; s++)
          if (t == s) begin
            s_bvalid[m]            = m_bvalid[s] && 32'(m_bid[OW * s + IDW +: MW]) == m;
            s_bid[IDW * m +: IDW]  = m_bid[OW * s +: IDW];
            s_bresp[2 * m +: 2]    = m_bresp[2 * s +: 2];
          end
      s_rvalid[m] = 1'b0; s_rid[IDW * m +: IDW] = dr_id[IDW * m +: IDW]; s_rdata[32 * m +: 32] = 32'h0;
      s_rresp[2 * m +: 2] = 2'b11; s_rlast[m] = dr_left[8 * m +: 8] == 8'd0;
      if (dr_act[m]) s_rvalid[m] = 1'b1;
      else
        for (int s = 0; s < NS; s++)
          if (u == s) begin
            s_rvalid[m]            = m_rvalid[s] && 32'(m_rid[OW * s + IDW +: MW]) == m;
            s_rid[IDW * m +: IDW]  = m_rid[OW * s +: IDW];
            s_rdata[32 * m +: 32]  = m_rdata[32 * s +: 32];
            s_rresp[2 * m +: 2]    = m_rresp[2 * s +: 2];
            s_rlast[m]             = m_rlast[s];
          end
    end
    for (int s = 0; s < NS; s++) begin
      bm = 32'(m_bid[OW * s + IDW +: MW]);
      rm = 32'(m_rid[OW * s + IDW +: MW]);
      m_bready[s] = 1'b0; m_rready[s] = 1'b0;
      for (int m = 0; m < NM; m++) begin
        if (bm == m && !dw_b[m] && 32'(wtgt[SW * m +: SW]) == s) m_bready[s] = s_bready[m];
        if (rm == m && !dr_act[m] && 32'(rtgt[SW * m +: SW]) == s) m_rready[s] = s_rready[m];
      end
    end
  end

  // ---------------- sequential ----------------
  always_ff @(posedge clk or negedge rst_n) begin : p_seq
    logic push, pop, aw_hs, b_hs, ar_hs, r_hs;
    logic [FW-1:0] c;
    if (!rst_n) begin
      wcnt <= '0; rcnt <= '0; wtgt <= '0; rtgt <= '0;
      dw_act <= '0; dw_b <= '0; dr_act <= '0; dw_id <= '0; dr_id <= '0; dr_left <= '0;
      aw_last <= '0; ar_last <= '0; aw_lock <= '0; ar_lock <= '0; aw_lm <= '0; ar_lm <= '0;
      wf_cnt <= '0; wf_q <= '0; dec_err <= 1'b0;
    end else begin
      dec_err <= |aw_dec || |ar_dec;
      // per subordinate: arbitration state and the W order FIFO
      for (int s = 0; s < NS; s++) begin
        aw_lock[s] <= aw_gv[s] && !m_awready[s];
        ar_lock[s] <= ar_gv[s] && !m_arready[s];
        aw_lm[MW * s +: MW] <= aw_g[MW * s +: MW];
        ar_lm[MW * s +: MW] <= ar_g[MW * s +: MW];
        if (aw_gv[s] && m_awready[s]) aw_last[MW * s +: MW] <= aw_g[MW * s +: MW];
        if (ar_gv[s] && m_arready[s]) ar_last[MW * s +: MW] <= ar_g[MW * s +: MW];
        push = aw_gv[s] && m_awready[s];
        pop  = m_wvalid[s] && m_wready[s] && m_wlast[s];
        c = wf_cnt[FW * s +: FW];
        if (pop) begin
          for (int i = 0; i < FD - 1; i++) wf_q[MW * (FD * s + i) +: MW] <= wf_q[MW * (FD * s + i + 1) +: MW];
          c = c - 1'b1;
        end
        if (push) wf_q[MW * (FD * s + 32'(c)) +: MW] <= aw_g[MW * s +: MW];
        if (push) c = c + 1'b1;
        wf_cnt[FW * s +: FW] <= c;
      end
      // per manager: outstanding counts, targets, decode-error subordinate
      for (int m = 0; m < NM; m++) begin
        aw_hs = s_awvalid[m] && s_awready[m];
        b_hs  = s_bvalid[m] && s_bready[m];
        ar_hs = s_arvalid[m] && s_arready[m];
        r_hs  = s_rvalid[m] && s_rready[m] && s_rlast[m];
        wcnt[CW * m +: CW] <= wcnt[CW * m +: CW] + CW'(aw_hs) - CW'(b_hs);
        rcnt[CW * m +: CW] <= rcnt[CW * m +: CW] + CW'(ar_hs) - CW'(r_hs);
        if (aw_hs) wtgt[SW * m +: SW] <= aw_t[SW * m +: SW];
        if (ar_hs) rtgt[SW * m +: SW] <= ar_t[SW * m +: SW];
        // decode error: write
        if (aw_dec[m]) begin
          dw_act[m] <= 1'b1;
          dw_id[IDW * m +: IDW] <= s_awid[IDW * m +: IDW];
        end else if (dw_act[m] && s_wvalid[m] && s_wlast[m]) begin
          dw_act[m] <= 1'b0;
          dw_b[m]   <= 1'b1;
        end
        if (dw_b[m] && s_bready[m]) dw_b[m] <= 1'b0;
        // decode error: read
        if (ar_dec[m]) begin
          dr_act[m] <= 1'b1;
          dr_id[IDW * m +: IDW]  <= s_arid[IDW * m +: IDW];
          dr_left[8 * m +: 8]    <= s_arlen[8 * m +: 8];
        end else if (dr_act[m] && s_rready[m]) begin
          if (dr_left[8 * m +: 8] == 8'd0) dr_act[m] <= 1'b0;
          else dr_left[8 * m +: 8] <= dr_left[8 * m +: 8] - 8'd1;
        end
      end
    end
  end
endmodule
