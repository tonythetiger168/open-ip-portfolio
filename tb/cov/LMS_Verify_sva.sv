// SPDX-License-Identifier: Apache-2.0
// LMS_Verify: concurrent SVA against a model built from the ports alone,
// plus functional coverage. The model
//  * records the public key at start and every signature word and message
//    word the core takes while busy;
//  * at done, runs its own LMS / HSS verification on what was taken (RFC
//    8554 algorithms 4b and 6a with its own SHA-256 from FIPS 180-4, the
//    parameter tables of SP 800-208), in the order of the core's stream
//    format, and predicts ok, err_code, err_lvl, and the exact number of
//    signature and message words the core had to take to reach that result;
//  * checks the handshake rules on every clock: both streams are drained
//    while idle, never both open while busy, the message only at the last
//    level after C, done a single-clock pulse that ends busy.
`include "cov_macros.svh"
module LMS_Verify_sva (
  input logic          clk, rst_n,
  input logic          start, clr,
  input logic [3:0]    pk_L,
  input logic [31:0]   pk_lms, pk_ots,
  input logic [127:0]  pk_I,
  input logic [255:0]  pk_T,
  input logic          s_valid,
  input logic [31:0]   s_data,
  input logic          s_ready,
  input logic          m_valid,
  input logic [31:0]   m_data,
  input logic          m_last,
  input logic [2:0]    m_nb,
  input logic          m_ready,
  input logic          busy, done, ok,
  input logic [2:0]    err_code, err_lvl
);
  `COV_CLOCKING(clk, !rst_n)

  // ---------------- SHA-256 (FIPS 180-4) ----------------
  localparam logic [32*64-1:0] K = {
    32'h428a2f98, 32'h71374491, 32'hb5c0fbcf, 32'he9b5dba5, 32'h3956c25b, 32'h59f111f1, 32'h923f82a4, 32'hab1c5ed5,
    32'hd807aa98, 32'h12835b01, 32'h243185be, 32'h550c7dc3, 32'h72be5d74, 32'h80deb1fe, 32'h9bdc06a7, 32'hc19bf174,
    32'he49b69c1, 32'hefbe4786, 32'h0fc19dc6, 32'h240ca1cc, 32'h2de92c6f, 32'h4a7484aa, 32'h5cb0a9dc, 32'h76f988da,
    32'h983e5152, 32'ha831c66d, 32'hb00327c8, 32'hbf597fc7, 32'hc6e00bf3, 32'hd5a79147, 32'h06ca6351, 32'h14292967,
    32'h27b70a85, 32'h2e1b2138, 32'h4d2c6dfc, 32'h53380d13, 32'h650a7354, 32'h766a0abb, 32'h81c2c92e, 32'h92722c85,
    32'ha2bfe8a1, 32'ha81a664b, 32'hc24b8b70, 32'hc76c51a3, 32'hd192e819, 32'hd6990624, 32'hf40e3585, 32'h106aa070,
    32'h19a4c116, 32'h1e376c08, 32'h2748774c, 32'h34b0bcb5, 32'h391c0cb3, 32'h4ed8aa4a, 32'h5b9cca4f, 32'h682e6ff3,
    32'h748f82ee, 32'h78a5636f, 32'h84c87814, 32'h8cc70208, 32'h90befffa, 32'ha4506ceb, 32'hbef9a3f7, 32'hc67178f2};
  function automatic logic [31:0] rotr(input logic [31:0] x, input int n);
    rotr = (x >> n) | (x << (32 - n));
  endfunction
  function automatic logic [255:0] compress(input logic [255:0] h, input logic [511:0] m);
    logic [31:0] w [0:63];
    logic [31:0] a, b, c, d, e, f, g, hh, x, y;
    for (int t = 0; t < 16; t++) w[t] = m[32 * (15 - t) +: 32];
    for (int t = 16; t < 64; t++)
      w[t] = (rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >> 10)) + w[t - 7]
             + (rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >> 3)) + w[t - 16];
    a = h[255:224]; b = h[223:192]; c = h[191:160]; d = h[159:128];
    e = h[127:96]; f = h[95:64]; g = h[63:32]; hh = h[31:0];
    for (int t = 0; t < 64; t++) begin
      x = hh + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + K[32 * (63 - t) +: 32] + w[t];
      y = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
      hh = g; g = f; f = e; e = d + x; d = c; c = b; b = a; a = x + y;
    end
    compress = {h[255:224] + a, h[223:192] + b, h[191:160] + c, h[159:128] + d,
                h[127:96] + e, h[95:64] + f, h[63:32] + g, h[31:0] + hh};
  endfunction
  typedef byte unsigned bq_t[$];
  // SHA-256 of a byte string, truncated to n bytes (zeros below), top aligned
  function automatic logic [255:0] H(input bq_t m, input int n);
    logic [255:0] h;
    logic [511:0] b;
    bq_t p;
    longint bits;
    p = m;
    bits = 64'(m.size()) * 8;
    p.push_back(8'h80);
    while (p.size() % 64 != 56) p.push_back(8'h00);
    for (int k = 7; k >= 0; k--) p.push_back(8'(bits >> (8 * k)));
    h = {32'h6a09e667, 32'hbb67ae85, 32'h3c6ef372, 32'ha54ff53a, 32'h510e527f, 32'h9b05688c, 32'h1f83d9ab, 32'h5be0cd19};
    for (int i = 0; i < p.size(); i += 64) begin
      for (int k = 0; k < 64; k++) b[511 - 8 * k -: 8] = p[i + k];
      h = compress(h, b);
    end
    return n == 24 ? {h[255:64], 64'd0} : h;
  endfunction

  // ---------------- SP 800-208 parameter sets ----------------
  function automatic bit lms_known(input logic [31:0] t); return t >= 5 && t <= 14; endfunction
  function automatic bit ots_known(input logic [31:0] t); return t >= 1 && t <= 8; endfunction
  function automatic int lms_n(input logic [31:0] t); return t >= 10 ? 24 : 32; endfunction
  function automatic int lms_h(input logic [31:0] t); return 5 * ((t - 5) % 5 + 1); endfunction
  function automatic int ots_n(input logic [31:0] t); return t >= 5 ? 24 : 32; endfunction
  function automatic int ots_w(input logic [31:0] t); return 1 << ((t - 1) % 4); endfunction
  function automatic int ots_p(input logic [31:0] t);
    int pt [8] = '{265, 133, 67, 34, 200, 101, 51, 26};
    return pt[t - 1];
  endfunction
  function automatic int ots_ls(input logic [31:0] t);
    int lt [8] = '{7, 6, 4, 0, 8, 6, 4, 0};
    return lt[t - 1];
  endfunction
  function automatic bit pair_ok(input logic [31:0] l, input logic [31:0] o);
    return lms_known(l) && ots_known(o) && lms_n(l) == ots_n(o);
  endfunction

  // ---------------- recording ----------------
  logic [31:0]  sq [$];
  logic [34:0]  mq [$];                   // {last, nb, data}
  logic [3:0]   r_L;
  logic [31:0]  r_lms, r_ots;
  logic [127:0] r_I;
  logic [255:0] r_T;
  bit           active;
  int           pos, mpos;

  function automatic logic [31:0] take();
    if (pos >= sq.size()) begin pos++; return '0; end
    pos++;
    return sq[pos - 1];
  endfunction
  function automatic void push_be(ref bq_t b, input logic [31:0] w, input int k);
    for (int j = 0; j < k; j++) b.push_back(w[31 - 8 * j -: 8]);
  endfunction
  function automatic void push_v(ref bq_t b, input logic [255:0] v, input int n);
    for (int j = 0; j < n; j++) b.push_back(v[255 - 8 * j -: 8]);
  endfunction
  function automatic logic [255:0] take_v(input int n);
    logic [255:0] v = '0;
    for (int j = 0; j < n / 4; j++) v[255 - 32 * j -: 32] = take();
    return v;
  endfunction
  function automatic bq_t pre(input logic [127:0] I, input logic [31:0] x, input logic [15:0] d);
    bq_t b;
    for (int j = 0; j < 16; j++) b.push_back(I[127 - 8 * j -: 8]);
    push_be(b, x, 4);
    b.push_back(d[15:8]); b.push_back(d[7:0]);
    return b;
  endfunction
  function automatic int coef(input logic [271:0] S, input int i, input int w);
    logic [271:0] t = S << (i * w);
    return int'(t[271:264] >> (8 - w));
  endfunction

  // the expected result of the recorded run
  bit e_ok;
  int e_code, e_lvl, e_used, e_mused;
  // coverage of the last result
  int c_lmst [0:7], c_otst [0:7];
  int c_nlev, c_mlen;
  task automatic model();
    logic [31:0] lt, ot, xl, xo, q;
    logic [127:0] I, xI;
    logic [255:0] T, xT, C, tmp, Kc, node_v, path;
    logic [271:0] S;
    bq_t b, m, z;
    int n, h, w, p, ls, L, cs, node;
    pos = 0; mpos = 0;
    e_ok = 0; e_lvl = 0; e_code = 0;
    L = r_L; lt = r_lms; ot = r_ots; I = r_I; T = r_T;
    c_nlev = L; c_mlen = -1;
    for (int k = 0; k < 8; k++) begin c_lmst[k] = -1; c_otst[k] = -1; end
    if (!(L >= 1 && L <= 8) || !pair_ok(lt, ot)) begin e_code = 1; e_used = 0; e_mused = 0; return; end
    if (take() != L - 1) begin e_code = 2; e_used = pos; e_mused = 0; return; end
    for (int l = 0; l < L; l++) begin
      e_lvl = l;
      n = lms_n(lt); h = lms_h(lt); w = ots_w(ot); p = ots_p(ot); ls = ots_ls(ot);
      q = take();
      if ((q >> h) != 0) begin e_code = 5; e_used = pos; e_mused = mpos; return; end
      if (take() != ot) begin e_code = 3; e_used = pos; e_mused = mpos; return; end
      C = take_v(n);
      m = {};
      if (l < L - 1) begin
        xl = take(); xo = take();
        if (!pair_ok(xl, xo)) begin e_code = 6; e_used = pos; e_mused = mpos; return; end
        xI = take_v(16) >> 128;
        xT = take_v(ots_n(xo));
        push_be(m, xl, 4); push_be(m, xo, 4);
        for (int j = 0; j < 16; j++) m.push_back(xI[127 - 8 * j -: 8]);
        push_v(m, xT, ots_n(xo));
      end else begin
        while (mpos < mq.size()) begin
          logic [34:0] e;
          e = mq[mpos]; mpos++;
          push_be(m, e[31:0], e[34] ? (e[34:32] > 4 ? 4 : int'(e[34:32])) : 4);
          if (e[34]) break;
        end
        c_mlen = m.size();
      end
      // Q = H(I || q || D_MESG || C || message), checksum
      b = pre(I, q, 16'h8181); push_v(b, C, n);
      foreach (m[j]) b.push_back(m[j]);
      tmp = H(b, n);
      S = {tmp, 16'd0};
      cs = 0;
      for (int i = 0; i < n * 8 / w; i++) cs += (1 << w) - 1 - coef(S, i, w);
      cs = (cs << ls) & 16'hFFFF;
      if (n == 24) S[79:64] = 16'(cs); else S[15:0] = 16'(cs);
      // chains, Kc = H(I || q || D_PBLC || z[0] .. z[p-1])
      z = pre(I, q, 16'h8080);
      for (int i = 0; i < p; i++) begin
        tmp = take_v(n);
        for (int j = coef(S, i, w); j < (1 << w) - 1; j++) begin
          b = pre(I, q, 16'(i));              // I || q || u16(i) || u8(j) || tmp
          b.push_back(8'(j));
          push_v(b, tmp, n);
          tmp = H(b, n);
        end
        push_v(z, tmp, n);
      end
      Kc = H(z, n);
      if (take() != lt) begin e_code = 4; e_used = pos; e_mused = mpos; return; end
      node = (1 << h) + q;
      b = pre(I, node, 16'h8282); push_v(b, Kc, n);
      node_v = H(b, n);
      for (int k = 0; k < h; k++) begin
        path = take_v(n);
        b = pre(I, node >> 1, 16'h8383);
        if (node % 2 == 1) begin push_v(b, path, n); push_v(b, node_v, n); end
        else begin push_v(b, node_v, n); push_v(b, path, n); end
        node_v = H(b, n);
        node = node >> 1;
      end
      c_lmst[l] = lt; c_otst[l] = ot;
      if (node_v != (T & (n == 24 ? {{192{1'b1}}, 64'd0} : {256{1'b1}}))) begin
        e_code = 7; e_used = pos; e_mused = mpos; return;
      end
      if (l < L - 1) begin lt = xl; ot = xo; I = xI; T = xT; end
    end
    e_ok = 1; e_code = 0; e_lvl = L - 1; e_used = pos; e_mused = mpos;
  endtask

  // ---------------- run tracking ----------------
  int n_done = 0;
  bit v_gap_s, v_gap_m, v_clr_busy, v_start_busy, v_hss_spk, v_q0, v_qmax;
  bit v_empty_msg, v_idle_drop;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      active <= 1'b0;
      sq.delete(); mq.delete();
    end else begin
      if (clr) begin
        if (busy) v_clr_busy <= 1;
        active <= 1'b0;
        sq.delete(); mq.delete();
      end else if (start && !busy) begin
        active <= 1'b1;
        sq.delete(); mq.delete();
        r_L <= pk_L; r_lms <= pk_lms; r_ots <= pk_ots; r_I <= pk_I; r_T <= pk_T;
      end else begin
        if (start && busy) v_start_busy <= 1;
        if (busy && s_valid && s_ready) sq.push_back(s_data);
        if (busy && m_valid && m_ready) mq.push_back({m_last, m_nb, m_data});
        if (busy && s_ready && !s_valid) v_gap_s <= 1;
        if (busy && m_ready && !m_valid) v_gap_m <= 1;
        if (!busy && (s_valid || m_valid)) v_idle_drop <= 1;
      end
    end
  end

  // checked at done: the model's verdict on what was taken; the assertions
  // read the registered results one clock later (done_q)
  bit res_ok = 1'b1, used_ok = 1'b1, done_q = 1'b0;
  int s_code = -1, s_lvl = -1, s_L = -1, s_nb = -1;
  int cv_lt = -1, cv_ot = -1;
  logic [63:0] tq [$];                    // (LMS type, LM-OTS type) of each level, for cg_types
  always @(posedge clk) begin
    done_q <= rst_n && done && active;
    s_code <= -1; s_lvl <= -1; s_L <= -1; s_nb <= -1;
    if (tq.size() != 0) begin
      cv_lt = int'(tq[0][63:32]); cv_ot = int'(tq[0][31:0]);
      tq.pop_front();
    end else begin
      cv_lt = -1; cv_ot = -1;
    end
    if (rst_n && done && active) begin
      model();
      res_ok <= ok == e_ok && int'(err_code) == e_code && int'(err_lvl) == e_lvl;
      used_ok <= sq.size() == e_used && mq.size() == e_mused;
      if (!(ok == e_ok && int'(err_code) == e_code && int'(err_lvl) == e_lvl))
        $display("LMS model: ok %0d code %0d lvl %0d, expected %0d %0d %0d", ok, err_code, err_lvl, e_ok, e_code, e_lvl);
      if (!(sq.size() == e_used && mq.size() == e_mused))
        $display("LMS model: took %0d / %0d words, expected %0d / %0d", sq.size(), mq.size(), e_used, e_mused);
      n_done++;
      if (e_ok && r_L > 1) v_hss_spk <= 1;
      if (e_ok && r_L == 1 && sq.size() > 1 && sq[1] == 0) v_q0 <= 1;
      if (e_ok && r_L == 1 && sq.size() > 1 && sq[1] == (1 << lms_h(r_lms)) - 1) v_qmax <= 1;
      if (e_ok && c_mlen == 0) v_empty_msg <= 1;
      s_code <= e_code; s_lvl <= e_lvl;
      s_L <= e_ok ? int'(r_L) : -1;
      s_nb <= (e_ok && mq.size() > 0) ? int'(mq[mq.size() - 1][34:32]) : -1;
      for (int k = 0; k < 8; k++) if (c_lmst[k] >= 0) tq.push_back({32'(c_lmst[k]), 32'(c_otst[k])});
    end
  end

  // ---------------- assertions ----------------
  `SVA_IMP(a_result, done_q, res_ok)
  `SVA_IMP(a_words_taken, done_q, used_ok)
  `SVA_IMP(a_ok_code, ok, err_code == 3'd0)
  `SVA_NXT(a_done_pulse, done, !done)
  `SVA_IMP(a_done_idle, done, !busy)
  `SVA_INV(a_idle_drains, busy || s_ready && m_ready)
  `SVA_INV(a_one_stream, !busy || !(s_ready && m_ready))
  `SVA_NXT(a_start, start && !busy && !clr, busy || done)
  `SVA_NXT(a_clr, clr, !busy && !done)
  `SVA_RST(a_reset, 1'b1, !busy && !done && !ok && err_code == 3'd0 && s_ready && m_ready)

  // ---------------- functional coverage ----------------
  // the LMS and LM-OTS types of every level reached, one level a clock after done
  covergroup cg_types @(negedge clk);
    option.per_instance = 1;
    cp_lms: coverpoint cv_lt iff (cv_lt >= 0) { bins t[] = {[5:14]}; }
    cp_ots: coverpoint cv_ot iff (cv_ot >= 0) { bins t[] = {[1:8]}; }
  endgroup
  cg_types u_cg_types = new;
  covergroup cg_result @(negedge clk);
    option.per_instance = 1;
    cp_code: coverpoint s_code iff (s_code >= 0) { bins c[] = {[0:7]}; }
    cp_lvl: coverpoint s_lvl iff (s_code >= 0) { bins l[] = {0, 1, 2, 7}; }
    cp_levels: coverpoint s_L iff (s_L >= 0) { bins l[] = {1, 2, 3, 8}; }
    cp_tail: coverpoint s_nb iff (s_nb >= 0) { bins b[] = {[0:4]}; }
  endgroup
  cg_result u_cg_result = new;
  `FC(hss_valid, v_hss_spk)
  `FC(leaf_q_0, v_q0)
  `FC(leaf_q_max, v_qmax)
  `FC(empty_message, v_empty_msg)
  `FC(sig_gap, v_gap_s)
  `FC(msg_gap, v_gap_m)
  `FC(words_dropped_idle, v_idle_drop)
  `FC(clr_while_busy, v_clr_busy)
  `FC(start_while_busy_ignored, v_start_busy)
  `FC_RST(reset_while_busy, rst_n && busy ##1 !rst_n)
endmodule

bind LMS_Verify_top LMS_Verify_sva u_sva (.*);
