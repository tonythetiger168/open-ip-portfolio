// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Crypto & Security Engine -- SHA-256, SHA-384 and SHA-512 (FIPS 180-4) with
// HMAC (RFC 2104 / FIPS 198-1).
//   * One compression datapath for both word sizes: 64-bit registers, used
//     32 bits wide for SHA-256; 64 rounds (SHA-256) or 80 rounds (SHA-384 /
//     SHA-512), 1 round/clk, on-the-fly message schedule. SHA-384 / SHA-512
//     are the CNSA 2.0 hash functions.
//   * alg selects the hash: 0 SHA-256, 1 SHA-384, 2 SHA-512 (3 reserved)
//   * Message port: one block written as 8 x 128-bit words, MSW first;
//     SHA-256 uses words 0-3 (64 bytes), SHA-384 / SHA-512 words 0-7 (128
//     bytes). msg_len is the message length in bytes (0..64 for SHA-256,
//     0..128 for SHA-384 / SHA-512); padding (0x80 || 0 || length) is done
//     internally, including the two-block corner case.
//   * HMAC mode: the key block (64 or 128 bytes, words 0-3 or 0-7 of the key
//     port, zero-padded by the driver); ipad/opad and the two-pass
//     H(K^opad || H(K^ipad || msg)) are computed automatically
//   * digest[511:0] + done: the digest right-aligned (SHA-256 in [255:0],
//     SHA-384 in [383:0]); any start/key/msg write while busy -> irq pulse;
//     a start with msg_len over the block size or the reserved alg is
//     rejected (irq pulse, engine stays idle)
// IP design implementation v2.0 -- Apache-2.0
// ============================================================================
module Crypto___Security_Engine_top (

  input  logic         clk,
  input  logic         rst_n,
  // message block port (8 x 128-bit, MSW first)
  input  logic         msg_we,
  input  logic [2:0]   msg_widx,
  input  logic [127:0] msg,
  // HMAC key block port (8 x 128-bit, MSW first, zero-padded by driver)
  input  logic         key_we,
  input  logic [2:0]   key_widx,
  input  logic [127:0] key,
  // command port
  input  logic [7:0]   msg_len,        // message length in bytes (0..64 / 0..128)
  input  logic         start,
  input  logic         mode,           // 0 = hash, 1 = HMAC
  input  logic [1:0]   alg,            // 0 = SHA-256, 1 = SHA-384, 2 = SHA-512
  output logic         busy,
  output logic         done,
  output logic [511:0] digest,
  output logic         irq
);

  // ------------------------------------------------------------------
  // constants: the SHA-512 round constants; the SHA-256 ones are their
  // upper 32 bits (FIPS 180-4 4.2.2 / 4.2.3). Likewise the SHA-256
  // initial value is the upper half of the SHA-512 one.
  // ------------------------------------------------------------------
  function automatic logic [63:0] k512(input logic [6:0] t);
    case (t)
      7'd0: k512 = 64'h428a2f98d728ae22; 7'd1: k512 = 64'h7137449123ef65cd;
      7'd2: k512 = 64'hb5c0fbcfec4d3b2f; 7'd3: k512 = 64'he9b5dba58189dbbc;
      7'd4: k512 = 64'h3956c25bf348b538; 7'd5: k512 = 64'h59f111f1b605d019;
      7'd6: k512 = 64'h923f82a4af194f9b; 7'd7: k512 = 64'hab1c5ed5da6d8118;
      7'd8: k512 = 64'hd807aa98a3030242; 7'd9: k512 = 64'h12835b0145706fbe;
      7'd10: k512 = 64'h243185be4ee4b28c; 7'd11: k512 = 64'h550c7dc3d5ffb4e2;
      7'd12: k512 = 64'h72be5d74f27b896f; 7'd13: k512 = 64'h80deb1fe3b1696b1;
      7'd14: k512 = 64'h9bdc06a725c71235; 7'd15: k512 = 64'hc19bf174cf692694;
      7'd16: k512 = 64'he49b69c19ef14ad2; 7'd17: k512 = 64'hefbe4786384f25e3;
      7'd18: k512 = 64'h0fc19dc68b8cd5b5; 7'd19: k512 = 64'h240ca1cc77ac9c65;
      7'd20: k512 = 64'h2de92c6f592b0275; 7'd21: k512 = 64'h4a7484aa6ea6e483;
      7'd22: k512 = 64'h5cb0a9dcbd41fbd4; 7'd23: k512 = 64'h76f988da831153b5;
      7'd24: k512 = 64'h983e5152ee66dfab; 7'd25: k512 = 64'ha831c66d2db43210;
      7'd26: k512 = 64'hb00327c898fb213f; 7'd27: k512 = 64'hbf597fc7beef0ee4;
      7'd28: k512 = 64'hc6e00bf33da88fc2; 7'd29: k512 = 64'hd5a79147930aa725;
      7'd30: k512 = 64'h06ca6351e003826f; 7'd31: k512 = 64'h142929670a0e6e70;
      7'd32: k512 = 64'h27b70a8546d22ffc; 7'd33: k512 = 64'h2e1b21385c26c926;
      7'd34: k512 = 64'h4d2c6dfc5ac42aed; 7'd35: k512 = 64'h53380d139d95b3df;
      7'd36: k512 = 64'h650a73548baf63de; 7'd37: k512 = 64'h766a0abb3c77b2a8;
      7'd38: k512 = 64'h81c2c92e47edaee6; 7'd39: k512 = 64'h92722c851482353b;
      7'd40: k512 = 64'ha2bfe8a14cf10364; 7'd41: k512 = 64'ha81a664bbc423001;
      7'd42: k512 = 64'hc24b8b70d0f89791; 7'd43: k512 = 64'hc76c51a30654be30;
      7'd44: k512 = 64'hd192e819d6ef5218; 7'd45: k512 = 64'hd69906245565a910;
      7'd46: k512 = 64'hf40e35855771202a; 7'd47: k512 = 64'h106aa07032bbd1b8;
      7'd48: k512 = 64'h19a4c116b8d2d0c8; 7'd49: k512 = 64'h1e376c085141ab53;
      7'd50: k512 = 64'h2748774cdf8eeb99; 7'd51: k512 = 64'h34b0bcb5e19b48a8;
      7'd52: k512 = 64'h391c0cb3c5c95a63; 7'd53: k512 = 64'h4ed8aa4ae3418acb;
      7'd54: k512 = 64'h5b9cca4f7763e373; 7'd55: k512 = 64'h682e6ff3d6b2b8a3;
      7'd56: k512 = 64'h748f82ee5defb2fc; 7'd57: k512 = 64'h78a5636f43172f60;
      7'd58: k512 = 64'h84c87814a1f0ab72; 7'd59: k512 = 64'h8cc702081a6439ec;
      7'd60: k512 = 64'h90befffa23631e28; 7'd61: k512 = 64'ha4506cebde82bde9;
      7'd62: k512 = 64'hbef9a3f7b2c67915; 7'd63: k512 = 64'hc67178f2e372532b;
      7'd64: k512 = 64'hca273eceea26619c; 7'd65: k512 = 64'hd186b8c721c0c207;
      7'd66: k512 = 64'heada7dd6cde0eb1e; 7'd67: k512 = 64'hf57d4f7fee6ed178;
      7'd68: k512 = 64'h06f067aa72176fba; 7'd69: k512 = 64'h0a637dc5a2c898a6;
      7'd70: k512 = 64'h113f9804bef90dae; 7'd71: k512 = 64'h1b710b35131c471b;
      7'd72: k512 = 64'h28db77f523047d84; 7'd73: k512 = 64'h32caab7b40c72493;
      7'd74: k512 = 64'h3c9ebe0a15c9bebc; 7'd75: k512 = 64'h431d67c49c100d4c;
      7'd76: k512 = 64'h4cc5d4becb3e42b6; 7'd77: k512 = 64'h597f299cfc657e2a;
      7'd78: k512 = 64'h5fcb6fab3ad6faec; default: k512 = 64'h6c44198c4a475817;
    endcase
  endfunction

  function automatic logic [63:0] h512(input logic [2:0] i);
    case (i)
      3'd0: h512 = 64'h6a09e667f3bcc908; 3'd1: h512 = 64'hbb67ae8584caa73b;
      3'd2: h512 = 64'h3c6ef372fe94f82b; 3'd3: h512 = 64'ha54ff53a5f1d36f1;
      3'd4: h512 = 64'h510e527fade682d1; 3'd5: h512 = 64'h9b05688c2b3e6c1f;
      3'd6: h512 = 64'h1f83d9abfb41bd6b; default: h512 = 64'h5be0cd19137e2179;
    endcase
  endfunction
  function automatic logic [63:0] h384(input logic [2:0] i);
    case (i)
      3'd0: h384 = 64'hcbbb9d5dc1059ed8; 3'd1: h384 = 64'h629a292a367cd507;
      3'd2: h384 = 64'h9159015a3070dd17; 3'd3: h384 = 64'h152fecd8f70e5939;
      3'd4: h384 = 64'h67332667ffc00b31; 3'd5: h384 = 64'h8eb44a8768581511;
      3'd6: h384 = 64'hdb0c2e0d64f98fa7; default: h384 = 64'h47b5481dbefa4fa4;
    endcase
  endfunction
  function automatic logic [63:0] hinit(input logic [1:0] a, input logic [2:0] i);
    hinit = a == 2'd0 ? h512(i) >> 32 : a == 2'd1 ? h384(i) : h512(i);
  endfunction

  // ------------------------------------------------------------------
  // round functions; w = 1: 64-bit words (SHA-384 / SHA-512)
  // ------------------------------------------------------------------
  function automatic logic [31:0] ror32(input logic [31:0] x, input integer n);
    ror32 = (x >> n) | (x << (32 - n));
  endfunction
  function automatic logic [63:0] ror64(input logic [63:0] x, input integer n);
    ror64 = (x >> n) | (x << (64 - n));
  endfunction
  function automatic logic [63:0] bs0(input logic w, input logic [63:0] x);   // big sigma 0
    bs0 = w ? ror64(x, 28) ^ ror64(x, 34) ^ ror64(x, 39)
            : {32'h0, ror32(x[31:0], 2) ^ ror32(x[31:0], 13) ^ ror32(x[31:0], 22)};
  endfunction
  function automatic logic [63:0] bs1(input logic w, input logic [63:0] x);   // big sigma 1
    bs1 = w ? ror64(x, 14) ^ ror64(x, 18) ^ ror64(x, 41)
            : {32'h0, ror32(x[31:0], 6) ^ ror32(x[31:0], 11) ^ ror32(x[31:0], 25)};
  endfunction
  function automatic logic [63:0] ss0(input logic w, input logic [63:0] x);   // small sigma 0
    ss0 = w ? ror64(x, 1) ^ ror64(x, 8) ^ (x >> 7)
            : {32'h0, ror32(x[31:0], 7) ^ ror32(x[31:0], 18) ^ (x[31:0] >> 3)};
  endfunction
  function automatic logic [63:0] ss1(input logic w, input logic [63:0] x);   // small sigma 1
    ss1 = w ? ror64(x, 19) ^ ror64(x, 61) ^ (x >> 6)
            : {32'h0, ror32(x[31:0], 17) ^ ror32(x[31:0], 19) ^ (x[31:0] >> 10)};
  endfunction

  // ------------------------------------------------------------------
  // registers
  // ------------------------------------------------------------------
  typedef enum logic [2:0] {S_IDLE, S_BLK, S_RND, S_FIN, S_DONE} sstate_t;
  sstate_t      cs;
  logic         mode_q;             // 1 = HMAC
  logic [1:0]   alg_q;
  logic [7:0]   len_q;
  logic [6:0]   rcnt;               // round counter 0..63 / 0..79
  logic [1023:0] msg_q, key_q;
  logic [63:0]  H  [0:7];           // hash state
  logic [63:0]  A  [0:7];           // working variables a..h
  logic [63:0]  W  [0:15];          // message schedule window
  logic [63:0]  dr [0:7];           // digest register
  logic [2:0]   blk_type;           // current block being compressed

  localparam logic [2:0] B_NONE  = 3'd0;
  localparam logic [2:0] B_IPAD  = 3'd1;
  localparam logic [2:0] B_MSG0  = 3'd2;
  localparam logic [2:0] B_MSG1  = 3'd3;
  localparam logic [2:0] B_OPAD  = 3'd4;
  localparam logic [2:0] B_OUTER = 3'd5;

  wire        wd   = alg_q != 2'd0;                 // 64-bit words
  wire [63:0] mask = wd ? '1 : 64'h0000_0000_FFFF_FFFF;
  wire [7:0]  bsz  = wd ? 8'd128 : 8'd64;           // block bytes
  wire [7:0]  lpos = wd ? 8'd112 : 8'd56;           // first byte of the length field

  assign busy   = (cs != S_IDLE);
  assign digest = alg_q == 2'd0 ? {256'h0, dr[0][31:0], dr[1][31:0], dr[2][31:0], dr[3][31:0],
                                    dr[4][31:0], dr[5][31:0], dr[6][31:0], dr[7][31:0]} :
                  alg_q == 2'd1 ? {128'h0, dr[0], dr[1], dr[2], dr[3], dr[4], dr[5]} :
                                  {dr[0], dr[1], dr[2], dr[3], dr[4], dr[5], dr[6], dr[7]};

  // hashed byte count of the inner pass (key block + message), 0..256;
  // the bit length is {nbytes, 3'b000}, at most 12 bits
  wire [8:0]  nbytes = (mode_q ? {1'b0, bsz} : 9'd0) + {1'b0, len_q};
  // the outer pass: key block + inner digest (32, 48 or 64 bytes)
  wire [8:0]  obytes = {1'b0, bsz} + (alg_q == 2'd0 ? 9'd32 : alg_q == 2'd1 ? 9'd48 : 9'd64);

  // the last two bytes of a length field holding n bytes
  function automatic logic [7:0] len_byte(input logic [7:0] p, input logic [8:0] n);
    len_byte = p == bsz - 8'd2 ? {4'h0, n[8:5]} : p == bsz - 8'd1 ? {n[4:0], 3'b000} : 8'h00;
  endfunction

  // ------------------------------------------------------------------
  // padded-block byte construction (p: byte in the block)
  // ------------------------------------------------------------------
  // first (or only) message block: msg bytes || 0x80 || 0 || (length if it fits)
  function automatic logic [7:0] msg0_byte(input logic [7:0] p);
    if (p < len_q)                             msg0_byte = msg_q[1023 - 8 * p -: 8];
    else if (p == len_q)                       msg0_byte = 8'h80;
    else if (len_q < lpos && p >= lpos)        msg0_byte = len_byte(p, nbytes);
    else                                       msg0_byte = 8'h00;
  endfunction
  // second message block (len_q >= lpos): zeros || length (0x80 first if the
  // message filled the first block)
  function automatic logic [7:0] msg1_byte(input logic [7:0] p);
    if (len_q == bsz && p == 8'd0)             msg1_byte = 8'h80;
    else if (p >= lpos)                        msg1_byte = len_byte(p, nbytes);
    else                                       msg1_byte = 8'h00;
  endfunction
  // HMAC outer block: inner digest || 0x80 || 0 || length
  function automatic logic [7:0] outer_byte(input logic [7:0] p);
    logic [7:0] dl;
    dl = alg_q == 2'd0 ? 8'd32 : alg_q == 2'd1 ? 8'd48 : 8'd64;
    if (p < dl)          outer_byte = wd ? dr[p[5:3]][63 - 8 * p[2:0] -: 8] : dr[p[4:2]][31 - 8 * p[1:0] -: 8];
    else if (p == dl)    outer_byte = 8'h80;
    else if (p >= lpos)  outer_byte = len_byte(p, obytes);
    else                 outer_byte = 8'h00;
  endfunction
  function automatic logic [7:0] blk_byte(input logic [2:0] bt, input logic [7:0] p);
    case (bt)
      B_IPAD:  blk_byte = key_q[1023 - 8 * p -: 8] ^ 8'h36;
      B_OPAD:  blk_byte = key_q[1023 - 8 * p -: 8] ^ 8'h5c;
      B_MSG0:  blk_byte = msg0_byte(p);
      B_MSG1:  blk_byte = msg1_byte(p);
      default: blk_byte = outer_byte(p);          // B_OUTER
    endcase
  endfunction
  // word wi of the block selected by bt (big-endian bytes)
  function automatic logic [63:0] blk_word(input logic [2:0] bt, input logic [3:0] wi);
    // both word sizes from constant byte positions (wi is a loop constant
    // at the call), then the one for the algorithm
    logic [63:0] w64;
    logic [31:0] w32;
    for (int b = 0; b < 8; b++) w64[63 - 8 * b -: 8] = blk_byte(bt, {1'b0, wi, 3'(b)});
    for (int b = 0; b < 4; b++) w32[31 - 8 * b -: 8] = blk_byte(bt, {2'b00, wi, 2'(b)});
    blk_word = wd ? w64 : {32'h0, w32};
  endfunction

  // next block in the hash programme (all inputs explicit: some simulators
  // do not sensitise continuous assignments to function-referenced globals)
  function automatic logic [2:0] next_blk(input logic [2:0] bt, input logic [7:0] ln,
                                          input logic [7:0] lp, input logic hm);
    case (bt)
      B_IPAD:  next_blk = B_MSG0;
      B_MSG0:  next_blk = (ln >= lp) ? B_MSG1 : (hm ? B_OPAD : B_NONE);
      B_MSG1:  next_blk = hm ? B_OPAD : B_NONE;
      B_OPAD:  next_blk = B_OUTER;
      default: next_blk = B_NONE;
    endcase
  endfunction

  // round combinational terms (masked to 32 bits for SHA-256)
  wire [63:0] ch   = (A[4] & A[5]) ^ (~A[4] & A[6]);
  wire [63:0] maj  = (A[0] & A[1]) ^ (A[0] & A[2]) ^ (A[1] & A[2]);
  wire [63:0] kt   = wd ? k512(rcnt) : k512(rcnt) >> 32;
  wire [63:0] t1   = A[7] + bs1(wd, A[4]) + ch + kt + W[0];
  wire [63:0] t2   = bs0(wd, A[0]) + maj;
  wire [63:0] wnew = ss1(wd, W[14]) + W[9] + ss0(wd, W[1]) + W[0];
  wire [6:0]  rlast = wd ? 7'd79 : 7'd63;

  wire [2:0] nxt_blk = next_blk(blk_type, len_q, lpos, mode_q);

  // ------------------------------------------------------------------
  // sequential control
  // ------------------------------------------------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cs       <= S_IDLE;
      mode_q   <= 1'b0;
      alg_q    <= 2'd0;
      len_q    <= 8'd0;
      rcnt     <= 7'd0;
      blk_type <= B_NONE;
      msg_q    <= '0;
      key_q    <= '0;
      for (int i = 0; i < 8; i++) begin
        H[i]  <= 64'h0;
        A[i]  <= 64'h0;
        dr[i] <= 64'h0;
      end
      for (int i = 0; i < 16; i++) W[i] <= 64'h0;
      done <= 1'b0;
      irq  <= 1'b0;
    end else begin
      done <= 1'b0;
      irq  <= 1'b0;

      // register write ports; writes during busy are violations
      if (msg_we) begin
        if (cs != S_IDLE) irq <= 1'b1;
        else msg_q[1023 - 128 * msg_widx -: 128] <= msg;
      end
      if (key_we) begin
        if (cs != S_IDLE) irq <= 1'b1;
        else key_q[1023 - 128 * key_widx -: 128] <= key;
      end
      if (start && (cs != S_IDLE)) irq <= 1'b1;

      case (cs)
        S_IDLE: if (start && (alg == 2'd3 || msg_len > (alg == 2'd0 ? 8'd64 : 8'd128))) begin
          irq <= 1'b1;                     // reserved alg or over-long message: rejected
        end else if (start) begin
          mode_q   <= mode;
          alg_q    <= alg;
          len_q    <= msg_len;
          blk_type <= mode ? B_IPAD : B_MSG0;
          for (int i = 0; i < 8; i++) H[i] <= hinit(alg, i[2:0]);
          cs       <= S_BLK;
        end
        S_BLK: begin
          for (int i = 0; i < 16; i++) W[i] <= blk_word(blk_type, i[3:0]);
          for (int i = 0; i < 8; i++)  A[i] <= H[i];
          rcnt <= 7'd0;
          cs   <= S_RND;
        end
        S_RND: begin
          // compression round
          A[7] <= A[6];
          A[6] <= A[5];
          A[5] <= A[4];
          A[4] <= (A[3] + t1) & mask;
          A[3] <= A[2];
          A[2] <= A[1];
          A[1] <= A[0];
          A[0] <= (t1 + t2) & mask;
          // message schedule window
          for (int i = 0; i < 15; i++) W[i] <= W[i+1];
          W[15] <= wnew & mask;
          if (rcnt == rlast) cs <= S_FIN;
          else rcnt <= rcnt + 7'd1;
        end
        S_FIN: begin
          for (int i = 0; i < 8; i++) begin
            if ((nxt_blk == B_OPAD) || (nxt_blk == B_NONE))
              dr[i] <= (H[i] + A[i]) & mask;   // pass-final digest only
            H[i]  <= (nxt_blk == B_OPAD) ? hinit(alg_q, i[2:0]) : ((H[i] + A[i]) & mask);
          end
          if (nxt_blk == B_NONE) cs <= S_DONE;
          else begin
            blk_type <= nxt_blk;
            cs       <= S_BLK;
          end
        end
        S_DONE: begin
          done <= 1'b1;
          cs   <= S_IDLE;
        end
        default: cs <= S_IDLE;            // unused encodings
      endcase
    end
  end

endmodule
