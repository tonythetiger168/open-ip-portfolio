// SPDX-License-Identifier: Apache-2.0
// CSE AES-128/192/256 engine: the checker has its own AES (S-box
// generated at time 0 from the GF(2^8) inverse and the affine map,
// byte-array rounds, a separate byte-wise key schedule for Nk = 4, 6, 8),
// tracks the 256-bit key register from the write port, and predicts busy,
// the latency (21, 25 or 28 cycles), done, dout and the protocol-violation
// irq (a key write or start while busy, a start with key_len 3).
`include "cov_macros.svh"
module CSE_sva (
  input logic         clk, rst_n, key_we, start, enc_dec, busy, done, irq,
  input logic [2:0]   key_widx,
  input logic [1:0]   key_len,
  input logic [31:0]  key,
  input logic [127:0] din, dout
);
  `COV_CLOCKING(clk, !rst_n)

  logic [7:0] SB [0:255], ISB [0:255];
  function automatic logic [7:0] gmul(input logic [7:0] a, input logic [7:0] b);
    logic [7:0] p;
    p = 0;
    for (int i = 0; i < 8; i++) begin
      if (b[i]) p ^= a;
      a = {a[6:0], 1'b0} ^ (a[7] ? 8'h1b : 8'h00);
    end
    return p;
  endfunction
  initial begin
    for (int x = 0; x < 256; x++) begin
      logic [7:0] inv, s;
      inv = 0;
      for (int y = 1; y < 256; y++) if (gmul(8'(x), 8'(y)) == 8'h01) inv = 8'(y);
      s = inv ^ {inv[6:0], inv[7]} ^ {inv[5:0], inv[7:6]} ^ {inv[4:0], inv[7:5]} ^ {inv[3:0], inv[7:4]} ^ 8'h63;
      SB[x] = s; ISB[s] = 8'(x);
    end
  end

  typedef logic [7:0] blk_t [0:15];
  function automatic blk_t unpack(input logic [127:0] v);
    for (int i = 0; i < 16; i++) unpack[i] = v[127 - 8*i -: 8];
  endfunction
  function automatic logic [127:0] pack(input blk_t b);
    for (int i = 0; i < 16; i++) pack[127 - 8*i -: 8] = b[i];
  endfunction

  // kl: 0, 1, 2 for 128, 192, 256 bits; k holds the key from bit 255 down
  function automatic logic [127:0] aes(input logic [255:0] k, input logic [1:0] kl,
                                       input logic [127:0] d, input bit enc);
    logic [7:0] wb [0:239];             // the expanded key, byte by byte
    blk_t rk [0:14];
    blk_t s, t;
    logic [7:0] rc, tb [0:3];
    int nk, nr;
    nk = 4 + 2 * kl; nr = 10 + 2 * kl;
    for (int i = 0; i < 4 * nk; i++) wb[i] = k[255 - 8*i -: 8];
    rc = 8'h01;
    for (int i = nk; i < 4 * (nr + 1); i++) begin
      for (int b = 0; b < 4; b++) tb[b] = wb[4*(i-1) + b];
      if (i % nk == 0) begin
        tb[0] = SB[wb[4*(i-1)+1]] ^ rc; tb[1] = SB[wb[4*(i-1)+2]];
        tb[2] = SB[wb[4*(i-1)+3]];      tb[3] = SB[wb[4*(i-1)]];
        rc = gmul(rc, 8'h02);
      end else if (nk == 8 && i % nk == 4)
        for (int b = 0; b < 4; b++) tb[b] = SB[tb[b]];
      for (int b = 0; b < 4; b++) wb[4*i + b] = wb[4*(i-nk) + b] ^ tb[b];
    end
    for (int r = 0; r <= nr; r++)
      for (int i = 0; i < 16; i++) rk[r][i] = wb[16*r + i];
    s = unpack(d);
    if (enc) begin
      for (int i = 0; i < 16; i++) s[i] ^= rk[0][i];
      for (int r = 1; r <= nr; r++) begin
        for (int i = 0; i < 16; i++) t[i] = SB[s[(i + 4 * (i % 4)) % 16]];   // SubBytes + ShiftRows
        if (r < nr)
          for (int c = 0; c < 4; c++)
            for (int j = 0; j < 4; j++)
              s[4*c + j] = gmul(t[4*c + j], 2) ^ gmul(t[4*c + (j+1)%4], 3) ^ t[4*c + (j+2)%4] ^ t[4*c + (j+3)%4];
        else s = t;
        for (int i = 0; i < 16; i++) s[i] ^= rk[r][i];
      end
    end else begin
      for (int i = 0; i < 16; i++) s[i] ^= rk[nr][i];
      for (int r = nr - 1; r >= 0; r--) begin
        for (int i = 0; i < 16; i++) t[(i + 4 * (i % 4)) % 16] = ISB[s[i]];  // InvShiftRows + InvSubBytes
        for (int i = 0; i < 16; i++) t[i] ^= rk[r][i];
        if (r > 0)
          for (int c = 0; c < 4; c++)
            for (int j = 0; j < 4; j++)
              s[4*c + j] = gmul(t[4*c + j], 14) ^ gmul(t[4*c + (j+1)%4], 11) ^
                           gmul(t[4*c + (j+2)%4], 13) ^ gmul(t[4*c + (j+3)%4], 9);
        else s = t;
      end
    end
    return pack(s);
  endfunction
  // start to done: Nr expansion steps of four words, Nr rounds, done
  function automatic int lat(input logic [1:0] kl);
    lat = kl == 2'd0 ? 21 : kl == 2'd1 ? 25 : 28;
  endfunction

  logic [255:0] m_key;
  logic [127:0] m_res;
  int           cnt;                  // cycles of busy left
  logic         m_mode;
  logic [1:0]   m_kl;
  logic f_kw_busy, f_st_busy, f_kw_and_start, f_b2b;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_key <= 0; m_res <= 0; cnt <= 0; m_mode <= 0; m_kl <= 0;
      {f_kw_busy, f_st_busy, f_kw_and_start, f_b2b} <= '0;
    end else begin
      {f_kw_busy, f_st_busy, f_kw_and_start, f_b2b} <= '0;
      if (key_we && cnt == 0) m_key[255 - 32*key_widx -: 32] <= key;
      f_kw_busy <= key_we && cnt != 0;
      f_st_busy <= start && cnt != 0;
      if (cnt != 0) cnt <= cnt - 1;
      else if (start && key_len != 2'd3) begin
        cnt <= lat(key_len); m_mode <= enc_dec; m_kl <= key_len; m_res <= aes(m_key, key_len, din, enc_dec);
        f_kw_and_start <= key_we; f_b2b <= done;
      end
    end
  end

  `SVA_RST(a_reset_idle, !rst_n, !busy && !done && !irq && dout == 0)
  `SVA_INV(a_busy, busy == (cnt != 0))
  `SVA_NXT(a_done_at_latency, cnt == 1, done && dout == m_res)
  `SVA_IMP(a_done_only_at_end, done, $past(cnt) == 1)
  `SVA_NXT(a_irq, 1'b1, irq == $past((key_we || start) && cnt != 0 || start && key_len == 2'd3))

  // per operation: direction x plaintext / ciphertext class, direction x
  // key class, direction of the previous operation x this one, every key
  // word written while idle; decrypt of the previous encrypt's result
  // (round trip) and a changed / reused key between operations
  function automatic logic [1:0] bcls(input logic [127:0] v);
    bcls = (v == '0) ? 2'd0 : (v == '1) ? 2'd1 : 2'd2;
  endfunction
  wire op_go = start && cnt == 0 && key_len != 2'd3;
  logic         m_prev_v, m_prev_mode;
  logic [1:0]   m_prev_kl;
  logic [255:0] m_prev_key;
  logic [127:0] m_prev_res;
  always_ff @(posedge clk or negedge rst_n)
    if (!rst_n) begin m_prev_v <= 0; m_prev_mode <= 0; m_prev_kl <= 0; m_prev_key <= 0; m_prev_res <= 0; end
    else if (op_go) begin
      m_prev_v <= 1; m_prev_mode <= enc_dec; m_prev_kl <= key_len; m_prev_key <= m_key;
      m_prev_res <= aes(m_key, key_len, din, enc_dec);
    end
  // the key bits a key length uses (128: words 0-3, 192: words 0-5)
  function automatic logic [255:0] kused(input logic [255:0] k, input logic [1:0] kl);
    kused = kl == 2'd0 ? {k[255:128], 128'h0} : kl == 2'd1 ? {k[255:64], 64'h0} : k;
  endfunction
  covergroup cg_op @(posedge clk);
    option.per_instance = 1;
    cp_mode: coverpoint enc_dec iff (rst_n && op_go) { bins dec = {0}; bins enc = {1}; }
    cp_din: coverpoint bcls(din) iff (rst_n && op_go) { bins zero = {0}; bins ones = {1}; bins other = {2}; }
    cp_key: coverpoint bcls(m_key) iff (rst_n && op_go) { bins zero = {0}; bins ones = {1}; bins other = {2}; }
    cp_kl: coverpoint key_len iff (rst_n && op_go) { bins k128 = {0}; bins k192 = {1}; bins k256 = {2}; }
    x_mode_din: cross cp_mode, cp_din;
    x_mode_key: cross cp_mode, cp_key;
    x_mode_kl: cross cp_mode, cp_kl;
    cp_prev_kl: coverpoint m_prev_kl iff (rst_n && op_go && m_prev_v) { bins k128 = {0}; bins k192 = {1}; bins k256 = {2}; }
    x_kl_seq: cross cp_prev_kl, cp_kl;
    cp_prev: coverpoint m_prev_mode iff (rst_n && op_go && m_prev_v) { bins dec = {0}; bins enc = {1}; }
    x_seq: cross cp_prev, cp_mode;
    cp_kidx: coverpoint key_widx iff (rst_n && key_we && cnt == 0);
  endgroup
  cg_op u_cg_op = new;
  `FC(round_trip_decrypt, op_go && !enc_dec && m_prev_v && m_prev_mode && din == m_prev_res &&
      m_key == m_prev_key && key_len == m_prev_kl)
  `FC(key_changed_between_ops, op_go && m_prev_v && kused(m_key, key_len) != kused(m_prev_key, m_prev_kl))
  `FC(key_reused_between_ops, op_go && m_prev_v && m_key == m_prev_key && key_len == m_prev_kl)
  `FC(start_reserved_key_len, start && cnt == 0 && key_len == 2'd3)

  `FC(encrypt_done, done && m_mode)
  `FC(decrypt_done, done && !m_mode)
  `FC(key_write_while_busy, f_kw_busy)
  `FC(start_while_busy, f_st_busy)
  `FC(key_write_and_start_same_cycle, f_kw_and_start)
  `FC(start_in_done_cycle, f_b2b)
  `FC(all_ones_data, start && cnt == 0 && din == '1)
  `FC_RST(reset_while_busy, rst_n && busy ##1 !rst_n)
endmodule

bind CSE_top CSE_sva u_sva (.*);
