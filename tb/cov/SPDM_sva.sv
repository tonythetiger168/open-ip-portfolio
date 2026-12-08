// SPDX-License-Identifier: Apache-2.0
// SPDM: concurrent SVA against a model built from the ports, plus
// functional coverage. The model
//  * has its own SHA3-384 (Keccak-f[1600] from FIPS 202: round constants
//    from the rc(t) LFSR, rho offsets from the (x, y) walk) and HMAC /
//    HKDF over it, and keeps the VCA, M1 and L1 transcripts as byte queues,
//    so the certificate chain digest, the measurement summary hashes, every
//    transcript hash and the KEY_EXCHANGE ResponderVerifyData (from the
//    ML-KEM shared secret read out of the engine) are recomputed
//    independently of the SHA3 engines, the session sponge and the key
//    schedule;
//  * shadows the certificate chain and measurement stores from the st_*
//    pins and decides every plain request itself from DSP0274 1.2 / 1.4 (the
//    error code and its order, the connection state and version, the
//    negotiated algorithms and algorithm structure tables, the KEY_EXCHANGE
//    stream, opaque data and encapsulation key check, the requester's
//    DataTransferSize), building the whole expected response: every byte
//    but the signature and the ML-KEM ciphertext (checked against the
//    engines' read ports), with the nonce / Random and RspSessionID taken
//    from the random words the core accepted;
//  * shadows the ML-DSA and ML-KEM buffers from the host-port pins and
//    checks, when an operation starts, that the buffer holds the seed
//    (KeyGen), M' = 0, 0, the combined SPDM prefix (1.2 or 1.4), the
//    context and the transcript hash, and rnd (Sign), or the requester's
//    encapsulation key and m (Encaps); that the seed is wiped after KeyGen
//    and the key area after clr;
//  * treats secured messages as opaque (their contents are checked by the
//    testbench against the Python model): a record for no open session (or
//    another session ID) must be dropped (rsp_drop, no response), any other
//    gets one response record (rs_sec); the session state may only open
//    after a KEY_EXCHANGE_RSP and only change after a secured exchange,
//    GET_VERSION or clr; IDE key port pulses come only from a secured
//    request in an established session, and the key is on the port only
//    with km_prog;
//  * checks the handshakes (response hold under back-pressure, no response
//    byte outside a response, no random word taken outside a fetch, the
//    public-key stream length), the done / error pulses, err_code, conn,
//    v14, key_ok, cmd_err and the clr abort.
`include "cov_macros.svh"
module SPDM_sva #(parameter int NM = 4, parameter int CC_AW = 14) (
  input logic              clk, rst_n,
  input logic [7:0]        ct_exp,
  input logic [31:0]       asym_id,
  input logic [1:0]        pset,
  input logic [2:0]        kem_en,
  input logic [CC_AW:0]    cc_len,
  input logic [NM-1:0]     m_en, m_tcb,
  input logic [NM*8-1:0]   m_type,
  input logic [31:0]       ide_sid,
  input logic [127:0]      ide_q,
  input logic              st_we, st_sel,
  input logic [CC_AW-3:0]  st_addr,
  input logic [31:0]       st_data,
  input logic              kg_start, kg_sel, sl_valid, pk_open, clr,
  input logic [255:0]      seed, sl_seed,
  input logic              pk_valid, pk_last, pk_ready,
  input logic [31:0]       pk_data,
  input logic              rn_valid, rn_ready,
  input logic [31:0]       rn_data,
  input logic              rq_valid, rq_last, rq_sec, rq_ready,
  input logic [7:0]        rq_data,
  input logic              rs_valid, rs_last, rs_sec, rs_ready,
  input logic [7:0]        rs_data,
  input logic              km_prog, km_go, km_stop, km_dir, km_ks,
  input logic [1:0]        km_sid, km_sub,
  input logic [255:0]      km_key,
  input logic              busy, key_ok, rsp_done, rsp_err, rsp_drop, kg_done, cmd_err, v14,
  input logic [1:0]        conn, key_pset, ses,
  input logic [31:0]       ses_id,
  input logic [7:0]        err_code,
  // internal: the ML-DSA and ML-KEM engines' host ports and controls
  input logic              hp_load, hw_valid, hw_ready, hr_en, hr_valid, hr_ready,
  input logic [12:0]       hp_addr,
  input logic [31:0]       hw_data, hr_data,
  input logic              ml_start, ml_done, ml_busy,
  input logic              kp_load, kw_valid, kw_ready, kr_en, kr_valid, kr_ready, ek_start, ek_done, km_busy,
  input logic [10:0]       kp_addr,
  input logic [31:0]       kw_data, kr_data,
  input logic [4:0]        st,
  // internal, for the coverage of the secured requests only
  input logic              ins, dfail, is_err,
  input logic [3:0]        rt,
  input logic [7:0]        e_code,
  input logic [1:0]        kemsel, sm_v
);
  localparam logic [4:0] S_KGW = 5'd20;  // the KeyGen wait state
  wire [1:0] ml_op = st == S_KGW ? 2'd0 : 2'd1;
  `COV_CLOCKING(clk, !rst_n)

  // ---------------- SHA3-384 from FIPS 202 ----------------
  logic [63:0] rcs [0:23];
  int          roff [0:24];
  function automatic bit rc_bit(input int t);
    bit r [0:8];
    for (int k = 0; k < 9; k++) r[k] = (k == 0);
    for (int i = 1; i <= t % 255; i++) begin
      for (int k = 8; k > 0; k--) r[k] = r[k - 1];
      r[0] = 1'b0;
      r[0] ^= r[8]; r[4] ^= r[8]; r[5] ^= r[8]; r[6] ^= r[8];
    end
    return r[0];
  endfunction
  initial begin
    int x, y, nx;
    for (int ir = 0; ir < 24; ir++) begin
      rcs[ir] = '0;
      for (int j = 0; j <= 6; j++) rcs[ir][(1 << j) - 1] = rc_bit(j + 7 * ir);
    end
    roff[0] = 0;
    x = 1; y = 0;
    for (int t = 0; t < 24; t++) begin
      roff[x + 5 * y] = ((t + 1) * (t + 2) / 2) % 64;
      nx = y; y = (2 * x + 3 * y) % 5; x = nx;
    end
  end
  function automatic logic [63:0] rot(input logic [63:0] v, input int n);
    return n == 0 ? v : (v << n) | (v >> (64 - n));
  endfunction
  function automatic logic [1599:0] keccak(input logic [1599:0] a);
    logic [63:0] s [0:24];
    logic [63:0] b [0:24];
    logic [63:0] c [0:4];
    logic [63:0] d;
    for (int i = 0; i < 25; i++) s[i] = a[64 * i +: 64];
    for (int ir = 0; ir < 24; ir++) begin
      for (int x = 0; x < 5; x++) c[x] = s[x] ^ s[x + 5] ^ s[x + 10] ^ s[x + 15] ^ s[x + 20];
      for (int x = 0; x < 5; x++) begin
        d = c[(x + 4) % 5] ^ rot(c[(x + 1) % 5], 1);
        for (int y = 0; y < 5; y++) s[x + 5 * y] ^= d;
      end
      for (int x = 0; x < 5; x++)
        for (int y = 0; y < 5; y++) b[y + 5 * ((2 * x + 3 * y) % 5)] = rot(s[x + 5 * y], roff[x + 5 * y]);
      for (int x = 0; x < 5; x++)
        for (int y = 0; y < 5; y++) s[x + 5 * y] = b[x + 5 * y] ^ (~b[(x + 1) % 5 + 5 * y] & b[(x + 2) % 5 + 5 * y]);
      s[0] ^= rcs[ir];
    end
    for (int i = 0; i < 25; i++) keccak[64 * i +: 64] = s[i];
  endfunction
  // SHA3-384 (rate 104 bytes) of the module-level queue hq; digest byte i at [8i +: 8]
  byte unsigned hq [$];
  function automatic logic [383:0] sha3_hq();
    logic [1599:0] s;
    int n, nb;
    logic [7:0] v;
    s = '0;
    n = hq.size();
    nb = n / 104 + 1;
    for (int blk = 0; blk < nb; blk++) begin
      for (int i = 0; i < 104; i++) begin
        int p;
        p = blk * 104 + i;
        v = p < n ? 8'(hq[p]) : 8'h00;
        if (p == n) v = v | 8'h06;
        if (i == 103 && blk == nb - 1) v = v | 8'h80;
        s[8 * i +: 8] ^= v;
      end
      s = keccak(s);
    end
    return s[383:0];
  endfunction

  // HMAC-SHA3-384 (block 104 bytes) with a 48-byte key over the queue mq
  byte unsigned mq [$];
  task automatic hmac_mq(input logic [383:0] key, output logic [383:0] out);
    logic [383:0] ih;
    hq.delete();
    for (int i = 0; i < 104; i++) hq.push_back((i < 48 ? key[8 * i +: 8] : 8'h00) ^ 8'h36);
    for (int i = 0; i < mq.size(); i++) hq.push_back(mq[i]);
    ih = sha3_hq();
    hq.delete();
    for (int i = 0; i < 104; i++) hq.push_back((i < 48 ? key[8 * i +: 8] : 8'h00) ^ 8'h5C);
    for (int i = 0; i < 48; i++) hq.push_back(ih[8 * i +: 8]);
    out = sha3_hq();
  endtask
  // HKDF-Expand to 48 bytes (one block): info = u16 48 || "spdm1.4 " || label || context, then 0x01
  task automatic expand48(input logic [383:0] prk, input string label, input logic ctx,
                          input logic [383:0] th, output logic [383:0] out);
    string pre;
    pre = "spdm1.4 ";
    mq.delete();
    mq.push_back(8'd48); mq.push_back(8'd0);
    for (int i = 0; i < pre.len(); i++) mq.push_back(pre[i]);
    for (int i = 0; i < label.len(); i++) mq.push_back(label[i]);
    if (ctx) for (int i = 0; i < 48; i++) mq.push_back(th[8 * i +: 8]);
    mq.push_back(8'h01);
    hmac_mq(prk, out);
  endtask
  // ResponderVerifyData from the shared secret and TH1
  task automatic resp_vd(input logic [255:0] ss, input logic [383:0] th1, output logic [383:0] vd);
    logic [383:0] hs, rhs, fin;
    mq.delete();
    for (int i = 0; i < 32; i++) mq.push_back(ss[8 * i +: 8]);
    hmac_mq('0, hs);                    // HKDF-Extract(salt = 0^48, shared secret)
    expand48(hs, "rsp hs data", 1'b1, th1, rhs);
    expand48(rhs, "finished", 1'b0, '0, fin);
    mq.delete();
    for (int i = 0; i < 48; i++) mq.push_back(th1[8 * i +: 8]);
    hmac_mq(fin, vd);
  endtask

  // ---------------- shadows ----------------
  localparam int CCW = 1 << (CC_AW - 2);
  logic [31:0] ccs [0:CCW-1];
  logic [31:0] mvs [0:NM*12-1];
  logic [31:0] mls [0:8191];             // ML-DSA buffer words written
  logic [31:0] kms [0:2047];             // ML-KEM buffer words written
  logic [12:0] hptr;
  logic [10:0] kptr;
  logic [255:0] m_ss;                    // the shared secret read out of ML-KEM
  always @(posedge clk) begin
    if (st_we && !st_sel) ccs[st_addr] = st_data;
    if (st_we && st_sel && (st_addr >> 4) < NM && st_addr[3:0] < 4'd12) mvs[(st_addr >> 4) * 12 + st_addr[3:0]] = st_data;
  end
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin hptr <= '0; kptr <= '0; m_ss <= '0; end
    else begin
      if (hw_valid && hw_ready) mls[hptr] <= hw_data;
      if (hp_load) hptr <= hp_addr;
      else if (hw_valid && hw_ready || hr_valid && hr_ready) hptr <= hptr + 13'd1;
      if (kw_valid && kw_ready) kms[kptr] <= kw_data;
      if (kr_valid && kr_ready && kptr >= 11'h7C8 && kptr < 11'h7D0) m_ss[32 * (kptr - 11'h7C8) +: 32] <= kr_data;
      if (kp_load) kptr <= kp_addr;
      else if (kw_valid && kw_ready || kr_valid && kr_ready) kptr <= kptr + 11'd1;
    end
  end
  function automatic logic [7:0] ccb(input int i);
    return 8'(ccs[i / 4] >> (8 * (i % 4)));
  endfunction
  function automatic logic [7:0] mbb(input int s, input int j);   // byte j of measurement block s
    case (j)
      0: return 8'(s + 1);
      1: return 8'h01;
      2: return 8'd51;
      3: return 8'h00;
      4: return m_type[8 * s +: 8];
      5: return 8'd48;
      6: return 8'h00;
      default: return 8'(mvs[s * 12 + (j - 7) / 4] >> (8 * ((j - 7) % 4)));
    endcase
  endfunction

  // ---------------- protocol model ----------------
  function automatic int slen(input logic [1:0] p);
    return p == 2'd0 ? 2420 : p == 2'd1 ? 3309 : 4627;
  endfunction
  function automatic int ekl(input logic [1:0] s);
    return s == 2'd1 ? 800 : s == 2'd2 ? 1184 : 1568;
  endfunction
  function automatic int ctl(input logic [1:0] s);
    return s == 2'd1 ? 768 : s == 2'd2 ? 1088 : 1568;
  endfunction
  localparam int DTS_M = 8 + 55 * NM + 34 + 4627;
  localparam int DTS_K = 40 + 1568 + 48 + 2 + 12 + 4627 + 48;
  localparam int DTS = DTS_M > DTS_K ? DTS_M : DTS_K;
  byte unsigned rq [$];                  // request being received
  byte unsigned vcaq [$], tmq [$], tlq [$];
  byte unsigned obs [$];                 // response bytes sent
  logic [7:0]  exp [0:8191];
  int          e_n, e_sig, e_non, e_ct, e_vd;  // length, first signature byte, nonce, ciphertext, verify data (-1: none)
  int          ridx;
  logic        m_act;                    // a plain response is expected / being sent
  logic        m_sent;                   // ... all of it was sent, rsp_done due
  logic        m_iserr, m_sgn, m_vca, m_tm, m_tl, m_rstv, m_kex;
  logic [1:0]  m_cm;                     // signing context: 0 CHALLENGE_AUTH, 1 MEASUREMENTS, 2 KEY_EXCHANGE_RSP
  logic [7:0]  m_ecode;
  logic [1:0]  m_conn;
  logic        m_v14, m_hash, m_asym, m_meas, m_fmt1, m_aead, m_ksch;
  logic [2:0]  m_rflg;
  logic [1:0]  m_kem;                    // 0 none, 1 ML-KEM-512, 2 -768, 3 -1024
  int          m_dts;
  logic        m_key;
  logic [1:0]  m_kps;
  logic        m_drain, m_clr, m_rx, m_secq;
  // session (secured messages are opaque to the model)
  logic [1:0]  m_ses;
  logic [31:0] m_sid;
  logic        m_sact, m_ssent;          // a secured response is expected / was sent
  logic        m_dropx;                  // the secured request must be dropped
  logic        m_dunk;                   // ... too short to tell
  logic        m_sx;                     // a secured exchange runs (from its last byte to rsp_done)
  logic        m_pend;                   // the session state is taken from the core when it is idle
  logic        m_serr;                   // the secured response was an ERROR
  logic [383:0] m_ccd;                   // Hash(certificate chain) for the session transcript
  int          rn_need, rn_got;
  logic [31:0] rnw [0:31];
  logic [383:0] m_h;                     // transcript hash of the signed response
  logic [255:0] m_seed;
  int          pk_n, pk_cnt;
  logic        m_kg, m_pk;               // KeyGen / public-key readout running
  // check results (one-clock flags)
  logic        f_sign_bad, f_kg_bad, f_wipe_bad, f_xi_bad, f_rn_extra, f_rn_left, f_kem_bad, f_ses_bad, f_drop_bad;
  int          sdone_wait;
  // coverage classes, set when a request is decided (-1 otherwise)
  int          c_code, c_err;
  logic [7:0]  v_code, v_p2;
  logic        v_sig, v_clip_dts, v_clip_rem, v_clip_len, v_zero, v_tcb0, v_ms, v_v14, v_ssz, v_stream;
  logic [1:0]  v_kem;
  logic [2:0]  v_ntab;
  int          v_smv;
  // 1.4 algorithm structure tables of the request
  int          tb_n;
  logic [7:0]  tb_t [0:7];
  logic [15:0] tb_s [0:7];

  function automatic logic [7:0] q(input int i);
    return i < rq.size() ? 8'(rq[i]) : 8'h00;
  endfunction
  function automatic int q16(input int i);
    return int'({q(i + 1), q(i)});
  endfunction
  function automatic logic [31:0] q32(input int i);
    return {q(i + 3), q(i + 2), q(i + 1), q(i)};
  endfunction
  function automatic int popc(input logic [NM-1:0] m);
    int n;
    n = 0;
    for (int i = 0; i < NM; i++) n += int'(m[i]);
    return n;
  endfunction

  // the 1.4 algorithm structure tables into tb_*: 1 when well formed
  task automatic parse_alg14(output logic ok);
    int n, p, prev, ext, cnt;
    logic [7:0] t;
    n = rq.size();
    p = 32 + 4 * (int'(q(28)) + int'(q(29)));
    ext = int'(q(28)) + int'(q(29));
    prev = 0; tb_n = 0; ok = 1'b1;
    for (int i = 0; i < int'(q(2)); i++) begin
      if (p + 4 > n) begin ok = 1'b0; return; end
      t = q(p); cnt = int'(q(p + 1));
      if (t < 2 || t > 7 || (i != 0 && int'(t) <= prev) || cnt / 16 != 2) begin ok = 1'b0; return; end
      prev = int'(t);
      ext += cnt % 16;
      if (tb_n < 8) begin tb_t[tb_n] = t; tb_s[tb_n] = 16'(q16(p + 2)); end
      tb_n++;
      p += 4 + 4 * (cnt % 16);
      if (p > n) begin ok = 1'b0; return; end
    end
    if (q16(4) != n || p != n || ext > 20) ok = 1'b0;
  endtask
  // the secured message version chosen from the opaque data at byte o (0: none, 1 1.0, 2 1.1, 3 1.2)
  function automatic int sm_best(input int o);
    int l, ne, p, vl, ln, vn, best, v;
    l = rq.size() - o;
    if (l < 4) return 0;
    ne = int'(q(o)); p = 4;
    for (int e = 0; e < ne; e++) begin
      if (p + 4 > l) return 0;
      vl = int'(q(o + p + 1));
      if (p + 2 + vl + 2 > l) return 0;
      ln = q16(o + p + 2 + vl);
      if (p + 2 + vl + 2 + ln > l) return 0;
      if (q(o + p) == 0 && vl == 0 && ln >= 3 && q(o + p + 4) == 1 && q(o + p + 5) == 1 &&
          ln == 3 + 2 * int'(q(o + p + 6))) begin
        vn = int'(q(o + p + 6)); best = 0;
        for (int i = 0; i < vn; i++) begin
          v = q16(o + p + 7 + 2 * i);
          if (v == 'h1200) best = 3; else if (v == 'h1100 && best < 2) best = 2; else if (v == 'h1000 && best < 1) best = 1;
        end
        return best;
      end
      p += 2 + vl + 2 + ln;
      p += (4 - (2 + vl + 2 + ln) % 4) % 4;
    end
    return 0;
  endfunction
  // the encapsulation key at byte 40: every coefficient below q
  function automatic logic ek_good(input int ekn);
    logic [11:0] c0, c1;
    for (int g = 0; g < (ekn - 32) / 3; g++) begin
      c0 = {q(41 + 3 * g)[3:0], q(40 + 3 * g)};
      c1 = {q(42 + 3 * g), q(41 + 3 * g)[7:4]};
      if (c0 >= 12'd3329 || c1 >= 12'd3329) return 1'b0;
    end
    return 1'b1;
  endfunction

  localparam logic [15:0] INV = 16'h0001;
  // the decision for the plain request in rq: {data, code} (code 0: none)
  task automatic decide(output logic [15:0] d);
    int n, a, e, len, off, nb, ekn, on, ln;
    logic [7:0] c, ver, p1, p2, bad;
    logic cr, slot, s, v4, ok, kexs;
    logic [31:0] dts, msz, fl;
    n = rq.size();
    ver = q(0); c = q(1); p1 = q(2); p2 = q(3);
    kexs = n > 40 && ver == 8'h14 && c == 8'hE4 && m_conn == 2'd3 && m_v14 && m_kem != 2'd0;
    v_stream = kexs;
    if (n < 4 || n > 128 && !(kexs && n - ekl(m_kem) <= 128)) begin d = INV; return; end
    if (c == 8'h84) begin d = ver != 8'h10 ? 16'h0041 : n != 4 ? INV : 16'h0; return; end
    if (!(c == 8'hE1 || c == 8'hE3 || c == 8'h81 || c == 8'h82 || c == 8'h83 || c == 8'hE0 ||
          c == 8'hE4 || c == 8'hE5 || c == 8'hEC || c == 8'hFE)) begin d = {c, 8'h07}; return; end
    if (m_conn == 2'd0) begin d = 16'h0004; return; end
    if (m_conn == 2'd1 ? ver != 8'h12 && ver != 8'h14 : ver != (m_v14 ? 8'h14 : 8'h12)) begin d = 16'h0041; return; end
    if ((c == 8'hE4 || c == 8'hE5 || c == 8'hEC || c == 8'hFE) && ver == 8'h12) begin d = {c, 8'h07}; return; end
    v4 = ver == 8'h14;
    cr = m_conn == 2'd3 && m_hash && m_asym;
    slot = cc_len != '0 && m_key;
    d = 16'h0;
    case (c)
      8'hE1: begin
        if (m_conn != 2'd1) begin d = 16'h0004; return; end
        dts = q32(12); msz = q32(16); fl = q32(8);
        if (n != 20 || dts < 42 || msz < dts || v4 && msz != dts && !fl[17]) d = INV;
        return;
      end
      8'hE3: begin
        if (m_conn != 2'd2) begin d = 16'h0004; return; end
        if (n < 32) begin d = INV; return; end
        len = q16(4); a = int'(q(28)); e = int'(q(29));
        if (!v4) begin
          if (len != n || a + e > 20 || len < 32 + 4 * (a + e)) d = INV;
        end else begin
          parse_alg14(ok);
          if (!ok) d = INV;
        end
        return;
      end
      8'hE5, 8'hEC, 8'hFE: begin d = m_conn != 2'd3 ? 16'h0004 : 16'h000B; return; end
      default: ;
    endcase
    if (!cr) begin d = 16'h0004; return; end
    case (c)
      8'h81: d = n != 4 ? INV : slot && m_dts < 52 ? 16'h000D : 16'h0;
      8'h82: begin
        off = q16(4);
        bad = v4 ? p1 : {4'd0, p1[3:0]};
        d = n != 8 || bad != 0 || !slot || off >= int'(cc_len) ? INV : 16'h0;
      end
      8'h83: begin
        if (n != (v4 ? 44 : 36) || p1 != 0 || !slot || !(p2 == 0 || p2 == 1 || p2 == 8'hFF)) d = INV;
        else d = (v4 ? 94 : 86) + (p2 != 0 ? 48 : 0) + slen(m_kps) > m_dts ? 16'h000D : 16'h0;
      end
      8'hE0: begin
        s = p1[0];
        if (!m_meas) d = {c, 8'h07};
        else if (n != (s ? 37 : 4) + (v4 ? 8 : 0)) d = INV;
        else if (!(p2 == 0 || p2 == 8'hFF || (int'(p2) <= NM && m_en[int'(p2) - 1]))) d = INV;
        else if (s && (q(36) != 0 || !slot)) d = INV;
        else begin
          nb = p2 == 0 ? 0 : p2 == 8'hFF ? popc(m_en) : 1;
          d = (v4 ? 50 : 42) + 55 * nb + (s ? slen(m_kps) : 0) > m_dts ? 16'h000D : 16'h0;
        end
      end
      default: begin                     // KEY_EXCHANGE
        if (!(m_kem != 2'd0 && m_aead && m_ksch && m_fmt1 && &m_rflg)) begin d = {c, 8'h07}; return; end
        if (m_ses != 2'd0) begin d = 16'h000A; return; end
        ekn = ekl(m_kem);
        if (n < 42 + ekn) begin d = INV; return; end
        on = q16(40 + ekn);
        if (n != 42 + ekn + on || !(p1 == 0 || p1 == 1 || p1 == 8'hFF) || p2 != 0 || !slot || p1 != 0 && !m_meas) begin
          d = INV; return;
        end
        if (sm_best(42 + ekn) == 0) begin d = INV; return; end
        ln = 40 + ctl(m_kem) + (p1 != 0 ? 48 : 0) + 14 + slen(m_kps) + 48;
        if (ln > m_dts) begin d = 16'h000D; return; end
        if (!ek_good(ekn)) d = 16'h0005;
      end
    endcase
  endtask

  task automatic put(input logic [7:0] b);
    exp[e_n] = b; e_n++;
  endtask
  task automatic put16(input int v);
    put(8'(v)); put(8'(v >> 8));
  endtask
  task automatic put32(input logic [31:0] v);
    for (int i = 0; i < 4; i++) put(v[8 * i +: 8]);
  endtask
  task automatic put_dig(input logic [383:0] d);
    for (int i = 0; i < 48; i++) put(d[8 * i +: 8]);
  endtask
  task automatic hq_blocks(input logic [NM-1:0] m);
    for (int s = 0; s < NM; s++) if (m[s]) for (int j = 0; j < 55; j++) hq.push_back(mbb(s, j));
  endtask
  function automatic logic [383:0] cc_hash();
    hq.delete();
    for (int i = 0; i < int'(cc_len); i++) hq.push_back(ccb(i));
    return sha3_hq();
  endfunction

  task automatic reset_conn();
    m_hash = 1'b0; m_asym = 1'b0; m_meas = 1'b0; m_v14 = 1'b0; m_rflg = '0; m_fmt1 = 1'b0;
    m_aead = 1'b0; m_ksch = 1'b0; m_kem = '0;
  endtask

  // a secured request: dropped unless it names the open session; otherwise one sealed response
  task automatic sec_request();
    int n;
    n = rq.size();
    obs.delete(); ridx = 0;
    m_dunk = n < 4;
    m_dropx = m_ses == 2'd0 || n >= 4 && q32(0) != m_sid;
    m_sact = !m_dropx; m_sx = !m_dropx; m_pend = !m_dropx;
    c_code = 10; c_err = m_dropx ? 9 : 0;
    v_v14 = 1'b1;
  endtask

  // build the expected response to the plain request in rq, update the model state
  task automatic respond();
    logic [15:0] dd;
    logic [7:0] e, c, p1, p2, hv;
    int n, off, len, av, por, a, ekn;
    logic [31:0] dts;
    logic hit, v4, ok;
    logic [NM-1:0] mk;
    decide(dd);
    e = dd[7:0];
    n = rq.size();
    c = q(1); p1 = q(2); p2 = q(3);
    v4 = q(0) == 8'h14;
    hv = m_v14 ? 8'h14 : 8'h12;
    e_n = 0; e_non = -1; e_ct = -1; e_vd = -1; ridx = 0; m_sgn = 1'b0; m_kex = 1'b0; m_vca = 1'b0;
    m_tm = 1'b0; m_tl = 1'b0; m_rstv = 1'b0;
    m_iserr = e != 0; m_ecode = e; rn_need = 0; rn_got = 0;
    obs.delete();
    c_code = c == 8'h84 ? 0 : c == 8'hE1 ? 1 : c == 8'hE3 ? 2 : c == 8'h81 ? 3 : c == 8'h82 ? 4 :
             c == 8'h83 ? 5 : c == 8'hE0 ? 6 : c == 8'hE4 ? 8 : (c == 8'hE5 || c == 8'hEC || c == 8'hFE) ? 9 : 7;
    if (n < 2) c_code = 7;
    c_err = e == 0 ? 0 : e == 8'h01 ? 1 : e == 8'h04 ? 2 : e == 8'h07 ? 3 : e == 8'h0D ? 4 : e == 8'h41 ? 5 :
            e == 8'h0B ? 6 : e == 8'h0A ? 7 : 8;
    v_code = c; v_p2 = p2; v_sig = 1'b0; v_v14 = m_conn == 2'd1 ? v4 : m_v14; v_ssz = 1'b0; v_kem = m_kem;
    v_ntab = '0; v_smv = 0;
    v_clip_dts = 1'b0; v_clip_rem = 1'b0; v_clip_len = 1'b0; v_zero = 1'b0; v_tcb0 = 1'b0; v_ms = 1'b0;
    if (e != 0) begin
      put((m_conn == 2'd0 || c == 8'h84 || n < 2) ? 8'h10 :
          m_conn == 2'd1 && (q(0) == 8'h12 || q(0) == 8'h14) ? q(0) : hv);
      put(8'h7F); put(e); put(dd[15:8]);
    end else begin
      put(c == 8'h84 ? 8'h10 : c == 8'hE1 ? q(0) : hv); put(c & 8'h7F);
      case (c)
        8'h84: begin
          put(0); put(0); put(0); put(2); put(8'h00); put(8'h12); put(8'h00); put(8'h14);
          m_conn = 2'd1; reset_conn();
          m_rstv = 1'b1; m_vca = 1'b1;
          m_ses = 2'd0; m_sid = '0;
        end
        8'hE1: begin
          put(0); put(0); put(0); put(ct_exp); put(0); put(0);
          put32(v4 ? 32'h2D6 : 32'h16);
          put32(DTS); put32(DTS);
          dts = q32(12);
          m_dts = dts < DTS ? int'(dts) : DTS;
          m_v14 = v4;
          m_rflg = v4 ? {q(9)[1], q(8)[7], q(8)[6]} : 3'd0;
          m_conn = 2'd2; m_vca = 1'b1;
        end
        8'hE3: begin
          m_hash = q(12)[4]; m_meas = q(6)[0];
          if (!m_v14) begin
            a = int'(q(28));
            hit = 1'b0;
            for (int i = 0; i < a; i++) if (q32(32 + 4 * i) == asym_id) hit = 1'b1;
            m_asym = hit;
            put(0); put(0); put16(hit ? 40 : 36);
            put({7'd0, m_meas}); put(0); put32(m_meas ? 32'h20 : 32'h0);
            put32(0); put32(m_hash ? 32'h10 : 32'h0);
            for (int i = 0; i < 12; i++) put(0);
            put32({31'd0, hit});
            if (hit) put32(asym_id);
          end else begin
            parse_alg14(ok);
            m_asym = m_key && q(16)[m_kps];
            m_fmt1 = q(7)[1];
            m_aead = 1'b0; m_ksch = 1'b0; m_kem = '0;
            v_ntab = 3'(tb_n);
            put(8'(tb_n)); put(0); put16(36 + 4 * tb_n);
            put({7'd0, m_meas}); put({6'd0, m_fmt1, 1'b0});
            put32(m_meas ? 32'h20 : 32'h0); put32(0); put32(m_hash ? 32'h10 : 32'h0);
            put32(m_asym ? 32'd1 << m_kps : 32'd0);
            for (int i = 0; i < 12; i++) put(0);
            for (int i = 0; i < tb_n; i++) begin
              logic [15:0] sel;
              logic [2:0] cc;
              sel = '0;
              if (tb_t[i] == 3) begin sel = tb_s[i] & 16'h2; m_aead = sel[1]; end
              if (tb_t[i] == 5) begin sel = tb_s[i] & 16'h1; m_ksch = sel[0]; end
              if (tb_t[i] == 7) begin
                cc = tb_s[i][2:0] & kem_en;
                sel = cc[2] ? 16'd4 : cc[1] ? 16'd2 : {15'd0, cc[0]};
                m_kem = cc[2] ? 2'd3 : cc[1] ? 2'd2 : {1'b0, cc[0]};
              end
              put(tb_t[i]); put(8'h20); put16(int'(sel));
            end
          end
          m_conn = 2'd3; m_vca = 1'b1;
        end
        8'h81: begin
          put(m_v14 ? 8'd1 : 8'd0); put({7'd0, cc_len != '0 && m_key});
          if (cc_len != '0 && m_key) put_dig(cc_hash());
          m_tm = 1'b1;
        end
        8'h82: begin
          off = q16(4); len = q16(6);
          av = int'(cc_len) - off;
          if (m_v14 && p2[0]) begin
            v_ssz = 1'b1;
            put(0); put(0); put16(0); put16(int'(cc_len));
          end else begin
            por = len < av ? len : av;
            v_clip_len = len < av && len <= m_dts - 8;
            v_clip_rem = av <= len && av <= m_dts - 8;
            v_clip_dts = por > m_dts - 8;
            if (por > m_dts - 8) por = m_dts - 8;
            v_zero = por == 0;
            put(0); put(0); put16(por); put16(av - por);
            for (int i = 0; i < por; i++) put(ccb(off + i));
          end
          m_tm = 1'b1;
        end
        8'h83: begin
          put(0); put(1);
          put_dig(cc_hash());
          e_non = e_n; for (int i = 0; i < 32; i++) put(0);
          if (p2 != 0) begin
            mk = p2 == 8'h01 ? m_en & m_tcb : m_en;
            v_tcb0 = mk == '0; v_ms = 1'b1;
            hq.delete(); hq_blocks(mk);
            put_dig(sha3_hq());
          end
          put(0); put(0);
          if (m_v14) for (int i = 0; i < 8; i++) put(q(n - 8 + i));
          m_sgn = 1'b1; m_cm = 2'd0; m_tm = 1'b1; rn_need = 16;
        end
        8'hE0: begin
          v_sig = p1[0];
          mk = p2 == 0 ? '0 : p2 == 8'hFF ? m_en : NM'(1) << (int'(p2) - 1);
          put(p2 == 0 ? 8'(popc(m_en)) : 8'h00); put(0);
          put(8'(popc(mk))); put16(55 * popc(mk)); put(0);
          for (int s = 0; s < NM; s++) if (mk[s]) for (int j = 0; j < 55; j++) put(mbb(s, j));
          e_non = e_n; for (int i = 0; i < 32; i++) put(0);
          put(0); put(0);
          if (m_v14) for (int i = 0; i < 8; i++) put(q(n - 8 + i));
          m_sgn = p1[0]; m_cm = 2'd1; m_tl = 1'b1; rn_need = p1[0] ? 16 : 8;
        end
        default: begin                   // KEY_EXCHANGE_RSP
          ekn = ekl(m_kem);
          put(0); put(0); put(0); put(0); put(0); put(0);   // RspSessionID from the random word
          e_non = e_n; for (int i = 0; i < 32; i++) put(0);
          e_ct = e_n; e_n += ctl(m_kem);
          if (p1 != 0) begin
            mk = p1 == 8'h01 ? m_en & m_tcb : m_en;
            v_tcb0 = mk == '0; v_ms = 1'b1;
            hq.delete(); hq_blocks(mk);
            put_dig(sha3_hq());
          end
          v_smv = sm_best(42 + ekn);
          put16(12); put(1); put(0); put(0); put(0); put(0); put(0); put16(4); put(1); put(0);
          put(8'h00); put(8'h10 + 8'(v_smv - 1));
          m_ccd = cc_hash();
          m_sgn = 1'b1; m_kex = 1'b1; m_cm = 2'd2; rn_need = 25;
          v_p2 = p1;
        end
      endcase
    end
    e_sig = e_n;
    if (m_sgn) e_n += slen(m_kps);
    if (m_kex) begin e_vd = e_n; e_n += 48; end
    if (m_rstv) begin vcaq.delete(); tmq.delete(); tlq.delete(); end
    m_act = 1'b1;
  endtask

  // the expected response byte at ridx (nonce / Random from the random words)
  logic [7:0] e_byte;
  always_comb begin
    e_byte = exp[ridx_q[12:0]];
    if (e_non_q >= 0 && ridx_q >= e_non_q && ridx_q < e_non_q + 32)
      e_byte = 8'(rnw[(ridx_q - e_non_q) / 4] >> (8 * ((ridx_q - e_non_q) % 4)));
  end

  function automatic logic [7:0] mp(input int k);
    logic [127:0] pre;
    logic [255:0] sc;
    logic [239:0] sm;
    logic [271:0] sk;
    pre = m_v14 ? "dmtf-spdm-v1.4.*" : "dmtf-spdm-v1.2.*";
    sc = "responder-challenge_auth signing";
    sm = "responder-measurements signing";
    sk = "responder-key_exchange_rsp signing";
    if (k < 2) return 8'h00;
    if (k < 66) return pre[127 - 8 * ((k - 2) % 16) -: 8];
    if (k < 102) begin
      if (m_cm == 2'd0) return k - 66 < 4 ? 8'h00 : sc[255 - 8 * (k - 70) -: 8];
      if (m_cm == 2'd1) return k - 66 < 6 ? 8'h00 : sm[239 - 8 * (k - 72) -: 8];
      return k - 66 < 2 ? 8'h00 : sk[271 - 8 * (k - 68) -: 8];
    end
    if (k < 150) return m_h[8 * (k - 102) +: 8];
    return 8'h00;
  endfunction

  logic        clr_seen;                  // clr in this clock (the abort follows)
  logic        busy_q;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      rq.delete(); vcaq.delete(); tmq.delete(); tlq.delete(); obs.delete();
      m_act = 1'b0; m_sent = 1'b0; m_conn = '0; reset_conn(); m_dts = 0;
      m_key = 1'b0; m_kps = '0; m_drain = 1'b0; m_clr = 1'b0; m_rx = 1'b0; m_secq = 1'b0; rn_need = 0; rn_got = 0;
      m_iserr = 1'b0; m_ecode = '0; m_sgn = 1'b0; m_kex = 1'b0; m_cm = '0; e_n = 0; e_sig = 0; e_non = -1;
      e_ct = -1; e_vd = -1; ridx = 0;
      m_ses = '0; m_sid = '0; m_sact = 1'b0; m_ssent = 1'b0; m_dropx = 1'b0; m_dunk = 1'b0; m_sx = 1'b0;
      m_pend = 1'b0; m_serr = 1'b0; m_ccd = '0;
      m_kg = 1'b0; m_pk = 1'b0; pk_n = 0; pk_cnt = 0; m_seed = '0; m_h = '0; sdone_wait = 0;
      f_sign_bad = 1'b0; f_kg_bad = 1'b0; f_wipe_bad = 1'b0; f_xi_bad = 1'b0; f_rn_extra = 1'b0; f_rn_left = 1'b0;
      f_kem_bad = 1'b0; f_ses_bad = 1'b0; f_drop_bad = 1'b0;
      c_code = -1; c_err = -1;
      for (int i = 0; i < 32; i++) rnw[i] = '0;
    end else begin
      f_sign_bad = 1'b0; f_kg_bad = 1'b0; f_wipe_bad = 1'b0; f_xi_bad = 1'b0; f_rn_extra = 1'b0; f_rn_left = 1'b0;
      f_kem_bad = 1'b0; f_ses_bad = 1'b0; f_drop_bad = 1'b0;
      c_code = -1; c_err = -1;
      clr_seen = clr;
      // the session state after a secured exchange: only the moves the protocol allows
      if (m_pend && !busy && !clr_seen && !m_clr) begin
        if (m_ses == 2'd1 && !(ses == 2'd0 || ses == 2'd1 || ses == 2'd2 && !m_serr)) f_ses_bad = 1'b1;
        if (m_ses == 2'd2 && !(ses == 2'd0 || ses == 2'd2)) f_ses_bad = 1'b1;
        if (ses != 2'd0 && ses_id != m_sid) f_ses_bad = 1'b1;
        m_ses = ses; if (ses == 2'd0) m_sid = '0;
        m_pend = 1'b0;
      end
      // random words
      if (rn_valid && rn_ready) begin
        if (rn_got >= rn_need) f_rn_extra = 1'b1;
        else begin
          rnw[rn_got] = rn_data;
          if (m_kex && rn_got == 24) begin exp[4] = rn_data[7:0]; exp[5] = rn_data[15:8]; end
        end
        rn_got++;
      end
      // response bytes
      if (rs_valid && rs_ready && m_sact) begin
        if (rs_last) begin m_sact = 1'b0; m_ssent = 1'b1; end
      end
      if (rs_valid && rs_ready && m_act) begin
        obs.push_back(rs_data);
        ridx++;
        if (ridx == e_sig && m_sgn) begin
          hq.delete();
          for (int i = 0; i < vcaq.size(); i++) hq.push_back(vcaq[i]);
          if (m_kex) for (int i = 0; i < 48; i++) hq.push_back(m_ccd[8 * i +: 8]);
          else if (m_cm == 2'd0) for (int i = 0; i < tmq.size(); i++) hq.push_back(tmq[i]);
          else for (int i = 0; i < tlq.size(); i++) hq.push_back(tlq[i]);
          for (int i = 0; i < rq.size(); i++) hq.push_back(rq[i]);
          for (int i = 0; i < obs.size(); i++) hq.push_back(obs[i]);
          m_h = sha3_hq();
        end
        if (m_kex && ridx == e_vd) begin
          logic [383:0] th1, vd;
          hq.delete();
          for (int i = 0; i < vcaq.size(); i++) hq.push_back(vcaq[i]);
          for (int i = 0; i < 48; i++) hq.push_back(m_ccd[8 * i +: 8]);
          for (int i = 0; i < rq.size(); i++) hq.push_back(rq[i]);
          for (int i = 0; i < obs.size(); i++) hq.push_back(obs[i]);
          th1 = sha3_hq();
          resp_vd(m_ss, th1, vd);
          for (int i = 0; i < 48; i++) exp[e_vd + i] = vd[8 * i +: 8];
        end
        if (ridx == e_n) begin
          m_act = 1'b0; m_sent = 1'b1;
          if (!m_iserr) begin
            if (m_kex) begin
              m_ses = 2'd1; m_sid = {rnw[24][15:0], q(5), q(4)};
            end else if (m_sgn) begin
              if (m_cm == 2'd1) tlq.delete(); else tmq.delete();
            end else begin
              for (int i = 0; i < rq.size(); i++) begin
                if (m_vca) vcaq.push_back(rq[i]);
                if (m_tm) tmq.push_back(rq[i]);
                if (m_tl) tlq.push_back(rq[i]);
              end
              for (int i = 0; i < obs.size(); i++) begin
                if (m_vca) vcaq.push_back(obs[i]);
                if (m_tm) tmq.push_back(obs[i]);
                if (m_tl) tlq.push_back(obs[i]);
              end
            end
          end
        end
      end
      if (rsp_done) begin
        if (m_ssent) m_serr = rsp_err;
        m_sent = 1'b0; m_ssent = 1'b0; m_sx = 1'b0;
        if (rn_got != rn_need) f_rn_left = 1'b1;
        rn_need = 0; rn_got = 0;
        rq.delete();
      end
      if (rsp_drop) begin
        if (!m_dropx && !m_dunk) f_drop_bad = 1'b1;
        m_dropx = 1'b0; m_sact = 1'b0; m_sx = 1'b0; m_pend = 1'b0;
        rq.delete();
      end
      // ML-DSA operations: the buffer contents when they start
      if (ml_start && !ml_busy && ml_op == 2'd1) begin
        for (int w = 0; w < 38; w++) begin
          logic [31:0] x;
          for (int b = 0; b < 4; b++) x[8 * b +: 8] = mp(4 * w + b);
          if (mls[13'h1000 + w] != x) f_sign_bad = 1'b1;
        end
        for (int w = 0; w < 8; w++) if (mls[13'h0BE8 + w] != rnw[8 + w]) f_sign_bad = 1'b1;
      end
      if (ml_start && !ml_busy && ml_op == 2'd0)
        for (int w = 0; w < 8; w++) if (mls[13'h0BD8 + w] != m_seed[32 * w +: 32]) f_kg_bad = 1'b1;
      if (kg_done) begin
        for (int w = 0; w < 8; w++) if (mls[13'h0BD8 + w] != '0) f_xi_bad = 1'b1;
        m_kg = 1'b0; m_key = 1'b1;
      end
      // ML-KEM Encaps: the requester's encapsulation key and m
      if (ek_start) begin
        int ekn;
        ekn = ekl(m_kem);
        if (!m_kex || !m_act || ridx != 0 || rn_got != 25) f_kem_bad = 1'b1;
        for (int w = 0; w < ekn / 4; w++) if (kms[w] != q32(40 + 4 * w)) f_kem_bad = 1'b1;
        for (int w = 0; w < 8; w++) if (kms[11'h7C0 + w] != rnw[16 + w]) f_kem_bad = 1'b1;
      end
      // requests
      if (rq_valid && rq_ready) begin
        if (m_drain) begin
          if (rq_last) m_drain = 1'b0;
        end else if (!clr_seen) begin
          if (!m_rx) m_secq = rq_sec;
          rq.push_back(rq_data);
          m_rx = !rq_last;
          if (rq_last) begin
            if (m_secq) sec_request(); else respond();
          end
        end else if (!rq_last) m_drain = 1'b1;
      end else if (clr_seen && m_rx) m_drain = 1'b1;
      // key commands accepted in idle
      if (!busy && !m_drain && !m_clr && !clr && kg_start && pset != 2'd3 && (!kg_sel || sl_valid)) begin
        m_kg = 1'b1; m_key = 1'b0; m_kps = pset; m_seed = kg_sel ? sl_seed : seed;
      end
      if (!busy && !m_drain && !m_clr && !clr && !kg_start && pk_open && key_ok) begin
        m_pk = 1'b1; pk_cnt = 0;
        pk_n = m_kps == 2'd0 ? 328 : m_kps == 2'd1 ? 488 : 648;
      end
      if (pk_valid && pk_ready) begin
        pk_cnt++;
        if (pk_last) m_pk = 1'b0;
      end
      // clr: everything is abandoned; the core is idle again once it is done
      if (clr_seen) begin
        m_clr = 1'b1; m_act = 1'b0; m_sent = 1'b0; m_rx = 1'b0; m_kg = 1'b0; m_pk = 1'b0;
        rn_need = 0; rn_got = 0; rq.delete();
        m_key = 1'b0; m_conn = '0; reset_conn();
        m_ses = '0; m_sid = '0; m_sact = 1'b0; m_ssent = 1'b0; m_dropx = 1'b0; m_sx = 1'b0; m_pend = 1'b0;
        vcaq.delete(); tmq.delete(); tlq.delete();
      end else if (m_clr && !busy && busy_q) begin
        m_clr = 1'b0;
        for (int w = 13'h0288; w < 13'h0BF0; w++) if (mls[w] != '0) f_wipe_bad = 1'b1;
      end
      if (m_sent && m_sgn && !m_kex) sdone_wait++; else sdone_wait = 0;
    end
    // the model as the assertions see it: published at the clock edge (the
    // core's outputs also change then)
    busy_q <= rst_n && busy;
    m_act_q <= m_act; m_sent_q <= m_sent; ridx_q <= ridx; e_n_q <= e_n; e_sig_q <= e_sig;
    e_non_q <= e_non; e_ct_q <= e_ct; e_vd_q <= e_vd; m_kex_q <= m_kex;
    m_iserr_q <= m_iserr; m_ecode_q <= m_ecode; m_sgn_q <= m_sgn; m_drain_q <= m_drain; m_clr_q <= m_clr;
    m_rx_q <= m_rx; m_kg_q <= m_kg; m_pk_q <= m_pk; m_key_q <= m_key; m_kps_q <= m_kps;
    pk_cnt_q <= pk_cnt; pk_n_q <= pk_n; sdone_q <= sdone_wait;
    f_q <= {f_drop_bad, f_ses_bad, f_kem_bad, f_sign_bad, f_kg_bad, f_wipe_bad, f_xi_bad, f_rn_extra, f_rn_left};
    c_code_q <= c_code; c_err_q <= c_err; rq_n_q <= rq.size();
    m_conn_q <= m_conn; m_v14_q <= m_v14; m_ses_q <= m_ses; m_sid_q <= m_sid;
    m_sact_q <= m_sact; m_ssent_q <= m_ssent; m_dropx_q <= m_dropx; m_dunk_q <= m_dunk; m_sx_q <= m_sx;
    m_pend_q <= m_pend; m_kem_q <= m_kem;
    v_q <= {v_sig, v_clip_dts, v_clip_rem, v_clip_len, v_zero, v_tcb0, v_ms, v_v14, v_ssz, v_stream};
    v_p2_q <= v_p2; v_kem_q <= v_kem; v_ntab_q <= v_ntab; v_smv_q <= v_smv;
  end
  logic        m_act_q, m_sent_q, m_iserr_q, m_sgn_q, m_drain_q, m_clr_q, m_rx_q, m_kg_q, m_pk_q, m_key_q, m_kex_q;
  logic        m_v14_q, m_sact_q, m_ssent_q, m_dropx_q, m_dunk_q, m_sx_q, m_pend_q;
  int          ridx_q, e_n_q, e_sig_q, e_non_q, e_ct_q, e_vd_q, pk_cnt_q, pk_n_q, sdone_q, c_code_q, c_err_q, rq_n_q;
  int          v_smv_q;
  logic [7:0]  m_ecode_q, v_p2_q;
  logic [1:0]  m_kps_q, m_conn_q, m_ses_q, m_kem_q, v_kem_q;
  logic [2:0]  v_ntab_q;
  logic [31:0] m_sid_q;
  logic [8:0]  f_q;
  logic [9:0]  v_q;
  wire v_sig_q = v_q[9], v_clip_dts_q = v_q[8], v_clip_rem_q = v_q[7], v_clip_len_q = v_q[6], v_zero_q = v_q[5];
  wire v_tcb0_q = v_q[4], v_ms_q = v_q[3], v_v14_q = v_q[2], v_ssz_q = v_q[1], v_stream_q = v_q[0];

  // ---------------- assertions ----------------
  wire in_clr = m_clr_q || clr;
  wire sgn_start = ml_start && !ml_busy && ml_op == 2'd1;
  wire in_sig = ridx_q >= e_sig_q && ridx_q < e_sig_q + slen(m_kps_q) && m_sgn_q;
  wire in_ct = e_ct_q >= 0 && ridx_q >= e_ct_q && ridx_q < e_ct_q + ctl(m_kem_q);
  `SVA_IMP(a_rs_expected, rs_valid && !in_clr, m_act_q || m_sact_q)
  `SVA_IMP(a_rs_data, rs_valid && m_act_q && !in_sig && !in_ct, rs_data == e_byte)
  `SVA_IMP(a_rs_last, rs_valid && m_act_q, rs_last == (ridx_q == e_n_q - 1))
  `SVA_IMP(a_rs_sig_data, rs_valid && m_act_q && in_sig, rs_data == hr_data[8 * ((ridx_q - e_sig_q) % 4) +: 8])
  `SVA_IMP(a_rs_ct_data, rs_valid && m_act_q && in_ct, kr_valid && rs_data == kr_data[8 * ((ridx_q - e_ct_q) % 4) +: 8])
  `SVA_IMP(a_rs_plain, rs_valid && m_act_q, !rs_sec)
  `SVA_IMP(a_rs_sealed, rs_valid && m_sact_q, rs_sec)
  `SVA_NXT(a_rs_hold, rs_valid && !rs_ready && !clr, rs_valid && $stable(rs_data) && $stable(rs_last) && $stable(rs_sec))
  `SVA_NXT(a_rs_clr_stop, clr, !rs_valid)
  `SVA_IMP(a_no_rs_after_clr, m_clr_q, !rs_valid)
  `SVA_IMP(a_done_due, rsp_done, (m_sent_q || m_ssent_q) && !in_clr)
  `SVA_IMP(a_done_err, rsp_done && m_sent_q, rsp_err == m_iserr_q)
  `SVA_NXT(a_done_next, rs_valid && rs_ready && m_act_q && ridx_q == e_n_q - 1 && !(m_sgn_q && !m_kex_q) && !clr, rsp_done)
  `SVA_INV(a_done_bound, sdone_q < 600)
  `SVA_IMP(a_drop_due, rsp_drop, (m_dropx_q || m_dunk_q) && !in_clr)
  `SVA_IMP(a_drop_quiet, m_dropx_q, !rs_valid && !rsp_done)
  `SVA_IMP(a_drop_taken, !busy && !rsp_drop && !in_clr, !m_dropx_q)
  // reset: no key, no connection, no session, nothing offered and no pulses
  `SVA_RST(a_reset_quiet, !rst_n, !busy && !key_ok && conn == 2'd0 && key_pset == 2'd0 && err_code == 8'h00 &&
           !rsp_done && !rsp_err && !rsp_drop && !kg_done && !cmd_err && !rs_valid && !pk_valid && !rn_ready &&
           !v14 && ses == 2'd0 && ses_id == '0 && !km_prog && !km_go && !km_stop && km_key == '0)
  // idle: the ML-DSA and ML-KEM buffers are neither pointed at, written nor read, and no operation starts
  `SVA_IMP(a_host_quiet, !busy, !hp_load && !hw_valid && !hr_en && !hr_ready && !ml_start &&
                                !kp_load && !kw_valid && !kr_en && !kr_ready && !ek_start)
  `SVA_IMP(a_err_code, rsp_done && m_sent_q && m_iserr_q, err_code == m_ecode_q)
  `SVA_IMP(a_err_hold, !rsp_done, $stable(err_code))
  `SVA_IMP(a_rq_hold_off, m_act_q || m_sent_q && !rsp_done || m_sact_q || m_ssent_q && !rsp_done, !rq_ready)
  `SVA_IMP(a_rq_open, !busy && !clr && !m_clr_q && !kg_start && !pk_open && !rq_sec, rq_ready)
  `SVA_IMP(a_rq_sec_wait, !busy && rq_sec && !m_drain_q, !rq_ready)
  `SVA_IMP(a_rq_drain, m_drain_q, rq_ready || m_clr_q || clr)
  `SVA_IMP(a_busy_answer, m_act_q || m_sent_q && !rsp_done || m_sact_q || m_ssent_q && !rsp_done ||
                          m_dropx_q && !rsp_drop || m_rx_q || m_kg_q && !kg_done || m_pk_q, busy)
  `SVA_IMP(a_conn, !busy && !in_clr && !$past(m_clr_q), conn == m_conn_q && v14 == m_v14_q)
  `SVA_IMP(a_ses, !busy && !in_clr && !m_pend_q, ses == m_ses_q && ses_id == m_sid_q)
  `SVA_IMP(a_conn_clr, !busy && !in_clr && $past(m_clr_q), conn == 2'd0 && !key_ok && !v14 && ses == 2'd0)
  `SVA_INV(a_ses_move, !f_q[7])
  `SVA_INV(a_drop_only_foreign, !f_q[8])
  `SVA_INV(a_kem_input, !f_q[6])
  `SVA_INV(a_rn_only_when_asked, !f_q[1])
  `SVA_INV(a_rn_all_taken, !f_q[0])
  `SVA_INV(a_sign_input, !f_q[5])
  `SVA_INV(a_keygen_input, !f_q[4])
  `SVA_INV(a_key_wiped, !f_q[3])
  `SVA_INV(a_seed_wiped, !f_q[2])
  // IDE key port: one command at a time, only from a request in an established session,
  // the key only with km_prog
  `SVA_IMP(a_km_session, km_prog || km_go || km_stop, m_sx_q && m_ses_q == 2'd2 && !in_clr)
  `SVA_INV(a_km_one, $onehot0({km_prog, km_go, km_stop}))
  `SVA_IMP(a_km_key_off, !km_prog, km_key == '0)
  `SVA_IMP(a_ek_start, ek_start, m_kex_q && m_act_q && ridx_q == 0)
  `SVA_IMP(a_kg_done, kg_done, m_kg_q && key_ok && key_pset == m_kps_q)
  `SVA_IMP(a_key_ok, !in_clr && !kg_done, key_ok == m_key_q)
  `SVA_IMP(a_ml_sign, sgn_start, key_pset == m_kps_q && m_sgn_q && m_act_q && ridx_q == e_sig_q)
  `SVA_NXT(a_cmd_busy, (kg_start || pk_open) && busy, cmd_err)
  `SVA_NXT(a_cmd_bad_kg, kg_start && !busy && !clr && !m_clr_q && (pset == 2'd3 || kg_sel && !sl_valid || m_drain_q), cmd_err)
  `SVA_NXT(a_cmd_bad_pk, pk_open && !kg_start && !busy && !clr && !m_clr_q && (!key_ok || m_drain_q), cmd_err)
  `SVA_NXT(a_cmd_ok, (kg_start && pset != 2'd3 && (!kg_sel || sl_valid) || !kg_start && pk_open && key_ok) &&
                     !busy && !clr && !m_clr_q && !m_drain_q, !cmd_err && busy)
  `SVA_IMP(a_cmd_cause, cmd_err, $past(kg_start || pk_open))
  `SVA_IMP(a_pk_count, pk_valid && pk_ready, m_pk_q && pk_last == (pk_cnt_q == pk_n_q - 1))
  `SVA_IMP(a_pk_data, pk_valid, pk_data == hr_data)
  `SVA_IMP(a_idle_quiet, !busy, !rs_valid && !pk_valid && !rn_ready && !ml_busy && !km_busy)
  `SVA_RST(a_reset, 1'b1, !busy && conn == 2'd0 && !key_ok && !rs_valid && !rsp_done && !cmd_err && !kg_done)

  // ---------------- functional coverage ----------------
  int cv_code, cv_err;
  always @(posedge clk) begin cv_code <= c_code_q; cv_err <= c_err_q; end
  covergroup cg_spdm @(negedge clk);
    option.per_instance = 1;
    cp_code: coverpoint cv_code iff (cv_code >= 0) {
      bins gver = {0}; bins gcap = {1}; bins neg = {2}; bins gdig = {3}; bins gcrt = {4}; bins chal = {5};
      bins gmeas = {6}; bins other = {7}; bins kex = {8}; bins plain_ses = {9}; bins secured = {10}; }
    cp_err: coverpoint cv_err iff (cv_code >= 0) {
      bins ok = {0}; bins invalid = {1}; bins unexpected = {2}; bins unsupported = {3}; bins too_large = {4};
      bins version = {5}; bins ses_required = {6}; bins ses_limit = {7}; bins unspecified = {8}; bins dropped = {9}; }
  endgroup
  cg_spdm u_cg = new;
  wire dec = c_code_q >= 0;
  wire v4 = v_v14_q;
  // request code x outcome, as cover properties (the combinations that exist), per version
  `FC(ver_ok, c_code_q == 0 && c_err_q == 0)
  `FC(ver_invalid, c_code_q == 0 && c_err_q == 1)
  `FC(ver_mismatch, c_code_q == 0 && c_err_q == 5)
  `FC(cap_ok_12, c_code_q == 1 && c_err_q == 0 && !v4)
  `FC(cap_ok_14, c_code_q == 1 && c_err_q == 0 && v4)
  `FC(cap_invalid, c_code_q == 1 && c_err_q == 1)
  `FC(cap_unexpected, c_code_q == 1 && c_err_q == 2)
  `FC(cap_version, c_code_q == 1 && c_err_q == 5)
  `FC(neg_ok_12, c_code_q == 2 && c_err_q == 0 && !v4)
  `FC(neg_ok_14, c_code_q == 2 && c_err_q == 0 && v4)
  `FC(neg_14_no_tables, c_code_q == 2 && c_err_q == 0 && v4 && v_ntab_q == 3'd0)
  `FC(neg_14_three_tables, c_code_q == 2 && c_err_q == 0 && v4 && v_ntab_q >= 3'd3)
  `FC(neg_kem_512, c_code_q == 2 && c_err_q == 0 && v4 && m_kem_q == 2'd1)
  `FC(neg_kem_768, c_code_q == 2 && c_err_q == 0 && v4 && m_kem_q == 2'd2)
  `FC(neg_kem_1024, c_code_q == 2 && c_err_q == 0 && v4 && m_kem_q == 2'd3)
  `FC(neg_invalid_12, c_code_q == 2 && c_err_q == 1 && !v4)
  `FC(neg_invalid_14, c_code_q == 2 && c_err_q == 1 && v4)
  `FC(neg_unexpected, c_code_q == 2 && c_err_q == 2)
  `FC(dig_ok_slot, c_code_q == 3 && c_err_q == 0 && cc_len != '0 && m_key_q)
  `FC(dig_ok_empty, c_code_q == 3 && c_err_q == 0 && !(cc_len != '0 && m_key_q))
  `FC(dig_ok_14, c_code_q == 3 && c_err_q == 0 && v4)
  `FC(dig_invalid, c_code_q == 3 && c_err_q == 1)
  `FC(dig_unexpected, c_code_q == 3 && c_err_q == 2)
  `FC(dig_too_large, c_code_q == 3 && c_err_q == 4)
  `FC(crt_ok, c_code_q == 4 && c_err_q == 0)
  `FC(crt_ok_14, c_code_q == 4 && c_err_q == 0 && v4)
  `FC(crt_slot_size, c_code_q == 4 && c_err_q == 0 && v_ssz_q)
  `FC(crt_invalid, c_code_q == 4 && c_err_q == 1)
  `FC(crt_clip_len, c_code_q == 4 && c_err_q == 0 && v_clip_len_q)
  `FC(crt_clip_rem, c_code_q == 4 && c_err_q == 0 && v_clip_rem_q)
  `FC(crt_clip_dts, c_code_q == 4 && c_err_q == 0 && v_clip_dts_q)
  `FC(crt_zero, c_code_q == 4 && c_err_q == 0 && v_zero_q)
  `FC(chal_none, c_code_q == 5 && c_err_q == 0 && v_p2_q == 8'h00)
  `FC(chal_tcb, c_code_q == 5 && c_err_q == 0 && v_p2_q == 8'h01)
  `FC(chal_all, c_code_q == 5 && c_err_q == 0 && v_p2_q == 8'hFF)
  `FC(chal_ok_14, c_code_q == 5 && c_err_q == 0 && v4)
  `FC(chal_tcb_empty, c_code_q == 5 && c_err_q == 0 && v_tcb0_q && v_ms_q)
  `FC(chal_invalid, c_code_q == 5 && c_err_q == 1)
  `FC(chal_unexpected, c_code_q == 5 && c_err_q == 2)
  `FC(chal_too_large, c_code_q == 5 && c_err_q == 4)
  `FC(meas_count, c_code_q == 6 && c_err_q == 0 && v_p2_q == 8'h00)
  `FC(meas_all, c_code_q == 6 && c_err_q == 0 && v_p2_q == 8'hFF && !v_sig_q)
  `FC(meas_one, c_code_q == 6 && c_err_q == 0 && v_p2_q != 8'h00 && v_p2_q != 8'hFF && !v_sig_q)
  `FC(meas_all_signed, c_code_q == 6 && c_err_q == 0 && v_p2_q == 8'hFF && v_sig_q)
  `FC(meas_one_signed, c_code_q == 6 && c_err_q == 0 && v_p2_q != 8'h00 && v_p2_q != 8'hFF && v_sig_q)
  `FC(meas_count_signed, c_code_q == 6 && c_err_q == 0 && v_p2_q == 8'h00 && v_sig_q)
  `FC(meas_signed_14, c_code_q == 6 && c_err_q == 0 && v_sig_q && v4)
  `FC(meas_none_present, c_code_q == 6 && c_err_q == 0 && v_p2_q == 8'hFF && m_en == '0)
  `FC(meas_invalid, c_code_q == 6 && c_err_q == 1)
  `FC(meas_unexpected, c_code_q == 6 && c_err_q == 2)
  `FC(meas_unsupported, c_code_q == 6 && c_err_q == 3)
  `FC(meas_too_large, c_code_q == 6 && c_err_q == 4)
  `FC(meas_version, c_code_q == 6 && c_err_q == 5)
  `FC(other_unsupported, c_code_q == 7 && c_err_q == 3)
  `FC(short_request, c_code_q == 7 && c_err_q == 1)
  `FC(long_request, dec && rq_n_q > 128 && !v_stream_q)
  // KEY_EXCHANGE: each KEM and each signature, the summary, the secured message versions, each error
  `FC(kex_512, c_code_q == 8 && c_err_q == 0 && v_kem_q == 2'd1)
  `FC(kex_768, c_code_q == 8 && c_err_q == 0 && v_kem_q == 2'd2)
  `FC(kex_1024, c_code_q == 8 && c_err_q == 0 && v_kem_q == 2'd3)
  `FC(kex_sig_44, c_code_q == 8 && c_err_q == 0 && m_kps_q == 2'd0)
  `FC(kex_sig_65, c_code_q == 8 && c_err_q == 0 && m_kps_q == 2'd1)
  `FC(kex_sig_87, c_code_q == 8 && c_err_q == 0 && m_kps_q == 2'd2)
  `FC(kex_summary_tcb, c_code_q == 8 && c_err_q == 0 && v_p2_q == 8'h01)
  `FC(kex_summary_all, c_code_q == 8 && c_err_q == 0 && v_p2_q == 8'hFF)
  `FC(kex_sm_10, c_code_q == 8 && c_err_q == 0 && v_smv_q == 1)
  `FC(kex_sm_11, c_code_q == 8 && c_err_q == 0 && v_smv_q == 2)
  `FC(kex_sm_12, c_code_q == 8 && c_err_q == 0 && v_smv_q == 3)
  `FC(kex_invalid, c_code_q == 8 && c_err_q == 1)
  `FC(kex_invalid_long, c_code_q == 8 && c_err_q == 1 && rq_n_q > 128)
  `FC(kex_unsupported, c_code_q == 8 && c_err_q == 3 && v4)
  `FC(kex_at_12, c_code_q == 8 && c_err_q == 3 && !v4)
  `FC(kex_too_large, c_code_q == 8 && c_err_q == 4)
  `FC(kex_unexpected, c_code_q == 8 && c_err_q == 2)
  `FC(kex_limit, c_code_q == 8 && c_err_q == 7)
  `FC(kex_bad_key, c_code_q == 8 && c_err_q == 8)
  `FC(plain_ses_required, c_code_q == 9 && c_err_q == 6)
  `FC(plain_ses_unexpected, c_code_q == 9 && c_err_q == 2)
  `FC(plain_ses_at_12, c_code_q == 9 && c_err_q == 3)
  // secured messages: dropped, answered, each in-session response, the session moves
  `FC(sec_dropped_none, c_code_q == 10 && c_err_q == 9 && m_ses_q == 2'd0)
  `FC(sec_dropped_sid, c_code_q == 10 && c_err_q == 9 && m_ses_q != 2'd0)
  `FC(sec_handshake, c_code_q == 10 && c_err_q == 0 && m_ses_q == 2'd1)
  `FC(sec_established, c_code_q == 10 && c_err_q == 0 && m_ses_q == 2'd2)
  `FC(sec_finish_ok, rsp_done && ins && !is_err && rt == 4'd9)
  `FC(sec_finish_bad_mac, rsp_done && ins && !dfail && is_err && e_code == 8'h06)
  `FC(sec_decrypt_fail, rsp_done && ins && dfail)
  `FC(sec_end_session, rsp_done && ins && !is_err && rt == 4'd10)
  `FC(sec_ide_km, rsp_done && ins && !is_err && rt == 4'd11)
  `FC(sec_invalid, rsp_done && ins && !dfail && e_code == 8'h01)
  `FC(sec_unexpected, rsp_done && ins && !dfail && e_code == 8'h04)
  `FC(sec_unsupported, rsp_done && ins && !dfail && e_code == 8'h07)
  `FC(sec_version, rsp_done && ins && !dfail && e_code == 8'h41)
  `FC(sec_sm_ver, sgn_start && m_kex_q && sm_v == 2'd2)
  `FC(km_prog_tx, km_prog && !km_dir)
  `FC(km_prog_rx, km_prog && km_dir)
  `FC(km_go, km_go)
  `FC(km_stop, km_stop)
  `FC(ses_open, $rose(ses == 2'd1))
  `FC(ses_established, $rose(ses == 2'd2))
  `FC(ses_end_from_handshake, $past(ses) == 2'd1 && ses == 2'd0 && !in_clr)
  `FC(ses_end_from_established, $past(ses) == 2'd2 && ses == 2'd0 && !in_clr)
  `FC(ses_gver_kill, c_code_q == 0 && c_err_q == 0 && $past(m_ses_q) != 2'd0)
  `FC(ses_clr_kill, clr && ses != 2'd0)
  `FC(kem_kex_stream, c_code_q == 8 && v_stream_q)
  `FC(sign_44, sgn_start && key_pset == 2'd0)
  `FC(sign_65, sgn_start && key_pset == 2'd1)
  `FC(sign_87, sgn_start && key_pset == 2'd2)
  `FC(keygen_seed, kg_start && !busy && !kg_sel && pset != 2'd3)
  `FC(keygen_sideload, kg_start && !busy && kg_sel && sl_valid && pset != 2'd3)
  `FC(pk_stream, pk_valid && pk_ready && pk_last)
  `FC(pk_backpressure, pk_valid && !pk_ready)
  `FC(rs_backpressure, rs_valid && !rs_ready && m_act_q && ridx_q < e_sig_q)
  `FC(rs_sig_backpressure, rs_valid && !rs_ready && m_act_q && in_sig)
  `FC(rs_ct_backpressure, rs_valid && !rs_ready && m_act_q && in_ct)
  `FC(rs_sec_backpressure, rs_valid && !rs_ready && m_sact_q)
  `FC(rn_gap, rn_ready && !rn_valid)
  `FC(rq_gap, busy && m_rx_q && !rq_valid)
  `FC(cmd_while_busy, (kg_start || pk_open) && busy)
  `FC(clr_in_request, clr && m_rx_q)
  `FC(clr_in_sign, clr && ml_busy && !m_kg_q)
  `FC(clr_in_keygen, clr && m_kg_q)
  `FC(clr_in_response, clr && m_act_q && ridx_q > 0)
  `FC(clr_in_kem, clr && km_busy)
  `FC(clr_idle, clr && !busy)
  `FC(drain_bytes, m_drain_q && rq_valid && rq_ready)
  `FC(req_held_by_cmd, rq_valid && !rq_ready && !busy)
  `FC_RST(reset_in_request, rst_n && m_rx_q ##1 !rst_n)
endmodule

bind SPDM_top SPDM_sva #(.NM(NM), .CC_AW(CC_AW)) u_sva (.*);
