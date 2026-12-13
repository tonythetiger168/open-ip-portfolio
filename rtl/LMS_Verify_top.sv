// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// LMS_Verify_top v1.0: post-quantum hash-based signature verifier, LMS and
// HSS (RFC 8554, NIST SP 800-208) with the SHA-256 parameter sets: SHA-256
// (n = 32) and SHA-256/192 (n = 24), LMS heights 5 .. 25, LM-OTS Winternitz
// widths 1, 2, 4 and 8, HSS with 1 .. 8 levels. The signature scheme that
// CNSA 2.0 requires for firmware and software signing.
// ----------------------------------------------------------------------------
//  - Public key (sampled at start): pk_L levels (1..8), the top-level LMS
//    type pk_lms, LM-OTS type pk_ots, identifier pk_I and root pk_T (n
//    bytes, byte 0 in bits 255:248; for n = 24 bits 63:0 are ignored).
//    Accepted types: LMS 0x05..0x0E, LM-OTS 0x01..0x08, with the same n.
//  - Signature stream s_* (32-bit words, byte 0 of a field in bits 31:24:
//    the big-endian order of RFC 8554), with valid / ready. The HSS
//    signature is sent with each level reordered so that the signed message
//    follows C (the verifier then needs no signature buffer):
//        Nspk, then for each level l = 0 .. L-1:
//        q, LM-OTS type, C, [l < L-1: the public key of level l+1 =
//        LMS type, LM-OTS type, I, T], y[0 .. p-1], LMS type, path[0 .. h-1]
//    (scripts/lms/lms_model.py to_stream). Each level may use other types
//    than the one above it (they come from the signed public key).
//  - Message port m_* (the message signed by the last level): 32-bit words,
//    byte 0 in bits 31:24; m_last marks the last word and m_nb (0..4) its
//    valid bytes (0 only for an empty message; values above 4 count as 4).
//    Up to 2^MLW - 55 bytes; longer messages wrap the hash length and fail.
//  - done pulses at the end with ok (the signature is valid) and err_code:
//    0 valid, 1 bad public key (pk_L or types), 2 Nspk != L - 1,
//    3 LM-OTS type of a signature differs from its key, 4 LMS type differs,
//    5 leaf index q >= 2^h, 6 a signed public key has bad types,
//    7 the computed root differs (forged or corrupted signature / message).
//    A check stops the verification at the first bad field. err_lvl is the
//    level that failed. While idle both streams are taken and dropped, so a
//    word left over from a rejected signature never reaches the next one.
//  - start is taken when idle; clr aborts from any state and clears every
//    register (the stream words not yet taken are left to the host).
//  - One SHA-256 compression unit, one round per clock (65 clocks a block),
//    shared by the Winternitz chains (one block each, built in one clock)
//    and a byte-serial streaming hash (Q, the OTS public key Kc and the
//    tree nodes), which fills its next block while the unit runs.
//    Chains dominate: about p * (2^w - 1) / 2 blocks per level, e.g.
//    SHA-256 n = 32, w = 8: ~ 34 * 127.5 * 65 = 282 k clocks; w = 4: 33 k.
// ============================================================================
module LMS_Verify_top #(
  parameter int MLW = 24                  // stream hash length counter (bytes)
) (
  input  logic         clk,
  input  logic         rst_n,
  input  logic         start,
  input  logic         clr,
  input  logic [3:0]   pk_L,
  input  logic [31:0]  pk_lms,
  input  logic [31:0]  pk_ots,
  input  logic [127:0] pk_I,
  input  logic [255:0] pk_T,
  input  logic         s_valid,
  input  logic [31:0]  s_data,
  output logic         s_ready,
  input  logic         m_valid,
  input  logic [31:0]  m_data,
  input  logic         m_last,
  input  logic [2:0]   m_nb,
  output logic         m_ready,
  output logic         busy,
  output logic         done,
  output logic         ok,
  output logic [2:0]   err_code,
  output logic [2:0]   err_lvl
);
  localparam logic [2:0] E_PK = 3'd1, E_NSPK = 3'd2, E_OTS = 3'd3, E_LMS = 3'd4, E_Q = 3'd5,
                         E_SPK = 3'd6, E_ROOT = 3'd7;
  localparam logic [15:0] D_PBLC = 16'h8080, D_MESG = 16'h8181, D_LEAF = 16'h8282, D_INTR = 16'h8383;

  // ---------------- parameter sets ----------------
  function automatic logic lms_okt(input logic [31:0] t);
    lms_okt = t >= 32'd5 && t <= 32'd14;
  endfunction
  function automatic logic ots_okt(input logic [31:0] t);
    ots_okt = t >= 32'd1 && t <= 32'd8;
  endfunction
  // both supported and with the same n
  function automatic logic pair_ok(input logic [31:0] lt, input logic [31:0] ot);
    pair_ok = lms_okt(lt) && ots_okt(ot) && ((lt[3:0] >= 4'd10) == (ot[3:0] >= 4'd5));
  endfunction
  function automatic logic [4:0] h_of(input logic [3:0] t);       // LMS type -> h
    case (t)
      4'd5, 4'd10: h_of = 5'd5;
      4'd6, 4'd11: h_of = 5'd10;
      4'd7, 4'd12: h_of = 5'd15;
      4'd8, 4'd13: h_of = 5'd20;
      default:     h_of = 5'd25;
    endcase
  endfunction
  // LM-OTS type -> log2 w (0..3), p, ls
  function automatic logic [1:0] lw_of(input logic [1:0] t);
    lw_of = t[1:0] - 2'd1;
  endfunction
  function automatic logic [8:0] p_of(input logic [3:0] t);
    case (t)
      4'd1: p_of = 9'd265;
      4'd2: p_of = 9'd133;
      4'd3: p_of = 9'd67;
      4'd4: p_of = 9'd34;
      4'd5: p_of = 9'd200;
      4'd6: p_of = 9'd101;
      4'd7: p_of = 9'd51;
      default: p_of = 9'd26;
    endcase
  endfunction
  function automatic logic [3:0] ls_of(input logic [3:0] t);
    case (t)
      4'd1: ls_of = 4'd7;
      4'd2, 4'd6: ls_of = 4'd6;
      4'd3, 4'd7: ls_of = 4'd4;
      4'd5: ls_of = 4'd8;
      default: ls_of = 4'd0;
    endcase
  endfunction

  // ---------------- SHA-256 compression unit ----------------
  localparam logic [32*64-1:0] KT = {
    32'hc67178f2, 32'hbef9a3f7, 32'ha4506ceb, 32'h90befffa,
    32'h8cc70208, 32'h84c87814, 32'h78a5636f, 32'h748f82ee,
    32'h682e6ff3, 32'h5b9cca4f, 32'h4ed8aa4a, 32'h391c0cb3,
    32'h34b0bcb5, 32'h2748774c, 32'h1e376c08, 32'h19a4c116,
    32'h106aa070, 32'hf40e3585, 32'hd6990624, 32'hd192e819,
    32'hc76c51a3, 32'hc24b8b70, 32'ha81a664b, 32'ha2bfe8a1,
    32'h92722c85, 32'h81c2c92e, 32'h766a0abb, 32'h650a7354,
    32'h53380d13, 32'h4d2c6dfc, 32'h2e1b2138, 32'h27b70a85,
    32'h14292967, 32'h06ca6351, 32'hd5a79147, 32'hc6e00bf3,
    32'hbf597fc7, 32'hb00327c8, 32'ha831c66d, 32'h983e5152,
    32'h76f988da, 32'h5cb0a9dc, 32'h4a7484aa, 32'h2de92c6f,
    32'h240ca1cc, 32'h0fc19dc6, 32'hefbe4786, 32'he49b69c1,
    32'hc19bf174, 32'h9bdc06a7, 32'h80deb1fe, 32'h72be5d74,
    32'h550c7dc3, 32'h243185be, 32'h12835b01, 32'hd807aa98,
    32'hab1c5ed5, 32'h923f82a4, 32'h59f111f1, 32'h3956c25b,
    32'he9b5dba5, 32'hb5c0fbcf, 32'h71374491, 32'h428a2f98
  };
  localparam logic [255:0] IV = {32'h6a09e667, 32'hbb67ae85, 32'h3c6ef372, 32'ha54ff53a,
                                 32'h510e527f, 32'h9b05688c, 32'h1f83d9ab, 32'h5be0cd19};
  function automatic logic [31:0] ror(input logic [31:0] x, input int n);
    ror = (x >> n) | (x << (32 - n));
  endfunction
  logic [511:0] blk;                      // schedule window W[t .. t + 15], W[t] at the top
  logic [255:0] hin;                      // chaining input of the running block
  logic [31:0]  sa, sb, sc, sd, se, sf, sg, sh;
  logic [6:0]   srnd;                     // round, 64 = not running
  logic         cfin;                     // rounds over: the result is added this clock
  logic         csrc;                     // 0 streaming hash, 1 chain
  wire          c_idle = srnd == 7'd64 && !cfin;
  wire  [31:0]  w0 = blk[511:480];
  wire  [31:0]  s0 = ror(blk[479:448], 7) ^ ror(blk[479:448], 18) ^ (blk[479:448] >> 3);
  wire  [31:0]  s1 = ror(blk[63:32], 17) ^ ror(blk[63:32], 19) ^ (blk[63:32] >> 10);
  wire  [31:0]  wnew = s1 + blk[223:192] + s0 + w0;
  wire  [31:0]  t1 = sh + (ror(se, 6) ^ ror(se, 11) ^ ror(se, 25)) + ((se & sf) ^ (~se & sg))
                     + KT[32 * srnd[5:0] +: 32] + w0;
  wire  [31:0]  t2 = (ror(sa, 2) ^ ror(sa, 13) ^ ror(sa, 22)) + ((sa & sb) ^ (sa & sc) ^ (sb & sc));
  wire  [255:0] cres = {hin[255:224] + sa, hin[223:192] + sb, hin[191:160] + sc, hin[159:128] + sd,
                        hin[127:96] + se, hin[95:64] + sf, hin[63:32] + sg, hin[31:0] + sh};

  // ---------------- control state ----------------
  typedef enum logic [4:0] {
    ST_IDLE, ST_NSPK, ST_Q, ST_QPRE, ST_OTS, ST_C, ST_PUB, ST_MSG, ST_QFIN, ST_CK,
    ST_KPRE, ST_YR, ST_YC, ST_YZ, ST_KFIN, ST_LT, ST_LPRE, ST_NFEED, ST_NWAIT, ST_PR, ST_NPRE
  } st_t;
  st_t          st;
  logic [3:0]   nL;                       // levels
  logic [2:0]   lvl;
  // current level's key, and the next level's (from the stream)
  // types: only the low 4 bits are kept (a stored type is always a supported one)
  logic [3:0]   k_lms, k_ots, x_lms, x_ots;
  logic         x_lok;                    // the next level's LMS type word is a supported type
  logic [127:0] k_I, x_I;
  logic [255:0] k_T, x_T;
  wire          n24 = k_ots >= 4'd5;
  wire  [4:0]   hh = h_of(k_lms);
  wire  [1:0]   lw = lw_of(k_ots[1:0]);
  wire  [8:0]   pp = p_of(k_ots);
  wire  [3:0]   lsh = ls_of(k_ots);
  wire  [255:0] nmask = n24 ? {{192{1'b1}}, 64'd0} : {256{1'b1}};
  // 2^w - 1; the number of bytes (24, 32) and of words (6, 8) of an n-byte value
  function automatic logic [7:0] wmax_of(input logic [1:0] l);
    wmax_of = 8'hFF >> (4'd8 - (4'd1 << l));
  endfunction
  function automatic logic [5:0] nby_of(input logic n);
    nby_of = n ? 6'd24 : 6'd32;
  endfunction
  function automatic logic [3:0] nwl_of(input logic n);   // last word index of an n-byte value
    nwl_of = n ? 4'd5 : 4'd7;
  endfunction
  logic [24:0]  q;                        // leaf index, < 2^h
  logic [25:0]  node;                     // tree node index, < 2^(h + 1)
  wire  [25:0]  leaf = (26'd1 << hh) + {1'b0, q};   // the leaf's node index 2^h + q
  logic [3:0]   wc;                       // words taken in the current field
  logic [8:0]   yi;                       // chain index i
  logic [7:0]   yj;                       // chain step j
  logic [271:0] S;                        // Q || Cksm, consumed w bits per chain
  logic [255:0] cs;                       // Q, consumed by the checksum
  logic [12:0]  csum;                     // at most 8n / w (2^w - 1) = 8160
  logic [8:0]   cn;                       // checksum coefficients left
  logic [255:0] tmp;                      // chain value / tree node
  logic [255:0] sib;                      // path node
  logic [4:0]   pk;                       // path index
  logic         mlast;                    // the message's last word was taken
  logic [1:0]   ph;                       // node hash phase: 0 leaf, 1 left, 2 right, 3 finish
  logic         odd;                      // the node is a right child (the path node goes left)
  logic         cw;                       // a chain block is running
  logic         creq;                     // chain block requested
  logic         cdone;                    // a chain block finished (result in tmp)

  // ---------------- streaming hash ----------------
  // byte k of the block at bits 511 - 8k
  logic [511:0] fb;
  logic [5:0]   fcnt;
  logic         fpend;                    // fb is full and waits for the unit
  logic [MLW-1:0] tot;                    // message bytes
  logic [255:0] hk;
  logic [1:0]   hp;                       // padding: 0 off, 1 0x80, 2 zeros, 3 length
  logic [2:0]   hpl;                      // length byte
  logic         cstr;                     // the unit runs a streaming block
  wire          hs_idle = hp == 2'd0 && !fpend && !cstr;
  // byte feeders: fv (main) and zv (OTS public key values during the chains)
  logic [255:0] fv, zv;
  logic [5:0]   fn, zn;
  // byte k (0 = most significant) of the 64-bit bit length of the streaming hash
  function automatic logic [7:0] lenb(input logic [MLW-1:0] t, input logic [2:0] k);
    logic [63:0] b;
    b = 64'(t) << 3;
    lenb = b[{3'd7 - k, 3'd0} +: 8];
  endfunction
  logic         push;
  logic [7:0]   pbyte;
  wire  [7:0]   fv_top = fv[255:248];
  wire  [7:0]   zv_top = zv[255:248];
  always_comb begin
    push = 1'b0;
    pbyte = 8'h00;
    if (!fpend) begin
      if (hp == 2'd1) begin push = 1'b1; pbyte = 8'h80; end
      else if (hp == 2'd2) begin push = 1'b1; pbyte = 8'h00; end
      else if (hp == 2'd3) begin push = 1'b1; pbyte = lenb(tot, hpl); end
      else if (fn != 6'd0) begin push = 1'b1; pbyte = fv_top; end
      else if (zn != 6'd0) begin push = 1'b1; pbyte = zv_top; end
    end
  end
  wire          dpush = push && hp == 2'd0;  // a data byte (counted in the length)

  // chain block: I || u32(q) || u16(i) || u8(j) || tmp || padding
  function automatic logic [511:0] cblk_of(input logic n, input logic [127:0] i, input logic [24:0] qq,
                                           input logic [8:0] ci, input logic [7:0] cj, input logic [255:0] t);
    cblk_of = n ? {i, 7'd0, qq, 7'd0, ci, cj, t[255:64], 8'h80, 64'd0, 64'd376}
                : {i, 7'd0, qq, 7'd0, ci, cj, t, 8'h80, 64'd440};
  endfunction
  // 22-byte prefix I || u32(x) || u16(d), top aligned in fv
  function automatic logic [255:0] pre(input logic [127:0] i, input logic [31:0] x, input logic [15:0] d);
    pre = {i, x, d, 80'd0};
  endfunction

  wire          s_take = s_valid && s_ready;
  wire          m_take = m_valid && m_ready;
  always_comb begin
    s_ready = 1'b0;
    case (st)
      ST_IDLE, ST_NSPK, ST_Q, ST_OTS, ST_LT: s_ready = 1'b1;
      ST_C, ST_PUB: s_ready = fn == 6'd0;
      ST_YR, ST_PR: s_ready = 1'b1;
      default: s_ready = 1'b0;
    endcase
  end
  assign m_ready = st == ST_MSG && fn == 6'd0 && !mlast || st == ST_IDLE;
  assign busy = st != ST_IDLE;

  task automatic fail(input logic [2:0] c);
    st <= ST_IDLE;
    done <= 1'b1;
    ok <= 1'b0;
    err_code <= c;
    err_lvl <= lvl;
  endtask

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= ST_IDLE;
      blk <= '0; hin <= '0;
      {sa, sb, sc, sd, se, sf, sg, sh} <= '0;
      srnd <= 7'd64; cfin <= 1'b0; csrc <= 1'b0;
      nL <= '0; lvl <= '0;
      k_lms <= '0; k_ots <= '0; x_lms <= '0; x_ots <= '0; x_lok <= 1'b0;
      k_I <= '0; x_I <= '0; k_T <= '0; x_T <= '0;
      q <= '0; node <= '0; wc <= '0; yi <= '0; yj <= '0;
      S <= '0; cs <= '0; csum <= '0; cn <= '0;
      tmp <= '0; sib <= '0; pk <= '0; mlast <= 1'b0; creq <= 1'b0; cdone <= 1'b0;
      ph <= '0; odd <= 1'b0; cw <= 1'b0;
      fb <= '0; fcnt <= '0; fpend <= 1'b0; tot <= '0; hk <= '0; hp <= '0; hpl <= '0; cstr <= 1'b0;
      fv <= '0; zv <= '0; fn <= '0; zn <= '0;
      done <= 1'b0; ok <= 1'b0; err_code <= '0; err_lvl <= '0;
    end else if (clr) begin
      st <= ST_IDLE;
      blk <= '0; hin <= '0;
      {sa, sb, sc, sd, se, sf, sg, sh} <= '0;
      srnd <= 7'd64; cfin <= 1'b0; csrc <= 1'b0;
      nL <= '0; lvl <= '0;
      k_lms <= '0; k_ots <= '0; x_lms <= '0; x_ots <= '0; x_lok <= 1'b0;
      k_I <= '0; x_I <= '0; k_T <= '0; x_T <= '0;
      q <= '0; node <= '0; wc <= '0; yi <= '0; yj <= '0;
      S <= '0; cs <= '0; csum <= '0; cn <= '0;
      tmp <= '0; sib <= '0; pk <= '0; mlast <= 1'b0; creq <= 1'b0; cdone <= 1'b0;
      ph <= '0; odd <= 1'b0; cw <= 1'b0;
      fb <= '0; fcnt <= '0; fpend <= 1'b0; tot <= '0; hk <= '0; hp <= '0; hpl <= '0; cstr <= 1'b0;
      fv <= '0; zv <= '0; fn <= '0; zn <= '0;
      done <= 1'b0; ok <= 1'b0; err_code <= '0; err_lvl <= '0;
    end else begin
      done <= 1'b0;
      cdone <= 1'b0;

      // ---- compression unit ----
      if (srnd != 7'd64) begin
        blk <= {blk[479:0], wnew};
        {sa, sb, sc, sd, se, sf, sg, sh} <= {t1 + t2, sa, sb, sc, sd + t1, se, sf, sg};
        srnd <= srnd + 7'd1;
        if (srnd == 7'd63) cfin <= 1'b1;
      end
      if (cfin) begin
        cfin <= 1'b0;
        blk <= '0;
        {sa, sb, sc, sd, se, sf, sg, sh} <= '0;
        if (csrc) begin
          tmp <= cres & nmask;
          cdone <= 1'b1;
        end else begin
          hk <= cres;
          cstr <= 1'b0;
        end
      end
      if (c_idle) begin
        if (fpend) begin
          blk <= fb;
          hin <= hk;
          {sa, sb, sc, sd, se, sf, sg, sh} <= hk;
          srnd <= 7'd0;
          csrc <= 1'b0;
          cstr <= 1'b1;
          fpend <= 1'b0;
          fb <= '0;
        end else if (creq) begin
          blk <= cblk_of(n24, k_I, q, yi, yj, tmp);
          hin <= IV;
          {sa, sb, sc, sd, se, sf, sg, sh} <= IV;
          srnd <= 7'd0;
          csrc <= 1'b1;
          creq <= 1'b0;
        end
      end

      // ---- streaming hash: one byte per clock ----
      if (push) begin
        fb[{~fcnt, 3'd0} +: 8] <= pbyte;
        fcnt <= fcnt + 6'd1;
        if (fcnt == 6'd63) fpend <= 1'b1;
        if (dpush) tot <= tot + 1'b1;
        if (hp == 2'd0 && fn != 6'd0) begin fv <= fv << 8; fn <= fn - 6'd1; end
        else if (hp == 2'd0) begin zv <= zv << 8; zn <= zn - 6'd1; end
        case (hp)
          2'd1: hp <= fcnt == 6'd55 ? 2'd3 : 2'd2;
          2'd2: if (fcnt == 6'd55) hp <= 2'd3;
          2'd3: begin
            hpl <= hpl + 3'd1;
            if (hpl == 3'd7) hp <= 2'd0;
          end
          default: ;
        endcase
      end

      // ---- main sequence ----
      case (st)
        ST_IDLE: if (start) begin
          lvl <= '0;
          nL <= pk_L;
          k_lms <= pk_lms[3:0]; k_ots <= pk_ots[3:0]; k_I <= pk_I; k_T <= pk_T;
          ok <= 1'b0;
          err_code <= '0;
          err_lvl <= '0;
          if (!(pk_L >= 4'd1 && pk_L <= 4'd8) || !pair_ok(pk_lms, pk_ots)) begin
            fail(E_PK);
            err_lvl <= '0;                       // lvl still holds the last run's level
          end else st <= ST_NSPK;
        end
        ST_NSPK: if (s_take) begin
          if (s_data != {28'd0, nL - 4'd1}) fail(E_NSPK);
          else st <= ST_Q;
        end
        ST_Q: if (s_take) begin
          if ((s_data >> hh) != 32'd0) fail(E_Q);
          else begin
            q <= s_data[24:0];
            // open the hash of the message: I || q || D_MESG
            hk <= IV; fcnt <= '0; tot <= '0;
            fv <= pre(k_I, s_data, D_MESG);
            fn <= 6'd22;
            st <= ST_QPRE;
          end
        end
        ST_QPRE: st <= ST_OTS;            // the prefix is fed while the next word is checked
        ST_OTS: if (s_take) begin
          if (s_data != {28'd0, k_ots}) fail(E_OTS);
          else begin
            wc <= '0;
            st <= ST_C;
          end
        end
        ST_C: if (s_take) begin             // C, fed to the message hash
          fv <= {s_data, 224'd0};
          fn <= 6'd4;
          wc <= wc + 4'd1;
          if (wc == nwl_of(n24)) begin
            wc <= '0;
            mlast <= 1'b0;
            if ({1'b0, lvl} == nL - 4'd1) st <= ST_MSG;
            else st <= ST_PUB;
          end
        end
        ST_PUB: if (s_take) begin           // the public key of the next level
          fv <= {s_data, 224'd0};
          fn <= 6'd4;
          wc <= wc + 4'd1;
          case (wc)
            4'd0: begin x_lms <= s_data[3:0]; x_lok <= lms_okt(s_data); end
            4'd1: x_ots <= s_data[3:0];
            4'd2, 4'd3, 4'd4, 4'd5: x_I[{2'd3 - wc[1:0] + 2'd2, 5'd0} +: 32] <= s_data;
            default: x_T[{3'd7 - (wc[2:0] - 3'd6), 5'd0} +: 32] <= s_data;
          endcase
          if (wc == 4'd1 && !(x_lok && pair_ok({28'd0, x_lms}, s_data))) fail(E_SPK);
          else if (wc == (x_ots >= 4'd5 ? 4'd11 : 4'd13)) st <= ST_QFIN;
        end
        ST_MSG: begin
          if (m_take) begin
            fv <= {m_data, 224'd0};
            fn <= m_last ? (m_nb > 3'd4 ? 6'd4 : {3'd0, m_nb}) : 6'd4;
            if (m_last) mlast <= 1'b1;
          end
          if (mlast && fn == 6'd0) st <= ST_QFIN;
        end
        ST_QFIN: if (fn == 6'd0 && hp == 2'd0) begin
          hp <= 2'd1; hpl <= '0;
          st <= ST_CK;
          cn <= 9'd0;
        end
        ST_CK: begin
          if (cn == 9'd0) begin
            // wait for the message hash, then load Q
            if (hs_idle && hp == 2'd0) begin
              cs <= hk & nmask;
              S <= {hk & nmask, 16'd0};
              csum <= '0;
              cn <= {nby_of(n24), 3'd0} >> lw;   // u = 8n / w coefficients
            end
          end else begin
            csum <= csum + {5'd0, wmax_of(lw) - (cs[255:248] >> (4'd8 - (4'd1 << lw)))};
            cs <= cs << (4'd1 << lw);
            cn <= cn - 9'd1;
            if (cn == 9'd1) st <= ST_KPRE;
          end
        end
        ST_KPRE: begin
          // checksum into S, open the hash of the OTS public key: I || q || D_PBLC
          if (n24) S[79:64] <= 16'(csum) << lsh;
          else S[15:0] <= 16'(csum) << lsh;
          hk <= IV; fcnt <= '0; tot <= '0;
          fv <= pre(k_I, 32'(q), D_PBLC);
          fn <= 6'd22;
          yi <= '0;
          wc <= '0;
          st <= ST_YR;
        end
        ST_YR: if (s_take) begin            // y[i]
          tmp[{3'd7 - wc[2:0], 5'd0} +: 32] <= s_data;
          wc <= wc + 4'd1;
          if (wc == nwl_of(n24)) begin
            wc <= '0;
            yj <= S[271:264] >> (4'd8 - (4'd1 << lw));
            st <= ST_YC;
          end
        end
        ST_YC: begin
          if (!cw) begin
            if (yj == wmax_of(lw)) st <= ST_YZ;
            else begin
              creq <= 1'b1;               // H(I || q || i || j || tmp)
              cw <= 1'b1;
            end
          end else if (cdone) begin
            cw <= 1'b0;
            yj <= yj + 8'd1;
          end
        end
        ST_YZ: if (zn == 6'd0 && fn == 6'd0) begin
          zv <= tmp;
          zn <= nby_of(n24);
          S <= S << (4'd1 << lw);
          yi <= yi + 9'd1;
          if (yi == pp - 9'd1) st <= ST_KFIN;
          else st <= ST_YR;
        end
        ST_KFIN: if (zn == 6'd0 && hp == 2'd0) begin
          hp <= 2'd1; hpl <= '0;
          st <= ST_LT;
        end
        ST_LT: if (s_take) begin
          if (s_data != {28'd0, k_lms}) fail(E_LMS);
          else st <= ST_LPRE;
        end
        ST_LPRE: if (hs_idle && hp == 2'd0) begin
          // Kc -> tmp; leaf: I || u32(2^h + q) || D_LEAF || Kc
          tmp <= hk & nmask;
          hk <= IV; fcnt <= '0; tot <= '0;
          fv <= pre(k_I, {6'd0, leaf}, D_LEAF);
          fn <= 6'd22;
          node <= leaf;
          pk <= '0;
          ph <= 2'd0;
          st <= ST_NFEED;
        end
        ST_NFEED: if (fn == 6'd0) begin
          case (ph)
            2'd0: begin fv <= tmp; fn <= nby_of(n24); ph <= 2'd3; end            // leaf: Kc
            2'd1: begin fv <= odd ? sib : tmp; fn <= nby_of(n24); ph <= 2'd2; end // left
            2'd2: begin fv <= odd ? tmp : sib; fn <= nby_of(n24); ph <= 2'd3; end // right
            default: begin hp <= 2'd1; hpl <= '0; st <= ST_NWAIT; end
          endcase
        end
        ST_NWAIT: if (hs_idle && hp == 2'd0) begin
          tmp <= hk & nmask;
          if (pk != hh) begin
            wc <= '0;
            st <= ST_PR;
          end else if (((hk ^ k_T) & nmask) != '0) begin
            fail(E_ROOT);
          end else if ({1'b0, lvl} == nL - 4'd1) begin
            st <= ST_IDLE;
            done <= 1'b1;
            ok <= 1'b1;
            err_code <= '0;
            err_lvl <= lvl;
          end else begin
            lvl <= lvl + 3'd1;
            k_lms <= x_lms; k_ots <= x_ots; k_I <= x_I; k_T <= x_T;
            st <= ST_Q;
          end
        end
        ST_PR: if (s_take) begin            // path[pk]
          sib[{3'd7 - wc[2:0], 5'd0} +: 32] <= s_data;
          wc <= wc + 4'd1;
          if (wc == nwl_of(n24)) st <= ST_NPRE;
        end
        ST_NPRE: begin
          // I || u32(node / 2) || D_INTR || left || right; an odd node is a right child
          hk <= IV; fcnt <= '0; tot <= '0;
          fv <= pre(k_I, {7'd0, node[25:1]}, D_INTR);
          fn <= 6'd22;
          odd <= node[0];
          node <= node >> 1;
          pk <= pk + 5'd1;
          ph <= 2'd1;
          st <= ST_NFEED;
        end
        default: st <= ST_IDLE;
      endcase
    end
  end
endmodule
