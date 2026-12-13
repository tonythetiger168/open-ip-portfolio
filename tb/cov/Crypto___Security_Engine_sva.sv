// SPDX-License-Identifier: Apache-2.0
// SHA-256 / SHA-384 / SHA-512 and HMAC engine: the checker keeps its own
// copy of the message and key blocks from the write ports and, on each
// accepted start, computes the expected digest with a behavioural SHA-2
// (byte-array padding, full message schedule, 64-bit words for SHA-384 /
// SHA-512, 32-bit words for SHA-256; no shared code with the RTL). It
// checks the digest at done, the done latency, busy, and the irq rules.
`include "cov_macros.svh"
module Crypto___Security_Engine_sva (
  input logic         clk, rst_n, msg_we, key_we, start, mode, busy, done, irq,
  input logic [2:0]   msg_widx, key_widx,
  input logic [127:0] msg, key,
  input logic [7:0]   msg_len,
  input logic [1:0]   alg,
  input logic [511:0] digest
);
  `COV_CLOCKING(clk, !rst_n)

  localparam logic [63:0] K [0:79] = '{
    64'h428a2f98d728ae22, 64'h7137449123ef65cd, 64'hb5c0fbcfec4d3b2f, 64'he9b5dba58189dbbc,
    64'h3956c25bf348b538, 64'h59f111f1b605d019, 64'h923f82a4af194f9b, 64'hab1c5ed5da6d8118,
    64'hd807aa98a3030242, 64'h12835b0145706fbe, 64'h243185be4ee4b28c, 64'h550c7dc3d5ffb4e2,
    64'h72be5d74f27b896f, 64'h80deb1fe3b1696b1, 64'h9bdc06a725c71235, 64'hc19bf174cf692694,
    64'he49b69c19ef14ad2, 64'hefbe4786384f25e3, 64'h0fc19dc68b8cd5b5, 64'h240ca1cc77ac9c65,
    64'h2de92c6f592b0275, 64'h4a7484aa6ea6e483, 64'h5cb0a9dcbd41fbd4, 64'h76f988da831153b5,
    64'h983e5152ee66dfab, 64'ha831c66d2db43210, 64'hb00327c898fb213f, 64'hbf597fc7beef0ee4,
    64'hc6e00bf33da88fc2, 64'hd5a79147930aa725, 64'h06ca6351e003826f, 64'h142929670a0e6e70,
    64'h27b70a8546d22ffc, 64'h2e1b21385c26c926, 64'h4d2c6dfc5ac42aed, 64'h53380d139d95b3df,
    64'h650a73548baf63de, 64'h766a0abb3c77b2a8, 64'h81c2c92e47edaee6, 64'h92722c851482353b,
    64'ha2bfe8a14cf10364, 64'ha81a664bbc423001, 64'hc24b8b70d0f89791, 64'hc76c51a30654be30,
    64'hd192e819d6ef5218, 64'hd69906245565a910, 64'hf40e35855771202a, 64'h106aa07032bbd1b8,
    64'h19a4c116b8d2d0c8, 64'h1e376c085141ab53, 64'h2748774cdf8eeb99, 64'h34b0bcb5e19b48a8,
    64'h391c0cb3c5c95a63, 64'h4ed8aa4ae3418acb, 64'h5b9cca4f7763e373, 64'h682e6ff3d6b2b8a3,
    64'h748f82ee5defb2fc, 64'h78a5636f43172f60, 64'h84c87814a1f0ab72, 64'h8cc702081a6439ec,
    64'h90befffa23631e28, 64'ha4506cebde82bde9, 64'hbef9a3f7b2c67915, 64'hc67178f2e372532b,
    64'hca273eceea26619c, 64'hd186b8c721c0c207, 64'heada7dd6cde0eb1e, 64'hf57d4f7fee6ed178,
    64'h06f067aa72176fba, 64'h0a637dc5a2c898a6, 64'h113f9804bef90dae, 64'h1b710b35131c471b,
    64'h28db77f523047d84, 64'h32caab7b40c72493, 64'h3c9ebe0a15c9bebc, 64'h431d67c49c100d4c,
    64'h4cc5d4becb3e42b6, 64'h597f299cfc657e2a, 64'h5fcb6fab3ad6faec, 64'h6c44198c4a475817};

  function automatic logic [63:0] rotr(input logic [63:0] x, input int n, input bit w64);
    if (w64) return (x >> n) | (x << (64 - n));
    return {32'h0, (x[31:0] >> n) | (x[31:0] << (32 - n))};
  endfunction

  // SHA-2 (a: 0 SHA-256, 1 SHA-384, 2 SHA-512) of b[0:n-1] (n <= 256),
  // the digest right-aligned
  function automatic logic [511:0] sha(input logic [7:0] b [0:383], input int n, input logic [1:0] a);
    logic [7:0]  p [0:383];
    logic [63:0] h [0:7], w [0:79];
    logic [63:0] va, vb, vc, vd, ve, vf, vg, vh, s0, s1, t1, t2, m;
    int nb, bs, ws, nr;
    logic [127:0] bits;
    bit w64;
    w64 = a != 2'd0;
    bs = w64 ? 128 : 64; ws = w64 ? 8 : 4; nr = w64 ? 80 : 64;
    m = w64 ? '1 : 64'hFFFF_FFFF;
    if (a == 2'd0) h = '{64'h6a09e667, 64'hbb67ae85, 64'h3c6ef372, 64'ha54ff53a,
                         64'h510e527f, 64'h9b05688c, 64'h1f83d9ab, 64'h5be0cd19};
    else if (a == 2'd1) h = '{64'hcbbb9d5dc1059ed8, 64'h629a292a367cd507, 64'h9159015a3070dd17, 64'h152fecd8f70e5939,
                              64'h67332667ffc00b31, 64'h8eb44a8768581511, 64'hdb0c2e0d64f98fa7, 64'h47b5481dbefa4fa4};
    else h = '{64'h6a09e667f3bcc908, 64'hbb67ae8584caa73b, 64'h3c6ef372fe94f82b, 64'ha54ff53a5f1d36f1,
               64'h510e527fade682d1, 64'h9b05688c2b3e6c1f, 64'h1f83d9abfb41bd6b, 64'h5be0cd19137e2179};
    nb = (n + 1 + 2 * ws + bs - 1) / bs;
    bits = 128'(n) * 8;
    for (int i = 0; i < 384; i++) p[i] = i < n ? b[i] : i == n ? 8'h80 : 8'h00;
    for (int i = 0; i < 2 * ws; i++) p[nb * bs - 1 - i] = bits[8 * i +: 8];
    for (int blk = 0; blk < 3; blk++) if (blk < nb) begin
      for (int t = 0; t < nr; t++)
        if (t < 16) begin
          w[t] = 0;
          for (int j = 0; j < ws; j++) w[t] = (w[t] << 8) | 64'(p[blk * bs + ws * t + j]);
        end else if (w64) begin
          s0 = rotr(w[t-15], 1, 1) ^ rotr(w[t-15], 8, 1) ^ (w[t-15] >> 7);
          s1 = rotr(w[t-2], 19, 1) ^ rotr(w[t-2], 61, 1) ^ (w[t-2] >> 6);
          w[t] = w[t-16] + s0 + w[t-7] + s1;
        end else begin
          s0 = rotr(w[t-15], 7, 0) ^ rotr(w[t-15], 18, 0) ^ (w[t-15] >> 3);
          s1 = rotr(w[t-2], 17, 0) ^ rotr(w[t-2], 19, 0) ^ (w[t-2] >> 10);
          w[t] = (w[t-16] + s0 + w[t-7] + s1) & m;
        end
      {va, vb, vc, vd, ve, vf, vg, vh} = {h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]};
      for (int t = 0; t < nr; t++) begin
        if (w64) begin
          t1 = vh + (rotr(ve, 14, 1) ^ rotr(ve, 18, 1) ^ rotr(ve, 41, 1)) + ((ve & vf) ^ (~ve & vg)) + K[t] + w[t];
          t2 = (rotr(va, 28, 1) ^ rotr(va, 34, 1) ^ rotr(va, 39, 1)) + ((va & vb) ^ (va & vc) ^ (vb & vc));
        end else begin
          t1 = vh + (rotr(ve, 6, 0) ^ rotr(ve, 11, 0) ^ rotr(ve, 25, 0)) + ((ve & vf) ^ (~ve & vg) & m) +
               (K[t] >> 32) + w[t];
          t2 = (rotr(va, 2, 0) ^ rotr(va, 13, 0) ^ rotr(va, 22, 0)) + ((va & vb) ^ (va & vc) ^ (vb & vc));
        end
        vh = vg; vg = vf; vf = ve; ve = (vd + t1) & m; vd = vc; vc = vb; vb = va; va = (t1 + t2) & m;
      end
      h[0] = (h[0] + va) & m; h[1] = (h[1] + vb) & m; h[2] = (h[2] + vc) & m; h[3] = (h[3] + vd) & m;
      h[4] = (h[4] + ve) & m; h[5] = (h[5] + vf) & m; h[6] = (h[6] + vg) & m; h[7] = (h[7] + vh) & m;
    end
    if (a == 2'd0) return {256'h0, h[0][31:0], h[1][31:0], h[2][31:0], h[3][31:0],
                           h[4][31:0], h[5][31:0], h[6][31:0], h[7][31:0]};
    if (a == 2'd1) return {128'h0, h[0], h[1], h[2], h[3], h[4], h[5]};
    return {h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7]};
  endfunction

  // shadow blocks, byte 0 first
  logic [7:0] m_msg [0:127], m_key [0:127];
  logic [511:0] m_exp;
  logic m_busy, m_hm;
  logic [1:0] m_alg;
  int   m_cyc, m_lat;
  logic [7:0] m_len;
  wire  bz   = m_busy && !done;        // done rises as the engine goes idle
  wire  bad  = alg == 2'd3 || msg_len > (alg == 2'd0 ? 8'd64 : 8'd128);
  wire  acc  = start && !bz && !bad;
  wire  rej  = start && !bz && bad;
  wire  viol = (start || msg_we || key_we) && bz;

  function automatic logic [511:0] expect_digest(input logic hm, input int n, input logic [1:0] a);
    logic [7:0] b [0:383];
    logic [511:0] inner;
    int bs, dl;
    bs = a == 2'd0 ? 64 : 128;
    dl = a == 2'd0 ? 32 : a == 2'd1 ? 48 : 64;
    for (int i = 0; i < 384; i++) b[i] = 8'h00;
    if (!hm) begin
      for (int i = 0; i < 128; i++) b[i] = m_msg[i];
      return sha(b, n, a);
    end
    for (int i = 0; i < bs; i++) b[i] = m_key[i] ^ 8'h36;
    for (int i = 0; i < 128; i++) b[bs + i] = m_msg[i];
    inner = sha(b, bs + n, a);
    for (int i = 0; i < 384; i++) b[i] = 8'h00;
    for (int i = 0; i < bs; i++) b[i] = m_key[i] ^ 8'h5c;
    for (int i = 0; i < dl; i++) b[bs + i] = inner[8 * dl - 1 - 8 * i -: 8];
    return sha(b, bs + dl, a);
  endfunction

  // blocks compressed: (HMAC key block) + 1 or 2 message blocks (+ 2 outer),
  // each 2 + 64 or 2 + 80 clocks
  function automatic int lat(input logic hm, input logic [7:0] n, input logic [1:0] a);
    int nblk;
    nblk = (hm ? 3 : 0) + (n >= (a == 2'd0 ? 8'd56 : 8'd112) ? 2 : 1);
    return 2 + (a == 2'd0 ? 66 : 82) * nblk;
  endfunction

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_busy <= 0; m_cyc <= 0; m_lat <= 0; m_hm <= 0; m_len <= 0; m_alg <= 0; m_exp <= '0;
      for (int i = 0; i < 128; i++) begin m_msg[i] <= 0; m_key[i] <= 0; end
    end else begin
      if (msg_we && !bz) for (int i = 0; i < 16; i++) m_msg[16 * msg_widx + i] <= msg[127 - 8 * i -: 8];
      if (key_we && !bz) for (int i = 0; i < 16; i++) m_key[16 * key_widx + i] <= key[127 - 8 * i -: 8];
      m_cyc <= m_cyc + 1;
      if (done) m_busy <= 0;
      if (acc) begin
        m_busy <= 1; m_cyc <= 1; m_hm <= mode; m_len <= msg_len; m_alg <= alg;
        m_lat <= lat(mode, msg_len, alg);
      end
      if (m_busy && m_cyc == 1) m_exp <= expect_digest(m_hm, int'(m_len), m_alg);
    end
  end

  `SVA_RST(a_reset_quiet, !rst_n, !busy && !done && !irq && digest == '0)
  `SVA_INV(a_busy_model, busy == bz)
  `SVA_IMP(a_digest, done, digest == m_exp)
  `SVA_IMP(a_latency, done, m_cyc == m_lat)
  `SVA_IMP(a_done_only_when_busy, done, m_busy)
  `SVA_NXT(a_violation_irq, viol || rej, irq)
  `SVA_NXT(a_no_spurious_irq, !viol && !rej, !irq)
  `SVA_NXT(a_reject_stays_idle, rej, !busy)

  `FC(sha_len0, acc && !mode && msg_len == 0)
  `FC(sha_len55, acc && !mode && alg == 2'd0 && msg_len == 55)
  `FC(sha_len56, acc && !mode && alg == 2'd0 && msg_len == 56)
  `FC(sha_len64, acc && !mode && alg == 2'd0 && msg_len == 64)
  `FC(sha512_len111, acc && !mode && alg != 2'd0 && msg_len == 111)
  `FC(sha512_len112, acc && !mode && alg != 2'd0 && msg_len == 112)
  `FC(sha512_len128, acc && !mode && alg != 2'd0 && msg_len == 128)
  `FC(hmac_len0, acc && mode && msg_len == 0)
  `FC(hmac_len56, acc && mode && alg == 2'd0 && msg_len == 56)
  `FC(hmac_len64, acc && mode && alg == 2'd0 && msg_len == 64)
  `FC(hmac512_len112, acc && mode && alg != 2'd0 && msg_len == 112)
  `FC(hmac512_len128, acc && mode && alg != 2'd0 && msg_len == 128)
  `FC(start_while_busy, start && bz)
  `FC(msg_write_while_busy, msg_we && bz)
  `FC(key_write_while_busy, key_we && bz)
  `FC(len_rejected, rej && alg != 2'd3)
  `FC(len65_rejected_sha256, rej && alg == 2'd0 && msg_len == 65)
  `FC(len129_rejected_sha512, rej && alg != 2'd0 && alg != 2'd3 && msg_len == 129)
  `FC(alg_reserved_rejected, rej && alg == 2'd3)
  `FC(back_to_back, done ##[1:12] acc)
  `FC_RST(reset_while_hashing, rst_n && busy ##1 !rst_n)

  covergroup cg_len @(posedge clk iff (rst_n && acc));
    cp_mode: coverpoint mode { bins sha = {0}; bins hmac = {1}; }
    cp_alg: coverpoint alg { bins sha256 = {0}; bins sha384 = {1}; bins sha512 = {2}; }
    // one block, or the length field spills into a second block
    cp_blk: coverpoint msg_len >= (alg == 2'd0 ? 8'd56 : 8'd112) { bins one = {0}; bins two = {1}; }
    x_alg_mode_blk: cross cp_alg, cp_mode, cp_blk;
    cp_len256: coverpoint msg_len iff (alg == 2'd0) { bins zero = {0}; bins one_block[] = {1, 55}; bins two_block[] = {56, 63, 64};
                                                       bins mid = {[2:53]}; bins tail = {[57:62]}; }
    cp_len512: coverpoint msg_len iff (alg != 2'd0) { bins zero = {0}; bins one_block[] = {1, 111}; bins two_block[] = {112, 127, 128};
                                                       bins mid = {[2:110]}; bins tail = {[113:126]}; }
  endgroup
  cg_len u_cg = new();
  // message / key loads: every word slot with each data class
  function automatic int dcls(input logic [127:0] v);
    dcls = v == 0 ? 0 : &v ? 1 : (v == {4{32'h5555_5555}} || v == {4{32'hAAAA_AAAA}}) ? 2 : 3;
  endfunction
  covergroup cg_load @(posedge clk);
    cp_midx: coverpoint msg_widx iff (rst_n && msg_we && !bz) { bins w[] = {[0:7]}; }
    cp_mdat: coverpoint dcls(msg) iff (rst_n && msg_we && !bz) { bins zero = {0}; bins ones = {1}; bins alt = {2}; bins other = {3}; }
    x_msg: cross cp_midx, cp_mdat;
    cp_kidx: coverpoint key_widx iff (rst_n && key_we && !bz) { bins w[] = {[0:7]}; }
    cp_kdat: coverpoint dcls(key) iff (rst_n && key_we && !bz) { bins zero = {0}; bins ones = {1}; bins alt = {2}; bins other = {3}; }
    x_key: cross cp_kidx, cp_kdat;
  endgroup
  cg_load u_cg_load = new();
endmodule

bind Crypto___Security_Engine_top Crypto___Security_Engine_sva u_sva (.*);
