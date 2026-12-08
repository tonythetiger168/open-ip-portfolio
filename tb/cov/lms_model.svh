// SPDX-License-Identifier: Apache-2.0
// LMS / HSS verification model for the coverage checkers (included inside a
// checker module): SHA-256 from FIPS 180-4, the SP 800-208 parameter tables
// and RFC 8554 algorithms 4b and 6a, run on the words an LMS_Verify_top
// engine took. The includer fills lm_r_* (the public key), lm_sq (signature
// stream words) and lm_mq (message words {last, nb, data}), then calls
// lm_model(); the result is in lm_e_ok / lm_e_code / lm_e_lvl, and lm_e_used /
// lm_e_mused are the words a correct engine takes to reach it.
  // ---------------- SHA-256 (FIPS 180-4) ----------------
  localparam logic [32*64-1:0] lm_K = {
    32'h428a2f98, 32'h71374491, 32'hb5c0fbcf, 32'he9b5dba5, 32'h3956c25b, 32'h59f111f1, 32'h923f82a4, 32'hab1c5ed5,
    32'hd807aa98, 32'h12835b01, 32'h243185be, 32'h550c7dc3, 32'h72be5d74, 32'h80deb1fe, 32'h9bdc06a7, 32'hc19bf174,
    32'he49b69c1, 32'hefbe4786, 32'h0fc19dc6, 32'h240ca1cc, 32'h2de92c6f, 32'h4a7484aa, 32'h5cb0a9dc, 32'h76f988da,
    32'h983e5152, 32'ha831c66d, 32'hb00327c8, 32'hbf597fc7, 32'hc6e00bf3, 32'hd5a79147, 32'h06ca6351, 32'h14292967,
    32'h27b70a85, 32'h2e1b2138, 32'h4d2c6dfc, 32'h53380d13, 32'h650a7354, 32'h766a0abb, 32'h81c2c92e, 32'h92722c85,
    32'ha2bfe8a1, 32'ha81a664b, 32'hc24b8b70, 32'hc76c51a3, 32'hd192e819, 32'hd6990624, 32'hf40e3585, 32'h106aa070,
    32'h19a4c116, 32'h1e376c08, 32'h2748774c, 32'h34b0bcb5, 32'h391c0cb3, 32'h4ed8aa4a, 32'h5b9cca4f, 32'h682e6ff3,
    32'h748f82ee, 32'h78a5636f, 32'h84c87814, 32'h8cc70208, 32'h90befffa, 32'ha4506ceb, 32'hbef9a3f7, 32'hc67178f2};
  function automatic logic [31:0] lm_rotr(input logic [31:0] x, input int n);
    lm_rotr = (x >> n) | (x << (32 - n));
  endfunction
  function automatic logic [255:0] lm_compress(input logic [255:0] h, input logic [511:0] m);
    logic [31:0] w [0:63];
    logic [31:0] a, b, c, d, e, f, g, hh, x, y;
    for (int t = 0; t < 16; t++) w[t] = m[32 * (15 - t) +: 32];
    for (int t = 16; t < 64; t++)
      w[t] = (lm_rotr(w[t - 2], 17) ^ lm_rotr(w[t - 2], 19) ^ (w[t - 2] >> 10)) + w[t - 7]
             + (lm_rotr(w[t - 15], 7) ^ lm_rotr(w[t - 15], 18) ^ (w[t - 15] >> 3)) + w[t - 16];
    a = h[255:224]; b = h[223:192]; c = h[191:160]; d = h[159:128];
    e = h[127:96]; f = h[95:64]; g = h[63:32]; hh = h[31:0];
    for (int t = 0; t < 64; t++) begin
      x = hh + (lm_rotr(e, 6) ^ lm_rotr(e, 11) ^ lm_rotr(e, 25)) + ((e & f) ^ (~e & g)) + lm_K[32 * (63 - t) +: 32] + w[t];
      y = (lm_rotr(a, 2) ^ lm_rotr(a, 13) ^ lm_rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c));
      hh = g; g = f; f = e; e = d + x; d = c; c = b; b = a; a = x + y;
    end
    lm_compress = {h[255:224] + a, h[223:192] + b, h[191:160] + c, h[159:128] + d,
                h[127:96] + e, h[95:64] + f, h[63:32] + g, h[31:0] + hh};
  endfunction
  typedef byte unsigned lm_bq_t[$];
  // SHA-256 of a byte string, truncated to n bytes (zeros below), top aligned
  function automatic logic [255:0] lm_H(input lm_bq_t m, input int n);
    logic [255:0] h;
    logic [511:0] b;
    lm_bq_t p;
    longint bits;
    p = m;
    bits = 64'(m.size()) * 8;
    p.push_back(8'h80);
    while (p.size() % 64 != 56) p.push_back(8'h00);
    for (int k = 7; k >= 0; k--) p.push_back(8'(bits >> (8 * k)));
    h = {32'h6a09e667, 32'hbb67ae85, 32'h3c6ef372, 32'ha54ff53a, 32'h510e527f, 32'h9b05688c, 32'h1f83d9ab, 32'h5be0cd19};
    for (int i = 0; i < p.size(); i += 64) begin
      for (int k = 0; k < 64; k++) b[511 - 8 * k -: 8] = p[i + k];
      h = lm_compress(h, b);
    end
    return n == 24 ? {h[255:64], 64'd0} : h;
  endfunction

  // ---------------- SP 800-208 parameter sets ----------------
  function automatic bit lm_lms_known(input logic [31:0] t); return t >= 5 && t <= 14; endfunction
  function automatic bit lm_ots_known(input logic [31:0] t); return t >= 1 && t <= 8; endfunction
  function automatic int lm_lms_n(input logic [31:0] t); return t >= 10 ? 24 : 32; endfunction
  function automatic int lm_lms_h(input logic [31:0] t); return 5 * ((t - 5) % 5 + 1); endfunction
  function automatic int lm_ots_n(input logic [31:0] t); return t >= 5 ? 24 : 32; endfunction
  function automatic int lm_ots_w(input logic [31:0] t); return 1 << ((t - 1) % 4); endfunction
  function automatic int lm_ots_p(input logic [31:0] t);
    int pt [8] = '{265, 133, 67, 34, 200, 101, 51, 26};
    return pt[t - 1];
  endfunction
  function automatic int lm_ots_ls(input logic [31:0] t);
    int lt [8] = '{7, 6, 4, 0, 8, 6, 4, 0};
    return lt[t - 1];
  endfunction
  function automatic bit lm_pair_ok(input logic [31:0] l, input logic [31:0] o);
    return lm_lms_known(l) && lm_ots_known(o) && lm_lms_n(l) == lm_ots_n(o);
  endfunction

  // ---------------- recording ----------------
  logic [31:0]  lm_sq [$];
  logic [35:0]  lm_mq [$];                   // {last, nb, data}
  logic [3:0]   lm_r_L;
  logic [31:0]  lm_r_lms, lm_r_ots;
  logic [127:0] lm_r_I;
  logic [255:0] lm_r_T;
  int           lm_pos, lm_mpos;

  function automatic logic [31:0] lm_take();
    if (lm_pos >= lm_sq.size()) begin lm_pos++; return '0; end
    lm_pos++;
    return lm_sq[lm_pos - 1];
  endfunction
  function automatic void lm_push_be(ref lm_bq_t b, input logic [31:0] w, input int k);
    for (int j = 0; j < k; j++) b.push_back(w[31 - 8 * j -: 8]);
  endfunction
  function automatic void lm_push_v(ref lm_bq_t b, input logic [255:0] v, input int n);
    for (int j = 0; j < n; j++) b.push_back(v[255 - 8 * j -: 8]);
  endfunction
  function automatic logic [255:0] lm_take_v(input int n);
    logic [255:0] v = '0;
    for (int j = 0; j < n / 4; j++) v[255 - 32 * j -: 32] = lm_take();
    return v;
  endfunction
  function automatic lm_bq_t lm_pre(input logic [127:0] I, input logic [31:0] x, input logic [15:0] d);
    lm_bq_t b;
    for (int j = 0; j < 16; j++) b.push_back(I[127 - 8 * j -: 8]);
    lm_push_be(b, x, 4);
    b.push_back(d[15:8]); b.push_back(d[7:0]);
    return b;
  endfunction
  function automatic int lm_coef(input logic [271:0] S, input int i, input int w);
    logic [271:0] t = S << (i * w);
    return int'(t[271:264] >> (8 - w));
  endfunction

  // the expected result of the recorded run
  bit lm_e_ok;
  int lm_e_code, lm_e_lvl, lm_e_used, lm_e_mused;
  // coverage of the last result
  int lm_c_lmst [0:7], lm_c_otst [0:7];
  int lm_c_nlev, lm_c_mlen;
  task automatic lm_model();
    logic [31:0] lt, ot, xl, xo, q;
    logic [127:0] I, xI;
    logic [255:0] T, xT, C, tmp, Kc, node_v, path;
    logic [271:0] S;
    lm_bq_t b, m, z;
    int n, h, w, p, ls, L, cs, node;
    lm_pos = 0; lm_mpos = 0;
    lm_e_ok = 0; lm_e_lvl = 0; lm_e_code = 0;
    L = lm_r_L; lt = lm_r_lms; ot = lm_r_ots; I = lm_r_I; T = lm_r_T;
    lm_c_nlev = L; lm_c_mlen = -1;
    for (int k = 0; k < 8; k++) begin lm_c_lmst[k] = -1; lm_c_otst[k] = -1; end
    if (!(L >= 1 && L <= 8) || !lm_pair_ok(lt, ot)) begin lm_e_code = 1; lm_e_used = 0; lm_e_mused = 0; return; end
    if (lm_take() != L - 1) begin lm_e_code = 2; lm_e_used = lm_pos; lm_e_mused = 0; return; end
    for (int l = 0; l < L; l++) begin
      lm_e_lvl = l;
      n = lm_lms_n(lt); h = lm_lms_h(lt); w = lm_ots_w(ot); p = lm_ots_p(ot); ls = lm_ots_ls(ot);
      q = lm_take();
      if ((q >> h) != 0) begin lm_e_code = 5; lm_e_used = lm_pos; lm_e_mused = lm_mpos; return; end
      if (lm_take() != ot) begin lm_e_code = 3; lm_e_used = lm_pos; lm_e_mused = lm_mpos; return; end
      C = lm_take_v(n);
      m = {};
      if (l < L - 1) begin
        xl = lm_take(); xo = lm_take();
        if (!lm_pair_ok(xl, xo)) begin lm_e_code = 6; lm_e_used = lm_pos; lm_e_mused = lm_mpos; return; end
        xI = lm_take_v(16) >> 128;
        xT = lm_take_v(lm_ots_n(xo));
        lm_push_be(m, xl, 4); lm_push_be(m, xo, 4);
        for (int j = 0; j < 16; j++) m.push_back(xI[127 - 8 * j -: 8]);
        lm_push_v(m, xT, lm_ots_n(xo));
      end else begin
        while (lm_mpos < lm_mq.size()) begin
          logic [35:0] e;
          e = lm_mq[lm_mpos]; lm_mpos++;
          lm_push_be(m, e[31:0], e[35] ? (e[34:32] > 4 ? 4 : int'(e[34:32])) : 4);
          if (e[35]) break;
        end
        lm_c_mlen = m.size();
      end
      // Q = lm_H(I || q || D_MESG || C || message), checksum
      b = lm_pre(I, q, 16'h8181); lm_push_v(b, C, n);
      foreach (m[j]) b.push_back(m[j]);
      tmp = lm_H(b, n);
      S = {tmp, 16'd0};
      cs = 0;
      for (int i = 0; i < n * 8 / w; i++) cs += (1 << w) - 1 - lm_coef(S, i, w);
      cs = (cs << ls) & 16'hFFFF;
      if (n == 24) S[79:64] = 16'(cs); else S[15:0] = 16'(cs);
      // chains, Kc = lm_H(I || q || D_PBLC || z[0] .. z[p-1])
      z = lm_pre(I, q, 16'h8080);
      for (int i = 0; i < p; i++) begin
        tmp = lm_take_v(n);
        for (int j = lm_coef(S, i, w); j < (1 << w) - 1; j++) begin
          b = lm_pre(I, q, 16'(i));              // I || q || u16(i) || u8(j) || tmp
          b.push_back(8'(j));
          lm_push_v(b, tmp, n);
          tmp = lm_H(b, n);
        end
        lm_push_v(z, tmp, n);
      end
      Kc = lm_H(z, n);
      if (lm_take() != lt) begin lm_e_code = 4; lm_e_used = lm_pos; lm_e_mused = lm_mpos; return; end
      node = (1 << h) + q;
      b = lm_pre(I, node, 16'h8282); lm_push_v(b, Kc, n);
      node_v = lm_H(b, n);
      for (int k = 0; k < h; k++) begin
        path = lm_take_v(n);
        b = lm_pre(I, node >> 1, 16'h8383);
        if (node % 2 == 1) begin lm_push_v(b, path, n); lm_push_v(b, node_v, n); end
        else begin lm_push_v(b, node_v, n); lm_push_v(b, path, n); end
        node_v = lm_H(b, n);
        node = node >> 1;
      end
      lm_c_lmst[l] = lt; lm_c_otst[l] = ot;
      if (node_v != (T & (n == 24 ? {{192{1'b1}}, 64'd0} : {256{1'b1}}))) begin
        lm_e_code = 7; lm_e_used = lm_pos; lm_e_mused = lm_mpos; return;
      end
      if (l < L - 1) begin lt = xl; ot = xo; I = xI; T = xT; end
    end
    lm_e_ok = 1; lm_e_code = 0; lm_e_lvl = L - 1; lm_e_used = lm_pos; lm_e_mused = lm_mpos;
  endtask

