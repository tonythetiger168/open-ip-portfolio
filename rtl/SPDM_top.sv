// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// SPDM_top v2.0: hardware SPDM responder (DMTF DSP0274 Security Protocol and
// Data Model) for versions 1.2 and 1.4, with a post-quantum identity key
// (ML-DSA, FIPS 204) and, at 1.4, post-quantum secure sessions: ML-KEM
// (FIPS 203) KEY_EXCHANGE, the SPDM key schedule over HMAC-SHA3-384, DSP0277
// secured messages with AES-256-GCM, and PCIe IDE key programming (IDE_KM)
// that drives an IDE engine's key port (PCIe_CXL_IDE km_*).
// ----------------------------------------------------------------------------
// Message formats follow the public DSP0274 / DSP0277 / PCIe IDE_KM layouts
// as found in DMTF libspdm (used only as a reading reference); not claimed to
// be interoperable with a given requester stack.
//
//  - Transport: one request at a time on a byte stream (rq_*, rq_last on
//    the last byte; from a DOE mailbox or an MCTP / SPDM-over-x binding),
//    the response on a byte stream (rs_*, rs_last). rq_sec, valid with the
//    first byte, marks a secured message (a DOE "secured SPDM" object): the
//    request is then a DSP0277 record and the response is one too (rs_sec).
//    A record that names no open session is dropped without a response
//    (rsp_drop). rq_ready is low while a request is answered. Plain requests
//    of more than RQ_MAX = 128 bytes are drained and answered with ERROR
//    InvalidRequest, except a 1.4 KEY_EXCHANGE, whose encapsulation key
//    streams into the ML-KEM engine.
//  - Versions: VERSION offers 1.2 and 1.4; GET_CAPABILITIES picks one.
//    1.2: the asymmetric algorithm is an ExtAsym entry whose 32-bit value is
//    a configuration input (asym_id), since SPDM 1.2 has no ML-DSA code
//    point. 1.4: PQCAsymAlgo (bit 0 ML-DSA-44, 1 -65, 2 -87), the algorithm
//    structure tables answered one for one (AEAD AES-256-GCM, key schedule
//    SPDM, KEM ML-KEM-512 / -768 / -1024 as enabled by kem_en, the largest
//    common one), DIGESTS with the supported slot mask, the RequesterContext
//    of CHALLENGE / GET_MEASUREMENTS echoed before the signature, the
//    "dmtf-spdm-v1.4.*" signing prefix, GET_CERTIFICATE SlotSizeRequested.
//  - Requests: GET_VERSION, GET_CAPABILITIES (CERT_CAP, CHAL_CAP, MEAS_CAP
//    with signature; at 1.4 also ENCRYPT_CAP, MAC_CAP, KEY_EX_CAP),
//    NEGOTIATE_ALGORITHMS (BaseHash SHA3-384, DMTF measurements with
//    SHA3-384), then GET_DIGESTS, GET_CERTIFICATE, CHALLENGE,
//    GET_MEASUREMENTS and (1.4) KEY_EXCHANGE. In a session: FINISH (the
//    handshake), then END_SESSION and VENDOR_DEFINED_REQUEST with the PCI-SIG
//    IDE_KM protocol (QUERY, KEY_PROG, K_SET_GO, K_SET_STOP). Errors:
//    InvalidRequest (0x01), Unspecified (0x05, encapsulation key fails the
//    FIPS 203 modulus check), DecryptError (0x06), UnexpectedRequest (0x04),
//    UnsupportedRequest (0x07, data = request code), SessionLimitExceeded
//    (0x0A), SessionRequired (0x0B, a session request sent plain),
//    ResponseTooLarge (0x0D), VersionMismatch (0x41). An ERROR leaves the
//    connection state and the transcripts unchanged (DecryptError ends the
//    session).
//  - Slot 0 only: the certificate chain (the DSP0274 format) is written by
//    the host into the chain store (st_sel = 0) and has cc_len bytes; slot 0
//    is provisioned when cc_len != 0 and a key pair is present.
//  - Measurements: NM indices; index i + 1 is present when m_en[i]; its value
//    is a 48-byte digest in the measurement store (st_sel = 1, words 12 i ..
//    12 i + 11) with the DMTF value type m_type[8i +: 8]; m_tcb[i] puts it
//    into the TCB measurement summary hash. A block is 55 bytes.
//  - Transcripts (SHA3-384): M1 = VCA || GET_DIGESTS ... CHALLENGE_AUTH up
//    to the signature, L1 = VCA || GET_MEASUREMENTS ... up to the signature
//    (two SPDM_th engines, and a third for the chain and summary hashes);
//    the session transcript VCA || Hash(chain) || KEY_EXCHANGE || ... is a
//    byte sponge with a saved state (SPDM_kc), forked for the signature
//    hash, TH1, the FINISH verify hash and TH2.
//  - Signature: ML-DSA (pure, empty context) of the combined SPDM prefix
//    and context string followed by the transcript hash; the signing
//    randomness, nonces, the ML-KEM m and the RspSessionID come from the
//    random word stream (rn_*, e.g. a TRNG).
//  - KEY_EXCHANGE (1.4): the requester's encapsulation key goes into the
//    ML-KEM engine (and is checked); Encaps gives the ciphertext and the
//    shared secret. KEY_EXCHANGE_RSP carries the ciphertext, the optional
//    measurement summary, the secured message version selection (opaque
//    data format 1, DSP0277 1.0 / 1.1 / 1.2 offered), the signature
//    (context "responder-key_exchange_rsp signing") and ResponderVerifyData.
//    The handshake is encrypted (no HANDSHAKE_IN_THE_CLEAR): FINISH and
//    FINISH_RSP are secured messages with the handshake keys, then the
//    application keys hold until END_SESSION, a DecryptError, GET_VERSION
//    or clr. One session at a time.
//  - Secured messages (DSP0277, PCI DOE binding): SessionID (4) | Length (2)
//    | AES-256-GCM(AppDataLength (2) | message) | MAC (16), IV = salt XOR the
//    64-bit sequence number (little-endian). Messages in a session are at
//    most 128 bytes (larger records fail).
//  - IDE_KM: KEY_PROG / K_SET_GO / K_SET_STOP for port 0 and a stream whose
//    Stream ID is one of ide_sid (4 streams) pulse km_prog / km_go / km_stop
//    with km_dir (1 receive: the IDE_KM RX direction), km_sid (stream
//    index), km_ks, km_sub and km_key (the key bytes as received, byte 0 in
//    km_key[255:248]); QUERY_RESP returns the four words of ide_q.
//  - Key: kg_start runs ML-DSA KeyGen (parameter set pset) from a 32-byte
//    seed (kg_sel = 0 the seed input, 1 the sideload port, e.g. a DICE CDI
//    from Root_of_Trust); the seed is wiped from the engine afterwards. The
//    private key never leaves ML_DSA_top; pk_open streams the public key out
//    (pk_*). clr aborts what is running (after the ML-DSA operation in
//    progress), wipes the private key, the seed, the nonces and the session
//    keys, ends the connection, and drops the rest of a request.
//  Not implemented: PSK sessions, mutual authentication, KEY_UPDATE,
//  HEARTBEAT, more than one session, slots 1-7, chunking, SPDM 1.0 / 1.1 /
//  1.3, RESPOND_IF_READY, opaque data in attestation responses, raw
//  bit-stream measurements, DHE key exchange, attestation inside a session.
// ============================================================================
module SPDM_top #(
  parameter int NM    = 4,              // measurement indices (1..8)
  parameter int CC_AW = 14              // certificate chain store: 2^CC_AW bytes
) (
  input  logic              clk,
  input  logic              rst_n,
  // configuration
  input  logic [7:0]        ct_exp,     // CAPABILITIES CTExponent
  input  logic [31:0]       asym_id,    // 1.2: ExtAsym entry of the ML-DSA key
  input  logic [1:0]        pset,       // KeyGen: 0 ML-DSA-44, 1 -65, 2 -87
  input  logic [2:0]        kem_en,     // ML-KEM-512 / -768 / -1024 offered
  input  logic [CC_AW:0]    cc_len,     // certificate chain bytes (0: slot 0 empty)
  input  logic [NM-1:0]     m_en,       // measurement index i + 1 present
  input  logic [NM-1:0]     m_tcb,      // ... and part of the TCB summary
  input  logic [NM*8-1:0]   m_type,     // DMTF measurement value type of index i + 1
  input  logic [31:0]       ide_sid,    // IDE Stream ID of stream index i in [8i +: 8]
  input  logic [127:0]      ide_q,      // IDE_KM QUERY_RESP register words (word i in [32i +: 32])
  // store write port: certificate chain (st_sel 0) and measurement words (1)
  input  logic              st_we,
  input  logic              st_sel,
  input  logic [CC_AW-3:0]  st_addr,
  input  logic [31:0]       st_data,
  // key commands
  input  logic              kg_start,
  input  logic              kg_sel,     // 0 seed, 1 sideload sl_seed
  input  logic [255:0]      seed,
  input  logic [255:0]      sl_seed,
  input  logic              sl_valid,
  input  logic              pk_open,
  input  logic              clr,
  // public key out
  output logic              pk_valid,
  output logic [31:0]       pk_data,
  output logic              pk_last,
  input  logic              pk_ready,
  // random words (nonces, signing randomness, ML-KEM m, session ID)
  input  logic              rn_valid,
  input  logic [31:0]       rn_data,
  output logic              rn_ready,
  // request in
  input  logic              rq_valid,
  input  logic [7:0]        rq_data,
  input  logic              rq_last,
  input  logic              rq_sec,     // with the first byte: a secured message
  output logic              rq_ready,
  // response out
  output logic              rs_valid,
  output logic [7:0]        rs_data,
  output logic              rs_last,
  output logic              rs_sec,     // the response is a secured message
  input  logic              rs_ready,
  // IDE key port (PCIe_CXL_IDE km_*)
  output logic              km_prog,
  output logic              km_go,
  output logic              km_stop,
  output logic              km_dir,     // 0 transmit, 1 receive
  output logic [1:0]        km_sid,
  output logic              km_ks,
  output logic [1:0]        km_sub,
  output logic [255:0]      km_key,
  // status
  output logic              busy,
  output logic [1:0]        conn,       // 0 none, 1 VERSION, 2 CAPABILITIES, 3 ALGORITHMS
  output logic              v14,        // the connection is SPDM 1.4
  output logic [1:0]        ses,        // session: 0 none, 1 handshake, 2 established
  output logic [31:0]       ses_id,
  output logic              key_ok,
  output logic [1:0]        key_pset,
  output logic              rsp_done,   // a response was sent
  output logic              rsp_err,    // ... and it was an ERROR
  output logic              rsp_drop,   // a secured request for no open session was dropped
  output logic [7:0]        err_code,   // code of the last ERROR sent
  output logic              kg_done,
  output logic              cmd_err     // kg_start / pk_open refused
);
  localparam int RQ_MAX = 128;
  localparam int SW     = $clog2(NM + 1);   // measurement slot index, NM = none
  localparam int NMW    = NM * 12;      // measurement store words
  localparam int CCW    = 1 << (CC_AW - 2);
  localparam int MAW    = $clog2(NMW);   // measurement store word address
  localparam int MIW    = NM > 1 ? $clog2(NM) : 1;   // measurement index
  // the largest response: MEASUREMENTS of all indices, CHALLENGE_AUTH or
  // KEY_EXCHANGE_RSP with ML-KEM-1024 and ML-DSA-87
  localparam int DTS_M  = 8 + 55 * NM + 34 + 4627;
  localparam int DTS_K  = 40 + 1568 + 48 + 2 + 12 + 4627 + 48;
  localparam int DTS    = DTS_M > DTS_K ? DTS_M : DTS_K;
  localparam logic [12:0] DTS13 = 13'(DTS);
  // response kinds
  localparam logic [3:0] R_ERR = 4'd0, R_VER = 4'd1, R_CAP = 4'd2, R_ALG = 4'd3, R_DIG = 4'd4,
                         R_CRT = 4'd5, R_CHAL = 4'd6, R_MEAS = 4'd7, R_KEX = 4'd8, R_FIN = 4'd9,
                         R_END = 4'd10, R_VD = 4'd11;
  // request / response codes
  localparam logic [7:0] C_GVER = 8'h84, C_GCAP = 8'hE1, C_NEG = 8'hE3, C_GDIG = 8'h81,
                         C_GCRT = 8'h82, C_CHAL = 8'h83, C_GMEAS = 8'hE0, C_KEX = 8'hE4,
                         C_FIN = 8'hE5, C_END = 8'hEC, C_VD = 8'hFE;
  localparam logic [7:0] E_INV = 8'h01, E_UNEXP = 8'h04, E_UNSPEC = 8'h05, E_DEC = 8'h06,
                         E_UNSUP = 8'h07, E_LIMIT = 8'h0A, E_SREQ = 8'h0B, E_BIG = 8'h0D, E_VER = 8'h41;
  localparam logic [7:0] V10 = 8'h10, V12 = 8'h12, V14 = 8'h14;
  // ML-DSA buffer word addresses
  localparam logic [12:0] W_PK = 13'h0000, W_SK = 13'h0288, W_SIG = 13'h0750, W_XI = 13'h0BD8,
                          W_RND = 13'h0BE8, W_MSG = 13'h1000;
  // ML-KEM buffer word addresses: EK, C, m, K
  localparam logic [10:0] K_EK = 11'h000, K_C = 11'h4A0, K_M = 11'h7C0, K_K = 11'h7C8;
  localparam logic [11:0] N_WIPE = 12'd2408;   // words 0x288 .. 0xBEF: SK, SIG, XI, KC, RND
  localparam logic [14:0] MP_LEN = 15'd150;    // M' = 0, 0, prefix (100), hash (48)
  // response segments, in response order
  localparam logic [3:0] G_HB = 4'd0, G_D0 = 4'd1, G_CC = 4'd2, G_MB = 4'd3, G_NON = 4'd4,
                         G_CT = 4'd5, G_D1 = 4'd6, G_RC = 4'd8, G_VD = 4'd9;   // 7: opaque data (the default)
  localparam logic [3:0] G_NONE = 4'd15;
  // transcript targets
  localparam int T_M = 0, T_L = 1, T_V = 2, T_K = 3;
  // signed responses
  localparam logic [1:0] SG_CHAL = 2'd0, SG_MEAS = 2'd1, SG_KEX = 2'd2;

  function automatic logic [12:0] sig_len(input logic [1:0] p);
    sig_len = p == 2'd0 ? 13'd2420 : p == 2'd1 ? 13'd3309 : 13'd4627;
  endfunction
  function automatic logic [11:0] pk_words(input logic [1:0] p);
    pk_words = p == 2'd0 ? 12'd328 : p == 2'd1 ? 12'd488 : 12'd648;
  endfunction
  // ML-KEM sizes by the KEM selection (1 -512, 2 -768, 3 -1024)
  function automatic logic [10:0] ek_len(input logic [1:0] s);
    ek_len = s == 2'd1 ? 11'd800 : s == 2'd2 ? 11'd1184 : 11'd1568;
  endfunction
  function automatic logic [10:0] ct_len(input logic [1:0] s);
    ct_len = s == 2'd1 ? 11'd768 : s == 2'd2 ? 11'd1088 : 11'd1568;
  endfunction
  function automatic logic [SW-1:0] popc(input logic [NM-1:0] m);
    popc = '0;
    for (int i = 0; i < NM; i++) popc = popc + SW'(m[i]);
  endfunction
  // lowest set bit of m at or above i (NM when none)
  function automatic logic [SW-1:0] next_set(input logic [NM-1:0] m, input logic [SW-1:0] i);
    next_set = SW'(NM);
    for (int j = NM - 1; j >= 0; j--) if (m[j] && SW'(j) >= i) next_set = SW'(j);
  endfunction
  // the signed message M' = 0, 0 (pure ML-DSA, empty context) || prefix || hash
  function automatic logic [7:0] prefix_byte(input logic v4, input logic [3:0] j);   // byte j of the 16-byte string
    logic [127:0] s;
    s = v4 ? "dmtf-spdm-v1.4.*" : "dmtf-spdm-v1.2.*";
    prefix_byte = s[127 - 8 * j -: 8];
  endfunction
  // the 36-byte context field: zero bytes, then the context string
  function automatic logic [7:0] ctx_byte(input logic [1:0] cm, input logic [5:0] j);  // j < 36
    logic [255:0] sc;
    logic [239:0] sm;
    logic [271:0] sk;
    logic [5:0]   jo;
    sc = "responder-challenge_auth signing";       // 32 bytes behind 4 zero bytes
    sm = "responder-measurements signing";         // 30 bytes behind 6 zero bytes
    sk = "responder-key_exchange_rsp signing";     // 34 bytes behind 2 zero bytes
    ctx_byte = 8'h00;
    case (cm)
      SG_CHAL: begin jo = j - 6'd4; if (j >= 6'd4) ctx_byte = sc[255 - 8 * jo -: 8]; end
      SG_MEAS: begin jo = j - 6'd6; if (j >= 6'd6) ctx_byte = sm[239 - 8 * jo -: 8]; end
      default: begin jo = j - 6'd2; if (j >= 6'd2) ctx_byte = sk[271 - 8 * jo -: 8]; end
    endcase
  endfunction
  function automatic logic [7:0] mp_byte(input logic v4, input logic [1:0] cm, input logic [383:0] h,
                                         input logic [7:0] k);
    if (k < 8'd2)        mp_byte = 8'h00;
    else if (k < 8'd66)  mp_byte = prefix_byte(v4, 4'(k - 8'd2));
    else if (k < 8'd102) mp_byte = ctx_byte(cm, 6'(k - 8'd66));
    else if (k < 8'd150) mp_byte = h[8 * (k - 8'd102) +: 8];
    else                 mp_byte = 8'h00;
  endfunction

  // ---------------- stores ----------------
  logic [31:0] ccm [0:CCW-1];
  logic [31:0] mvm [0:NMW-1];
  logic [3:0]  st_slot;
  logic [3:0]  st_word;
  assign st_slot = 4'(st_addr >> 4);
  assign st_word = st_addr[3:0];
  wire st_mv = (st_addr >> 4) < (CC_AW - 2)'(NM) && st_word < 4'd12;
  always_ff @(posedge clk) begin
    if (st_we && !st_sel) ccm[st_addr] <= st_data;
    if (st_we && st_sel && st_mv) mvm[MAW'(8'(st_slot) * 8'd12 + 8'(st_word))] <= st_data;
  end

  // ---------------- engines ----------------
  logic [1:0]   kemsel;                // the KEM negotiated: 0 none, 1 ML-KEM-512, 2 -768, 3 -1024
  logic [2:0]   th_start, th_wipe, th_fin, th_bv, th_br, th_done;
  logic [7:0]   th_bd;
  logic [383:0] th_dig [0:2];          // 0 M, 1 L, 2 aux
  // session transcript sponge
  logic         kc_start, kc_wipe, kc_bv, kc_br, kc_save, kc_load, kc_fin, kc_done;
  logic [7:0]   kc_bd;
  logic [383:0] kc_dig;
  // key schedule
  logic         ks_go, ks_done;
  /* verilator lint_off UNUSEDSIGNAL */
  logic         ks_busy;               // read by the coverage checker only
  /* verilator lint_on UNUSEDSIGNAL */
  logic [1:0]   ks_op;
  logic [383:0] ks_vd;
  logic [255:0] ks_rqk, ks_rsk, kss;
  logic [95:0]  ks_rqi, ks_rsi;
  // record layer
  logic         rc_seq, rc_wipe, rc_ugo, rc_wgo, rc_iv, rc_il, rc_ir, rc_ov, rc_ol, rc_or, rc_done;
  logic [7:0]   rc_id, rc_od;
  logic [1:0]   rc_res;
`ifdef FORMAL
  // the formal run cuts the engines: their outputs are free values each clock
  // (the control properties do not depend on them; the engines are checked
  // bit-exact in simulation)
  (* anyseq *) logic [2:0]   f_th_br, f_th_done;
  (* anyseq *) logic [383:0] f_th_dig0, f_th_dig1, f_th_dig2, f_kc_dig, f_ks_vd;
  (* anyseq *) logic         f_kc_br, f_kc_done, f_ks_busy, f_ks_done, f_rc_ir, f_rc_ov, f_rc_ol, f_rc_done;
  (* anyseq *) logic [7:0]   f_rc_od;
  (* anyseq *) logic [1:0]   f_rc_res;
  assign th_br = f_th_br;
  assign th_done = f_th_done;
  assign th_dig[0] = f_th_dig0;
  assign th_dig[1] = f_th_dig1;
  assign th_dig[2] = f_th_dig2;
  assign kc_br = f_kc_br;
  assign kc_done = f_kc_done;
  assign kc_dig = f_kc_dig;
  assign ks_busy = f_ks_busy;
  assign ks_done = f_ks_done;
  assign ks_vd = f_ks_vd;
  assign rc_ir = f_rc_ir;
  assign rc_ov = f_rc_ov;
  assign rc_ol = f_rc_ol;
  assign rc_od = f_rc_od;
  assign rc_done = f_rc_done;
  assign rc_res = f_rc_res;
`else
  for (genvar e = 0; e < 3; e++) begin : g_th
    SPDM_th u_th (.clk(clk), .rst_n(rst_n), .start(th_start[e]), .wipe(th_wipe[e]),
                  .b_valid(th_bv[e]), .b_data(th_bd), .b_ready(th_br[e]),
                  .fin(th_fin[e]), .dig(th_dig[e]), .done(th_done[e]));
  end
  SPDM_kc u_kc (.clk(clk), .rst_n(rst_n), .start(kc_start), .wipe(kc_wipe), .b_valid(kc_bv),
                .b_data(kc_bd), .b_ready(kc_br), .save(kc_save), .load(kc_load), .fin(kc_fin),
                .dig(kc_dig), .done(kc_done));
  SPDM_ks u_ks (.clk(clk), .rst_n(rst_n), .go(ks_go), .op(ks_op), .ss(kss), .th(kc_dig),
                .busy(ks_busy), .done(ks_done), .vd(ks_vd), .req_key(ks_rqk), .req_iv(ks_rqi),
                .rsp_key(ks_rsk), .rsp_iv(ks_rsi));
  /* verilator lint_off PINCONNECTEMPTY */
  SPDM_rec u_rec (.clk(clk), .rst_n(rst_n), .ses_on(ses != 2'd0), .sid(ses_id), .rq_key(ks_rqk),
                  .rq_iv(ks_rqi), .rs_key(ks_rsk), .rs_iv(ks_rsi), .seq_rst(rc_seq), .wipe(rc_wipe),
                  .u_go(rc_ugo), .w_go(rc_wgo), .i_valid(rc_iv), .i_data(rc_id), .i_last(rc_il),
                  .i_ready(rc_ir), .o_valid(rc_ov), .o_data(rc_od), .o_last(rc_ol), .o_ready(rc_or),
                  .busy(), .done(rc_done), .res(rc_res));
  /* verilator lint_on PINCONNECTEMPTY */
`endif

  logic        ml_start, ml_done;
  /* verilator lint_off UNUSEDSIGNAL */
  logic        ml_busy, km_busy;        // read by the coverage checker only
  /* verilator lint_on UNUSEDSIGNAL */
  logic        ml_kg;                   // the operation started is KeyGen
  logic        hp_load, hw_valid, hw_ready, hr_en, hr_valid, hr_ready;
  logic [12:0] hp_addr;
  logic [31:0] hw_data, hr_data;
  // ML-KEM host port (Encaps only)
  logic        ek_start, ek_done;
  logic        kp_load, kw_valid, kw_ready, kr_en, kr_valid, kr_ready;
  logic [10:0] kp_addr;
  logic [31:0] kw_data, kr_data;
  // KeyGen in S_KGW, Sign otherwise; err (reserved op / pset / mlen), fail
  // (Verify) and tries are never used
`ifdef FORMAL
  (* anyseq *) logic        f_ml_busy, f_ml_done, f_hw_ready, f_hr_valid, f_km_busy, f_ek_done, f_kw_ready, f_kr_valid;
  (* anyseq *) logic [31:0] f_hr_data, f_kr_data;
  assign ml_busy = f_ml_busy;
  assign ml_done = f_ml_done;
  assign hw_ready = f_hw_ready;
  assign hr_valid = f_hr_valid;
  assign hr_data = f_hr_data;
  assign km_busy = f_km_busy;
  assign ek_done = f_ek_done;
  assign kw_ready = f_kw_ready;
  assign kr_valid = f_kr_valid;
  assign kr_data = f_kr_data;
`else
  /* verilator lint_off PINCONNECTEMPTY */
  ML_DSA_top u_mldsa (.clk(clk), .rst_n(rst_n), .start(ml_start), .op({1'b0, !ml_kg}), .pset(key_pset),
                      .ext_mu(1'b0), .mlen(MP_LEN), .busy(ml_busy), .done(ml_done), .err(),
                      .fail(), .tries(), .hp_load(hp_load), .hp_addr(hp_addr),
                      .hw_valid(hw_valid), .hw_data(hw_data), .hw_ready(hw_ready), .hr_en(hr_en),
                      .hr_valid(hr_valid), .hr_data(hr_data), .hr_ready(hr_ready));
  ML_KEM_top u_mlkem (.clk(clk), .rst_n(rst_n), .start(ek_start), .op(2'd1), .pset(kemsel - 2'd1),
                      .busy(km_busy), .done(ek_done), .err(), .hp_load(kp_load), .hp_addr(kp_addr),
                      .hw_valid(kw_valid), .hw_data(kw_data), .hw_ready(kw_ready), .hr_en(kr_en),
                      .hr_valid(kr_valid), .hr_data(kr_data), .hr_ready(kr_ready));
  /* verilator lint_on PINCONNECTEMPTY */
`endif

  // ---------------- state ----------------
  typedef enum logic [4:0] {S_IDLE, S_RX, S_SRX, S_PRS, S_DEC, S_AX, S_RN, S_FRQ, S_KQ, S_KEM, S_OUT,
                            S_WO, S_FIN, S_MW, S_SG, S_SIGO, S_TH, S_FV, S_RPL, S_KG, S_KGW, S_KGZ,
                            S_PK, S_CLR} st_t;
  st_t          st;
  logic [2:0]   ph;                    // sub-step
  logic [7:0]   rqb [0:RQ_MAX-1];
  logic [7:0]   rq_n;                  // bytes in rqb (saturates at 255)
  logic [10:0]  rq_t;                  // bytes received (saturates at 2047)
  logic         rq_ovf, drain;
  logic         kst;                   // KEY_EXCHANGE whose encapsulation key streams into ML-KEM
  logic [23:0]  ekw;                   // encapsulation key bytes of the current word
  logic         ek_bad;                // a coefficient is not below q
  logic [15:0]  ekc;                   // the first two bytes of a 3-byte group
  logic [1:0]   ek3;                   // byte within the group
  logic         ins;                   // the request came in a secured message
  logic         dfail;                 // ... which failed: answer DecryptError
  logic         kill_after;            // end the session after this response
  logic [7:0]   vca [0:255];
  logic [7:0]   vca_n;                 // VCA is at most 242 bytes
  logic [3:0]   rt;                    // response kind
  logic [9:0]   seg_en;
  logic [3:0]   seg;
  logic [15:0]  k;                     // byte of the segment / words written
  logic [CC_AW-1:0] cc_off;
  logic [CC_AW:0]   cc_cnt;
  logic         crt_ssz;               // CERTIFICATE: SlotSizeRequested
  logic [NM-1:0] mb_mask, ms_mask;
  logic [SW-1:0] mb_slot;
  logic [5:0]   mb_j;
  logic [3:0]   tgt;                   // transcripts fed: M, L, VCA, session
  logic         sgn;                   // signed response
  logic [1:0]   sg_cm;                 // its context
  logic         need_ms, need_rn, ax_ms;
  logic         is_err;
  logic [7:0]   e_code, e_ver;
  logic [255:0] nonce;
  logic [15:0]  rsp_id;
  logic [383:0] cc_dig;
  logic         hash_ok, asym_ok, meas_ok;
  logic [12:0]  dts;                   // min(requester DataTransferSize, DTS)
  logic         clr_p;
  logic [255:0] kseed;
  // 1.4 negotiation
  logic [2:0]   rflg;                  // requester ENCRYPT_CAP, MAC_CAP, KEY_EX_CAP
  logic         fmt1, aead_ok, ksch_ok;
  logic [2:0]   tab_n;                 // algorithm structure tables answered
  logic [2:0]   tab_t [0:5];
  logic [1:0]   sm_v;                  // secured message version: 0 1.0, 1 1.1, 2 1.2
  // request walkers (S_PRS): 1.4 algorithm tables, KEY_EXCHANGE opaque data
  logic [11:0]  pa_p;
  logic [2:0]   pa_i;
  logic [2:0]   pa_prev;
  logic [8:0]   pa_ext;
  logic         pa_bad, pa_end;
  logic         pa_aead, pa_ks;
  logic [2:0]   pa_kem;
  logic [6:0]   op_p, op_vp;          // inside the opaque data held (at most 86 bytes)
  logic [5:0]   op_i, op_vn;          // element / version index (at most 21 elements, 41 versions fit)
  logic [1:0]   op_st;                 // 0 elements, 1 versions, 2 done
  logic         op_bad;
  logic [1:0]   op_best;               // 0 none, 1 1.0, 2 1.1, 3 1.2

  // ---------------- request decode ----------------
  wire [7:0]  q_ver = rqb[0];
  wire [7:0]  q_code = rqb[1];
  wire [7:0]  q_p1 = rqb[2];
  wire [7:0]  q_p2 = rqb[3];
  wire        slot_ok = cc_len != '0 && key_ok;
  wire        cr_ok = conn == 2'd3 && hash_ok && asym_ok;
  wire [7:0]  hv = v14 ? V14 : V12;    // the negotiated version
  wire        kex_ok = kemsel != 2'd0 && aead_ok && ksch_ok && fmt1 && &rflg;
  wire [10:0] ekn = ek_len(kemsel);
  wire [10:0] ctn = ct_len(kemsel);
  // the KEY_EXCHANGE stream condition (from the first two bytes)
  wire        kst_c = rqb[0] == V14 && rqb[1] == C_KEX && conn == 2'd3 && v14 && kemsel != 2'd0;
  // GET_CAPABILITIES
  wire [31:0] q_dts = {rqb[15], rqb[14], rqb[13], rqb[12]};
  wire [31:0] q_msz = {rqb[19], rqb[18], rqb[17], rqb[16]};
  // NEGOTIATE_ALGORITHMS
  wire [15:0] q_alen = {rqb[5], rqb[4]};
  wire [7:0]  q_na = rqb[28], q_ne = rqb[29];
  wire [8:0]  q_nae = 9'(q_na) + 9'(q_ne);
  logic       q_asym;
  always_comb begin
    q_asym = 1'b0;
    for (int i = 0; i < 20; i++)
      if (8'(i) < q_na && {rqb[35 + 4 * i], rqb[34 + 4 * i], rqb[33 + 4 * i], rqb[32 + 4 * i]} == asym_id) q_asym = 1'b1;
  end
  // GET_CERTIFICATE
  wire [15:0] q_off = {rqb[5], rqb[4]};
  wire [15:0] q_len = {rqb[7], rqb[6]};
  // bytes after the offset, and the portion sent (clipped to the request and to DataTransferSize)
  function automatic logic [12:0] c_por(input logic [CC_AW:0] av, input logic [15:0] ln, input logic [12:0] d);
    logic [CC_AW:0] p;
    p = 17'(ln) < 17'(av) ? (CC_AW + 1)'(ln) : av;
    c_por = 17'(p) < 17'(d - 13'd8) ? 13'(p) : d - 13'd8;
  endfunction
  wire [CC_AW:0] c_av = cc_len - (CC_AW + 1)'(q_off);
  wire [12:0]    c_pn = c_por(c_av, q_len, dts);   // below DTS
  // GET_MEASUREMENTS
  wire        q_sig = q_p1[0];
  wire [NM-1:0] q_mask = q_p2 == 8'hFF ? m_en : q_p2 == 8'h00 ? '0 : NM'(1) << (q_p2 - 8'd1);
  wire        q_idx_ok = q_p2 == 8'hFF || q_p2 == 8'h00 || (q_p2 <= 8'(NM) && m_en[MIW'(q_p2 - 8'd1)]);
  wire [SW-1:0] q_nb = popc(q_mask);
  // KEY_EXCHANGE: OpaqueDataLength behind the encapsulation key (at rqb[40])
  wire [15:0] q_on = {rqb[41], rqb[40]};
  wire [12:0] kx_len = 13'd40 + 13'(ctn) + (q_p1 != 8'h00 ? 13'd48 : 13'd0) + 13'd14 + sig_len(key_pset) + 13'd48;
  wire        sreq = q_code == C_KEX || q_code == C_FIN || q_code == C_END || q_code == C_VD;
  wire        known = q_code == C_GCAP || q_code == C_NEG || q_code == C_GDIG || q_code == C_GCRT ||
                      q_code == C_CHAL || q_code == C_GMEAS || sreq;

  // the decision for a plain request: error code (0: none)
  logic [7:0] d_err;
  always_comb begin
    d_err = 8'h00;
    if (rq_ovf || rq_n < 8'd4) d_err = E_INV;
    else if (q_code == C_GVER) d_err = q_ver != V10 ? E_VER : rq_n != 8'd4 ? E_INV : 8'h00;
    else if (!known) d_err = E_UNSUP;
    else if (conn == 2'd0) d_err = E_UNEXP;
    else if (conn == 2'd1 ? q_ver != V12 && q_ver != V14 : q_ver != hv) d_err = E_VER;
    else if (sreq && q_ver == V12) d_err = E_UNSUP;
    else begin
      case (q_code)
        C_GCAP: d_err = conn != 2'd1 ? E_UNEXP :
                        rq_n != 8'd20 || q_dts < 32'd42 || q_msz < q_dts ||
                        (q_ver == V14 && q_msz != q_dts && !rqb[10][1]) ? E_INV : 8'h00;
        C_NEG:  d_err = conn != 2'd2 ? E_UNEXP : rq_n < 8'd32 ? E_INV :
                        q_ver == V12 ? (16'(rq_n) != q_alen || q_nae > 9'd20 ||
                                        q_alen < 16'd32 + 16'd4 * 16'(q_nae) ? E_INV : 8'h00) :
                        pa_bad ? E_INV : 8'h00;
        C_FIN, C_END, C_VD: d_err = conn != 2'd3 ? E_UNEXP : E_SREQ;
        default: if (!cr_ok) d_err = E_UNEXP;
          else case (q_code)
            C_GDIG: d_err = rq_n != 8'd4 ? E_INV : slot_ok && dts < 13'd52 ? E_BIG : 8'h00;
            C_GCRT: d_err = rq_n != 8'd8 || (v14 ? q_p1 != 8'h00 : q_p1[3:0] != 4'd0) || !slot_ok ||
                            17'(q_off) >= 17'(cc_len) ? E_INV : 8'h00;
            C_CHAL: d_err = rq_n != (v14 ? 8'd44 : 8'd36) || q_p1 != 8'h00 || !slot_ok ||
                            !(q_p2 == 8'h00 || q_p2 == 8'h01 || q_p2 == 8'hFF) ? E_INV :
                            (v14 ? 13'd94 : 13'd86) + (q_p2 != 8'h00 ? 13'd48 : 13'd0) + sig_len(key_pset) > dts ? E_BIG : 8'h00;
            C_GMEAS: d_err = !meas_ok ? E_UNSUP :
                            rq_n != (q_sig ? 8'd37 : 8'd4) + (v14 ? 8'd8 : 8'd0) || !q_idx_ok ||
                            (q_sig && (rqb[36] != 8'h00 || !slot_ok)) ? E_INV :
                            (v14 ? 13'd50 : 13'd42) + 13'd55 * 13'(q_nb) + (q_sig ? sig_len(key_pset) : 13'd0) > dts ? E_BIG : 8'h00;
            default: d_err = !kex_ok ? E_UNSUP : ses != 2'd0 ? E_LIMIT :     // KEY_EXCHANGE
                            !kst || rq_t < 11'd42 + ekn ? E_INV :
                            17'(rq_t) != 17'd42 + 17'(ekn) + 17'(q_on) ||
                            !(q_p1 == 8'h00 || q_p1 == 8'h01 || q_p1 == 8'hFF) || q_p2 != 8'h00 || !slot_ok ||
                            (q_p1 != 8'h00 && !meas_ok) || op_bad ? E_INV :
                            kx_len > dts ? E_BIG : ek_bad ? E_UNSPEC : 8'h00;
          endcase
      endcase
    end
  end

  // ---------------- requests in a session ----------------
  // vendor defined: PCI-SIG IDE_KM
  wire [7:0]  v_oid = rqb[12];
  wire [7:0]  v_sid = rqb[15], v_kss = rqb[17], v_port = rqb[18];
  logic [2:0] v_st;                    // stream index of v_sid (4: none)
  always_comb begin
    v_st = 3'd4;
    for (int i = 3; i >= 0; i--) if (ide_sid[8 * i +: 8] == v_sid) v_st = 3'(i);
  end
  wire        v_ok = v_st != 3'd4 && v_kss[6:4] <= 3'd2 && (v_kss & 8'h8C) == 8'h00;
  wire [1:0]  v_status = v_port != 8'h00 ? 2'd2 : !v_ok ? 2'd3 : 2'd0;   // KP_ACK status
  wire        v_bad = rq_n < 8'd11 || {rqb[5], rqb[4]} != 16'd3 || rqb[6] != 8'd2 ||
                      {rqb[8], rqb[7]} != 16'd1 || {rqb[10], rqb[9]} != 16'(rq_n) - 16'd11 || q_p1[7] ||
                      rq_n < 8'd13 || rqb[11] != 8'h00 ||
                      !(v_oid == 8'h00 && rq_n == 8'd15 && rqb[14] == 8'h00 ||
                        v_oid == 8'h02 && rq_n == 8'd59 ||
                        (v_oid == 8'h04 || v_oid == 8'h05) && rq_n == 8'd19);
  wire [15:0] f_on = {rqb[5], rqb[4]};
  logic [7:0] d_serr;
  always_comb begin
    d_serr = 8'h00;
    if (rq_n < 8'd4) d_serr = E_INV;
    else if (q_ver != V14) d_serr = E_VER;
    else if (ses == 2'd1) d_serr = q_code != C_FIN ? E_UNEXP :
                                   rq_n < 8'd6 || q_p1 != 8'h00 || q_p2 != 8'h00 ||
                                   17'(rq_n) != 17'd54 + 17'(f_on) ? E_INV : 8'h00;
    else case (q_code)
      C_END:        d_serr = rq_n != 8'd4 ? E_INV : 8'h00;
      C_VD:         d_serr = v_bad ? E_INV : 8'h00;
      C_KEX, C_FIN: d_serr = E_UNEXP;
      default:      d_serr = E_UNSUP;
    endcase
  end

  // ---------------- request walkers ----------------
  // The walkers read rqb at a 7-bit index directly (no function: a function
  // that reads rqb inside a continuous assignment is not re-evaluated by every
  // simulator when rqb changes). A position past the request wraps; every such
  // byte is ignored, as the bound checks (pa_sbad, op_ef, op_ln >= 3 in op_m)
  // fail first.
  // 1.4 NEGOTIATE_ALGORITHMS: one algorithm structure table per clock
  // (pa_p is at most 32 + 4 * 510 + 4 * 15: 12 bits)
  wire [7:0]  pa_t = rqb[pa_p[6:0]], pa_c = rqb[7'(pa_p + 12'd1)];
  /* verilator lint_off UNUSEDSIGNAL */
  wire [7:0]  pa_sb = rqb[7'(pa_p + 12'd2)];
  /* verilator lint_on UNUSEDSIGNAL */
  wire [2:0]  pa_sup = pa_sb[2:0];      // the selections used are in the low bits
  wire [11:0] pa_np = pa_p + 12'd4 + {6'd0, pa_c[3:0], 2'b00};
  wire        pa_sbad = pa_p + 12'd4 > 12'(rq_n) || pa_t < 8'd2 || pa_t > 8'd7 ||
                        (pa_i != 3'd0 && pa_t[2:0] <= pa_prev) || pa_c[7:4] != 4'd2 || pa_np > 12'(rq_n);
  // KEY_EXCHANGE opaque data (format 1) at rqb[42]: one element, then one version, per clock
  wire [7:0]  op_l = rq_n > 8'd42 ? rq_n - 8'd42 : 8'd0;   // opaque bytes held
  wire [7:0]  op_n = rqb[42];          // TotalElements
  // (positions: op_q2 / op_dp at most 127 + 4 + 255: 9 bits; op_de adds a 16-bit length)
  wire [7:0]  op_id = rqb[7'(op_p + 7'd42)];
  wire [7:0]  op_vl = rqb[7'(op_p + 7'd43)];
  wire [8:0]  op_q2 = 9'(op_p) + 9'd2 + 9'(op_vl);
  wire [15:0] op_ln = {rqb[7'(op_q2 + 9'd43)], rqb[7'(op_q2 + 9'd42)]};
  wire [8:0]  op_dp = op_q2 + 9'd2;
  wire [16:0] op_de = 17'(op_dp) + 17'(op_ln);
  wire        op_ef = 8'(op_p) + 8'd4 > op_l || 10'(op_q2) + 10'd2 > 10'(op_l) || op_de > 17'(op_l);
  wire [7:0]  op_d0 = rqb[7'(op_dp + 9'd42)], op_d1 = rqb[7'(op_dp + 9'd43)], op_d2 = rqb[7'(op_dp + 9'd44)];
  wire        op_m = op_id == 8'h00 && op_vl == 8'h00 && op_ln >= 16'd3 && op_d0 == 8'h01 &&
                     op_d1 == 8'h01 && op_ln == 16'd3 + {7'd0, op_d2, 1'b0};
  // the next element (taken only when this one fits: op_de <= op_l)
  /* verilator lint_off UNUSEDSIGNAL */
  wire [16:0] op_np = op_de + {15'd0, 2'd0 - op_vl[1:0] - op_ln[1:0]};
  /* verilator lint_on UNUSEDSIGNAL */
  wire [6:0]  op_vx = op_vp + {op_i, 1'b0};   // inside the element, which fits
  wire [15:0] op_v = {rqb[7'(op_vx + 7'd43)], rqb[7'(op_vx + 7'd42)]};
  wire [1:0]  op_vc = op_v == 16'h1200 ? 2'd3 : op_v == 16'h1100 ? 2'd2 : op_v == 16'h1000 ? 2'd1 : 2'd0;

  // ---------------- response byte generator ----------------
  wire [CC_AW-1:0] cc_a = cc_off + CC_AW'(k);
  wire [31:0] cc_w = ccm[cc_a[CC_AW-1:2]];
  wire [5:0]  mj7 = mb_j - 6'd7;
  wire [31:0] mv_w = mvm[MAW'(8'(mb_slot) * 8'd12 + 8'(mj7[5:2]))];
  logic [7:0] mb_byte;
  always_comb
    case (mb_j)
      6'd0:    mb_byte = 8'(mb_slot) + 8'd1;
      6'd1:    mb_byte = 8'h01;
      6'd2:    mb_byte = 8'd51;
      6'd3:    mb_byte = 8'h00;
      6'd4:    mb_byte = m_type[8 * mb_slot +: 8];
      6'd5:    mb_byte = 8'd48;
      6'd6:    mb_byte = 8'h00;
      default: mb_byte = mv_w[8 * mj7[1:0] +: 8];
    endcase
  // the selection answered for a 1.4 algorithm structure table of type t
  wire [2:0]  kem_code = kemsel == 2'd3 ? 3'd4 : kemsel == 2'd2 ? 3'd2 : {2'd0, kemsel[0]};
  function automatic logic [7:0] tab_sel(input logic [2:0] t, input logic a, input logic s, input logic [2:0] kc);
    tab_sel = t == 3'd3 ? {6'd0, a, 1'b0} : t == 3'd5 ? {7'd0, s} : t == 3'd7 ? {5'd0, kc} : 8'h00;
  endfunction
  wire [4:0]  ta_k = 5'(k[6:0] - 7'd36);
  wire [2:0]  ta_t = tab_t[ta_k[4:2]];
  // the response header, formed from the request (still in rqb) and the state
  logic [7:0]  hb;
  logic [5:0]  hb_n;                   // header bytes (at most 36 + 4 * 6)
  wire  [CC_AW:0] c_rem = crt_ssz ? cc_len : c_av - cc_cnt;
  wire  [12:0] mlen = 13'd55 * 13'(popc(mb_mask));
  always_comb begin
    case (rt)
      R_ERR, R_DIG, R_CHAL, R_END: hb_n = 6'd4;
      R_VER:  hb_n = 6'd10;
      R_CAP:  hb_n = 6'd20;
      R_ALG:  hb_n = v14 ? 6'd36 + {1'd0, tab_n, 2'b00} : asym_ok ? 6'd40 : 6'd36;
      R_FIN:  hb_n = 6'd6;
      R_VD:   hb_n = v_oid == 8'h00 ? 6'd35 : 6'd19;   // the IDE_KM response object: 23 or 7 bytes
      default: hb_n = 6'd8;             // CERTIFICATE, MEASUREMENTS, KEY_EXCHANGE_RSP
    endcase
    hb = 8'h00;
    if (k[6:0] == 7'd0) hb = rt == R_ERR ? e_ver : rt == R_VER ? V10 : hv;
    else if (k[6:0] == 7'd1) hb = rt == R_ERR ? 8'h7F : q_code & 8'h7F;
    else case (rt)
      R_ERR: case (k[1:0])
        2'd2: hb = e_code;
        default: hb = e_code == E_UNSUP ? q_code : 8'h00;
      endcase
      R_VER: case (k[3:0])
        4'd5: hb = 8'd2;
        4'd7: hb = V12;
        4'd9: hb = V14;
        default: ;
      endcase
      R_CAP: case (k[4:0])
        5'd5: hb = ct_exp;
        5'd8: hb = v14 ? 8'hD6 : 8'h16;
        5'd9: hb = v14 ? 8'h02 : 8'h00;
        5'd12, 5'd16: hb = DTS13[7:0];
        5'd13, 5'd17: hb = 8'(DTS13 >> 8);
        default: ;
      endcase
      R_ALG: if (v14) begin
        if (k[6:0] >= 7'd36) case (ta_k[1:0])
          2'd0: hb = {5'd0, ta_t};
          2'd1: hb = 8'h20;
          2'd2: hb = tab_sel(ta_t, aead_ok, ksch_ok, kem_code);
          default: ;
        endcase
        else case (k[5:0])
          6'd2:  hb = {5'd0, tab_n};
          6'd4:  hb = 8'd36 + {3'd0, tab_n, 2'b00};
          6'd6:  hb = {7'd0, meas_ok};
          6'd7:  hb = {6'd0, fmt1, 1'b0};
          6'd8:  hb = meas_ok ? 8'h20 : 8'h00;
          6'd16: hb = hash_ok ? 8'h10 : 8'h00;
          6'd20: hb = asym_ok ? 8'd1 << key_pset : 8'h00;
          default: ;
        endcase
      end else case (k[5:0])
        6'd4:  hb = asym_ok ? 8'd40 : 8'd36;
        6'd6:  hb = {7'd0, meas_ok};
        6'd8:  hb = meas_ok ? 8'h20 : 8'h00;
        6'd16: hb = hash_ok ? 8'h10 : 8'h00;
        6'd32: hb = {7'd0, asym_ok};
        6'd36: hb = asym_id[7:0];
        6'd37: hb = asym_id[15:8];
        6'd38: hb = asym_id[23:16];
        6'd39: hb = asym_id[31:24];
        default: ;
      endcase
      R_DIG:  hb = k[1:0] == 2'd2 ? {7'd0, v14} : {7'd0, slot_ok};
      R_CRT:  case (k[2:0])
        3'd4: hb = 8'(cc_cnt);
        3'd5: hb = 8'(cc_cnt >> 8);
        3'd6: hb = 8'(c_rem);
        3'd7: hb = 8'(c_rem >> 8);
        default: ;
      endcase
      R_CHAL: hb = k[1:0] == 2'd3 ? 8'h01 : 8'h00;
      R_MEAS: case (k[2:0])
        3'd2: hb = q_p2 == 8'h00 ? 8'(popc(m_en)) : 8'h00;
        3'd4: hb = 8'(popc(mb_mask));
        3'd5: hb = mlen[7:0];
        3'd6: hb = 8'(mlen >> 8);
        default: ;
      endcase
      R_KEX:  case (k[2:0])
        3'd4: hb = rsp_id[7:0];
        3'd5: hb = rsp_id[15:8];
        default: ;
      endcase
      R_VD:   case (k[5:0])
        6'd4:  hb = 8'd3;                // StandardID PCI-SIG
        6'd6:  hb = 8'd2;                // vendor ID length
        6'd7:  hb = 8'h01;               // PCI-SIG vendor ID
        6'd9:  hb = v_oid == 8'h00 ? 8'd24 : 8'd8;   // payload: protocol ID, object
        6'd12: hb = v_oid == 8'h00 ? 8'h01 : v_oid == 8'h02 ? 8'h03 : 8'h06;
        6'd13: hb = v_oid == 8'h00 ? 8'h01 : 8'h00;
        6'd15: hb = v_oid == 8'h00 ? 8'h00 : v_sid;
        6'd16: hb = v_oid == 8'h02 ? {6'd0, v_status} : 8'h00;
        6'd17: hb = v_oid == 8'h00 ? 8'h00 : v_kss;
        6'd18: hb = v_oid == 8'h00 ? 8'h00 : v_port;
        default: if (k[5:0] >= 6'd19) hb = ide_q[8 * (k[5:0] - 6'd19) +: 8];
      endcase
      default: ;                        // FINISH_RSP, END_SESSION_ACK
    endcase
  end
  // KEY_EXCHANGE_RSP opaque data: length 12, the secured message version selection
  logic [4:0] kx_opq;
  always_comb
    case (k[3:0])
      4'd0:  kx_opq = 5'd12;
      4'd2:  kx_opq = 5'd1;              // total elements
      4'd8:  kx_opq = 5'd4;              // element length
      4'd10: kx_opq = 5'd1;              // SMDataVersion
      4'd13: kx_opq = 5'h10 + {3'd0, sm_v};
      default: kx_opq = 5'h00;
    endcase
  logic [7:0] g_byte;
  logic [CC_AW:0] g_len;
  always_comb begin
    g_byte = 8'h00;
    g_len = (CC_AW + 1)'(2);
    case (seg)
      G_HB:  begin g_byte = hb;                         g_len = (CC_AW + 1)'(hb_n); end
      G_D0:  begin g_byte = cc_dig[8 * k[5:0] +: 8];    g_len = (CC_AW + 1)'(48); end
      G_CC:  begin g_byte = cc_w[8 * cc_a[1:0] +: 8];   g_len = cc_cnt; end
      G_MB:  begin g_byte = mb_byte;                    g_len = (CC_AW + 1)'(mlen); end
      G_NON: begin g_byte = nonce[8 * k[4:0] +: 8];     g_len = (CC_AW + 1)'(32); end
      G_CT:  begin g_byte = kr_data[8 * k[1:0] +: 8];   g_len = (CC_AW + 1)'(ctn); end
      G_D1:  begin g_byte = th_dig[2][8 * k[5:0] +: 8]; g_len = (CC_AW + 1)'(48); end
      G_RC:  begin g_byte = rqb[7'(rq_n - 8'd8 + 8'(k[2:0]))]; g_len = (CC_AW + 1)'(8); end
      G_VD:  begin g_byte = ks_vd[8 * k[5:0] +: 8];     g_len = (CC_AW + 1)'(48); end
      default: if (rt == R_KEX) begin g_byte = {3'd0, kx_opq}; g_len = (CC_AW + 1)'(14); end   // G_OPQ
    endcase
  end
  // the next enabled segment after s (G_NONE: none)
  function automatic logic [3:0] next_seg(input logic [9:0] en, input logic [3:0] s);
    next_seg = G_NONE;
    for (int i = 9; i >= 0; i--) if (en[i] && 4'(i) > s) next_seg = 4'(i);
  endfunction
  wire        g_end = k[CC_AW:0] == g_len - (CC_AW + 1)'(1);
  wire [3:0]  seg_nx = next_seg(seg_en, seg);

  // ---------------- handshakes ----------------
  wire        tg_rdy = (!tgt[T_M] || th_br[0]) && (!tgt[T_L] || th_br[1]) && (!tgt[T_K] || kc_br);
  wire [12:0] slen = sig_len(key_pset);
  wire        cmd_p = clr_p || clr || kg_start || pk_open;
  // a new request starts (S_IDLE): plain, or a secured message for the record layer
  wire        rq_new = st == S_IDLE && !cmd_p && rq_valid && !drain;
  assign rc_ugo = rq_new && rq_sec;
  assign rq_ready = st == S_RX || (st == S_SRX && rc_ir) || (st == S_IDLE && (drain || !cmd_p && !rq_sec));
  // the response generator, to the response port (plain) or to the record layer (in a session)
  wire        g_v = st == S_OUT && tg_rdy && (seg != G_CT || kr_valid);
  wire        g_go = g_v && (ins ? rc_ir : rs_ready);
  wire        g_last = g_end && seg_nx == G_NONE && !sgn;
  assign rs_valid = (st == S_OUT && !ins && g_v) || (st == S_SIGO && ph[0] && hr_valid && (!tgt[T_K] || kc_br)) ||
                    (st == S_WO && rc_ov);
  assign rs_data  = st == S_WO ? rc_od : st == S_SIGO ? hr_data[8 * k[1:0] +: 8] : g_byte;
  assign rs_last  = st == S_WO ? rc_ol : st == S_SIGO ? k[12:0] == slen - 13'd1 && sg_cm != SG_KEX : g_last;
  assign rs_sec   = st == S_WO;
  wire        rs_go = rs_valid && rs_ready;
  assign rc_iv = st == S_SRX ? rq_valid : st == S_OUT && ins && g_v;
  assign rc_id = st == S_SRX ? rq_data : g_byte;
  assign rc_il = st == S_SRX ? rq_last : g_last;
  assign rc_or = st == S_SRX || (st == S_WO && rs_ready);
  wire        ax_go = st == S_AX && ph[0] && k < 16'hFFFE && th_br[2];
  wire        frq_go = st == S_FRQ && tg_rdy;
  wire        rpl_go = st == S_RPL && ph[0] && k[7:0] != vca_n && th_br[{1'b0, sg_cm[0]}];
  assign th_bd = st == S_FRQ ? rqb[k[6:0]] : st == S_RPL ? vca[k[7:0]] : g_byte;
  assign th_bv[0] = (g_go || frq_go) && tgt[T_M] || rpl_go && sg_cm == SG_CHAL;
  assign th_bv[1] = (g_go || frq_go) && tgt[T_L] || rpl_go && sg_cm == SG_MEAS;
  assign th_bv[2] = ax_go;
  // session transcript: the KEY_EXCHANGE request (S_KQ), FINISH (S_FV), and the responses
  logic [2:0] kq;                       // S_KQ part: VCA, Hash(chain), request head, key, request tail
  logic [7:0] kq_b;
  logic [10:0] kq_len;
  always_comb begin
    kq_b = 8'h00;
    case (kq)
      3'd0: begin kq_b = vca[k[7:0]];             kq_len = 11'(vca_n); end
      3'd1: begin kq_b = cc_dig[8 * k[5:0] +: 8]; kq_len = 11'd48; end
      3'd2: begin kq_b = rqb[k[6:0]];             kq_len = 11'd40; end
      3'd3: begin kq_b = kr_data[8 * k[1:0] +: 8]; kq_len = ekn; end
      default: begin kq_b = rqb[7'(8'd40 + k[7:0])]; kq_len = 11'(rq_n - 8'd40); end
    endcase
  end
  wire        kq_go = st == S_KQ && ph != 3'd0 && !(kq == 3'd3 && ph == 3'd1) && kc_br;
  wire [7:0]  fv_n = rq_n - 8'd48;      // FINISH bytes before RequesterVerifyData
  wire        fv_go = st == S_FV && (ph == 3'd0 && k[7:0] != fv_n || ph == 3'd5 && k[7:0] != 8'd48) && kc_br;
  assign kc_bv = g_go && tgt[T_K] || st == S_SIGO && rs_go && tgt[T_K] || kq_go || fv_go;
  assign kc_bd = st == S_KQ ? kq_b : st == S_FV ? rqb[7'(ph == 3'd5 ? fv_n + k[7:0] : k[7:0])] :
                 st == S_SIGO ? hr_data[8 * k[1:0] +: 8] : g_byte;
  wire        vd_ok = ks_vd == {rqb[7'(fv_n + 8'd47)], rqb[7'(fv_n + 8'd46)], rqb[7'(fv_n + 8'd45)], rqb[7'(fv_n + 8'd44)],
                                rqb[7'(fv_n + 8'd43)], rqb[7'(fv_n + 8'd42)], rqb[7'(fv_n + 8'd41)], rqb[7'(fv_n + 8'd40)],
                                rqb[7'(fv_n + 8'd39)], rqb[7'(fv_n + 8'd38)], rqb[7'(fv_n + 8'd37)], rqb[7'(fv_n + 8'd36)],
                                rqb[7'(fv_n + 8'd35)], rqb[7'(fv_n + 8'd34)], rqb[7'(fv_n + 8'd33)], rqb[7'(fv_n + 8'd32)],
                                rqb[7'(fv_n + 8'd31)], rqb[7'(fv_n + 8'd30)], rqb[7'(fv_n + 8'd29)], rqb[7'(fv_n + 8'd28)],
                                rqb[7'(fv_n + 8'd27)], rqb[7'(fv_n + 8'd26)], rqb[7'(fv_n + 8'd25)], rqb[7'(fv_n + 8'd24)],
                                rqb[7'(fv_n + 8'd23)], rqb[7'(fv_n + 8'd22)], rqb[7'(fv_n + 8'd21)], rqb[7'(fv_n + 8'd20)],
                                rqb[7'(fv_n + 8'd19)], rqb[7'(fv_n + 8'd18)], rqb[7'(fv_n + 8'd17)], rqb[7'(fv_n + 8'd16)],
                                rqb[7'(fv_n + 8'd15)], rqb[7'(fv_n + 8'd14)], rqb[7'(fv_n + 8'd13)], rqb[7'(fv_n + 8'd12)],
                                rqb[7'(fv_n + 8'd11)], rqb[7'(fv_n + 8'd10)], rqb[7'(fv_n + 8'd9)],  rqb[7'(fv_n + 8'd8)],
                                rqb[7'(fv_n + 8'd7)],  rqb[7'(fv_n + 8'd6)],  rqb[7'(fv_n + 8'd5)],  rqb[7'(fv_n + 8'd4)],
                                rqb[7'(fv_n + 8'd3)],  rqb[7'(fv_n + 8'd2)],  rqb[7'(fv_n + 8'd1)],  rqb[7'(fv_n)]};
  assign pk_valid = st == S_PK && ph[0] && hr_valid;
  assign pk_data  = hr_data;
  assign pk_last  = k[11:0] == pk_words(key_pset) - 12'd1;
  // random words: Random / nonce (k 0..7), ML-DSA rnd (8..15), ML-KEM m (16..23), RspSessionID (24)
  assign rn_ready = st == S_RN && (k[4:3] == 2'd1 ? ph[0] && hw_ready : k[4:3] == 2'd2 ? ph[0] && kw_ready : 1'b1);
  wire        rn_go = rn_valid && rn_ready;
  // the encapsulation key of a streamed KEY_EXCHANGE
  wire [10:0] ek_e = rq_t - 11'd40;     // byte of the key
  wire        ek_in = st == S_RX && kst && rq_t >= 11'd40 && ek_e < ekn;
  wire [11:0] ek_c0 = ekc[11:0];       // the coefficients of a 3-byte group
  wire [11:0] ek_c1 = {rq_data, ekc[15:12]};

  // ML-DSA host port
  wire [383:0] sg_h = sg_cm == SG_KEX ? kc_dig : th_dig[{1'b0, sg_cm[0]}];   // the hash signed
  always_comb begin
    hp_load = 1'b0; hp_addr = '0; hw_valid = 1'b0; hw_data = '0; hr_en = 1'b0; hr_ready = 1'b0;
    ml_start = 1'b0; ml_kg = 1'b0;
    case (st)
      S_RN:   begin hp_load = k[4:3] == 2'd1 && ph == 3'd0; hp_addr = W_RND;
                    hw_valid = k[4:3] == 2'd1 && ph[0] && rn_valid; hw_data = rn_data; end
      S_MW:   begin hp_load = ph == 3'd0; hp_addr = W_MSG; hw_valid = ph[0];
                    for (int i = 0; i < 4; i++) hw_data[8 * i +: 8] = mp_byte(v14, sg_cm, sg_h, 8'({k[5:0], 2'(i)})); end
      S_SG:   ml_start = ph == 3'd0;
      S_SIGO: begin hp_load = ph == 3'd0; hp_addr = W_SIG; hr_en = ph[0];
                    hr_ready = rs_go && (k[1:0] == 2'd3 || k[12:0] == slen - 13'd1); end
      S_KG:   begin hp_load = ph == 3'd0; hp_addr = W_XI; hw_valid = ph[0]; hw_data = kseed[32 * k[2:0] +: 32]; end
      S_KGW:  begin ml_start = ph == 3'd0; ml_kg = 1'b1; end
      S_KGZ:  begin hp_load = ph == 3'd0; hp_addr = W_XI; hw_valid = ph[0]; end
      S_PK:   begin hp_load = ph == 3'd0; hp_addr = W_PK; hr_en = ph[0]; hr_ready = ph[0] && pk_ready; end
      S_CLR:  begin hp_load = ph == 3'd0; hp_addr = W_SK; hw_valid = ph[0]; end
      default: ;
    endcase
  end
  // ML-KEM host port: the encapsulation key (S_RX), m (S_RN), the key read back
  // (S_KQ), Encaps and the shared secret (S_KEM), the ciphertext (S_OUT)
  always_comb begin
    kp_load = 1'b0; kp_addr = K_EK; kw_valid = 1'b0; kw_data = {rq_data, ekw}; kr_en = 1'b0; kr_ready = 1'b0;
    ek_start = 1'b0;
    case (st)
      S_RX:  begin kp_load = rq_valid && rq_t == 11'd39 && kst_c; kw_valid = rq_valid && ek_in && ek_e[1:0] == 2'd3; end
      S_RN:  begin kp_load = k[4:3] == 2'd2 && ph == 3'd0; kp_addr = K_M;
                   kw_valid = k[4:3] == 2'd2 && ph[0] && rn_valid; kw_data = rn_data; end
      S_KQ:  begin kp_load = kq == 3'd3 && ph == 3'd1; kr_en = kq == 3'd3 && ph == 3'd2;
                   kr_ready = kq == 3'd3 && kq_go && k[1:0] == 2'd3; end
      S_KEM: begin ek_start = ph == 3'd0; kp_load = ph == 3'd2 || ph == 3'd4; kp_addr = ph == 3'd2 ? K_K : K_C;
                   kr_en = ph == 3'd3; kr_ready = ph == 3'd3; end
      S_OUT: begin kr_en = seg == G_CT; kr_ready = seg == G_CT && g_go && k[1:0] == 2'd3; end
      default: ;
    endcase
  end

  // engine controls
  wire        ses_kill = (st == S_WO && rc_done && kill_after) ||
                         (st == S_DEC && !ins && d_err == 8'h00 && q_code == C_GVER && ses != 2'd0) ||
                         (st == S_CLR && ph == 3'd0);
  always_comb begin
    th_start = '0; th_wipe = '0; th_fin = '0;
    if (st == S_DEC && !ins && d_err == 8'h00 && q_code == C_GVER) th_start[1:0] = 2'b11;
    if (st == S_AX && ph == 3'd0) th_start[2] = 1'b1;
    if (st == S_AX && ph[0] && k == 16'hFFFE) th_fin[2] = 1'b1;
    if (st == S_FIN && ph == 3'd0 && sg_cm != SG_KEX) th_fin[{1'b0, sg_cm[0]}] = 1'b1;
    if (st == S_RPL && ph == 3'd0) th_start[{1'b0, sg_cm[0]}] = 1'b1;
    if (st == S_CLR && ph == 3'd0) th_wipe = 3'b111;
  end
  assign kc_start = st == S_KQ && ph == 3'd0;
  assign kc_wipe  = ses_kill;
  assign kc_save  = kc_br && (st == S_FIN && sg_cm == SG_KEX && ph == 3'd0 || st == S_TH && ph == 3'd0 ||
                              st == S_FV && ph == 3'd1);
  assign kc_fin   = st == S_FIN && sg_cm == SG_KEX && ph == 3'd1 || st == S_TH && ph == 3'd1 || st == S_FV && ph == 3'd2;
  assign kc_load  = st == S_SIGO && ph == 3'd0 && sg_cm == SG_KEX || st == S_TH && ph == 3'd3 && ks_done && rt == R_KEX ||
                    st == S_FV && ph == 3'd4 && ks_done && vd_ok;
  assign ks_go    = ses_kill || st == S_TH && ph == 3'd2 && kc_done || st == S_FV && ph == 3'd3 && kc_done;
  assign ks_op    = ses_kill ? 2'd0 : st == S_FV ? 2'd2 : rt == R_FIN ? 2'd3 : 2'd1;
  assign rc_wipe  = ses_kill;
  assign rc_seq   = st == S_OUT && g_go && g_last && !ins && rt == R_KEX || st == S_TH && ph == 3'd3 && ks_done && rt == R_FIN;
  assign rc_wgo   = st == S_DEC && ins;

  wire        busy_ml = st == S_KGW || st == S_SG || st == S_KEM && ph == 3'd1;   // an ML-DSA / ML-KEM operation runs
  assign busy = st != S_IDLE;
  wire [11:0] pa_ae = 12'd32 + {1'b0, q_nae, 2'b00};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_IDLE; ph <= '0; rq_n <= '0; rq_t <= '0; rq_ovf <= 1'b0; drain <= 1'b0; vca_n <= '0;
      kst <= 1'b0; ekw <= '0; ekc <= '0; ek3 <= '0; ek_bad <= 1'b0; ins <= 1'b0; dfail <= 1'b0; kill_after <= 1'b0;
      rt <= R_ERR; e_ver <= V10; seg_en <= '0; seg <= '0; k <= '0; cc_off <= '0; cc_cnt <= '0; crt_ssz <= 1'b0;
      mb_mask <= '0; ms_mask <= '0; mb_slot <= '0; mb_j <= '0; tgt <= '0; sgn <= 1'b0; sg_cm <= SG_CHAL;
      need_ms <= 1'b0; need_rn <= 1'b0; ax_ms <= 1'b0; is_err <= 1'b0; kq <= '0;
      e_code <= '0; nonce <= '0; rsp_id <= '0; cc_dig <= '0; hash_ok <= 1'b0; asym_ok <= 1'b0; meas_ok <= 1'b0;
      dts <= '0; clr_p <= 1'b0; kseed <= '0; kss <= '0;
      rflg <= '0; fmt1 <= 1'b0; aead_ok <= 1'b0; ksch_ok <= 1'b0; kemsel <= '0; tab_n <= '0; sm_v <= '0;
      for (int i = 0; i < 6; i++) tab_t[i] <= '0;
      pa_p <= '0; pa_i <= '0; pa_prev <= '0; pa_ext <= '0; pa_bad <= 1'b0; pa_end <= 1'b0;
      pa_aead <= 1'b0; pa_ks <= 1'b0; pa_kem <= '0;
      op_p <= '0; op_vp <= '0; op_i <= '0; op_vn <= '0; op_st <= '0; op_bad <= 1'b0; op_best <= '0;
      conn <= '0; v14 <= 1'b0; ses <= '0; ses_id <= '0; key_ok <= 1'b0; key_pset <= '0;
      rsp_done <= 1'b0; rsp_err <= 1'b0; rsp_drop <= 1'b0; err_code <= '0; kg_done <= 1'b0; cmd_err <= 1'b0;
      km_prog <= 1'b0; km_go <= 1'b0; km_stop <= 1'b0; km_dir <= 1'b0; km_sid <= '0; km_ks <= 1'b0;
      km_sub <= '0; km_key <= '0;
    end else begin
      rsp_done <= 1'b0; rsp_err <= 1'b0; rsp_drop <= 1'b0; kg_done <= 1'b0; cmd_err <= 1'b0;
      km_prog <= 1'b0; km_go <= 1'b0; km_stop <= 1'b0;
      if (km_prog) km_key <= '0;        // the key is only on the port with km_prog
      if (ses_kill) begin ses <= 2'd0; ses_id <= '0; kss <= '0; end
      if (clr) clr_p <= 1'b1;
      if ((kg_start || pk_open) && st != S_IDLE) cmd_err <= 1'b1;
      // drop the rest of a request cut by clr
      if (st == S_IDLE && drain && rq_valid && rq_last) drain <= 1'b0;
      if ((clr || clr_p) && !busy_ml && st != S_CLR) begin
        st <= S_CLR; ph <= '0; k <= '0;
        if (st == S_RX || st == S_SRX && rc_ir) drain <= !(rq_valid && rq_last);
      end else begin
        case (st)
          S_IDLE: begin
            ph <= '0; k <= '0;
            if (kg_start) begin
              if (drain || pset == 2'd3 || (kg_sel && !sl_valid)) cmd_err <= 1'b1;
              else begin
                st <= S_KG; key_pset <= pset; key_ok <= 1'b0; kseed <= kg_sel ? sl_seed : seed;
              end
            end else if (pk_open) begin
              if (drain || !key_ok) cmd_err <= 1'b1;
              else st <= S_PK;
            end else if (rq_valid && !drain) begin
              rq_t <= 11'd1; rq_ovf <= 1'b0; kst <= 1'b0; ek_bad <= 1'b0; ek3 <= '0;
              dfail <= 1'b0; kill_after <= 1'b0;
              if (rq_sec) begin
                st <= S_SRX; rq_n <= '0; ins <= 1'b1;
              end else begin
                rqb[0] <= rq_data; rq_n <= 8'd1; ins <= 1'b0;
                if (rq_last) st <= S_PRS; else st <= S_RX;
              end
            end
          end
          S_RX: if (rq_valid) begin
            if (rq_t != 11'h7FF) rq_t <= rq_t + 11'd1;
            if (rq_t == 11'd39) kst <= kst_c;
            if (ek_in) begin
              // the encapsulation key: into ML-KEM (words), checked 3 bytes (2 coefficients) at a time
              if (ek_e[1:0] != 2'd3) ekw[8 * ek_e[1:0] +: 8] <= rq_data;
              if (ek_e < ekn - 11'd32) begin
                ek3 <= ek3 == 2'd2 ? 2'd0 : ek3 + 2'd1;
                if (ek3 == 2'd0) ekc[7:0] <= rq_data;
                if (ek3 == 2'd1) ekc[15:8] <= rq_data;
                if (ek3 == 2'd2 && (ek_c0 >= 12'd3329 || ek_c1 >= 12'd3329)) ek_bad <= 1'b1;
              end
            end else begin
              if (rq_n < 8'(RQ_MAX)) rqb[rq_n[6:0]] <= rq_data;
              if (rq_n == 8'(RQ_MAX)) rq_ovf <= 1'b1;
              if (rq_n != 8'hFF) rq_n <= rq_n + 8'd1;
            end
            if (rq_last) begin st <= S_PRS; ph <= '0; end
          end
          // a secured message: the record layer checks and decrypts it into rqb
          S_SRX: begin
            if (rc_ov) begin rqb[rq_n[6:0]] <= rc_od; rq_n <= rq_n + 8'd1; end
            if (rc_done) begin
              if (rc_res == 2'd1) begin st <= S_IDLE; rsp_drop <= 1'b1; end
              else begin st <= S_DEC; dfail <= rc_res == 2'd2; end
            end
          end
          // walk the 1.4 algorithm tables / the KEY_EXCHANGE opaque data
          S_PRS: begin
            if (ph == 3'd0) begin
              ph <= 3'd1;
              pa_p <= pa_ae; pa_i <= '0; pa_prev <= '0; pa_ext <= q_nae; pa_bad <= 1'b0;
              pa_end <= !(q_code == C_NEG && q_ver == V14);
              pa_aead <= 1'b0; pa_ks <= 1'b0; pa_kem <= '0;
              op_p <= 7'd4; op_i <= '0; op_best <= '0;
              op_st <= kst && !rq_ovf && op_l >= 8'd4 && op_n != 8'h00 ? 2'd0 : 2'd2;
              op_bad <= !(op_l >= 8'd4 && op_n != 8'h00);
            end else begin
              if (!pa_end) begin
                if ({5'd0, pa_i} == q_p1) begin
                  pa_end <= 1'b1;
                  pa_bad <= q_alen != 16'(rq_n) || pa_p != 12'(rq_n) || pa_ext > 9'd20;
                end else if (pa_sbad) begin
                  pa_end <= 1'b1; pa_bad <= 1'b1;
                end else begin
                  tab_t[pa_i] <= pa_t[2:0];        // types ascend from 2 to 7: at most 6 tables
                  pa_prev <= pa_t[2:0]; pa_ext <= pa_ext + 9'(pa_c[3:0]); pa_p <= pa_np; pa_i <= pa_i + 3'd1;
                  if (pa_t == 8'd3) pa_aead <= pa_sup[1];
                  if (pa_t == 8'd5) pa_ks <= pa_sup[0];
                  if (pa_t == 8'd7) pa_kem <= pa_sup[2:0];
                end
              end
              if (op_st == 2'd0) begin
                if (op_ef) begin op_st <= 2'd2; op_bad <= 1'b1; end
                else if (op_m) begin
                  op_st <= 2'd1; op_vp <= 7'(op_dp + 9'd3); op_vn <= 6'(op_d2); op_i <= '0;
                end else if ({2'd0, op_i} + 8'd1 == op_n) begin op_st <= 2'd2; op_bad <= 1'b1; end
                else begin op_i <= op_i + 6'd1; op_p <= 7'(op_np); end
              end else if (op_st == 2'd1) begin
                if (op_i == op_vn) begin op_st <= 2'd2; op_bad <= op_best == 2'd0; end
                else begin
                  op_i <= op_i + 6'd1;
                  if (op_vc > op_best) op_best <= op_vc;
                end
              end
              if (pa_end && op_st == 2'd2) begin st <= S_DEC; ph <= '0; end
            end
          end
          S_DEC: begin
            // defaults: an ERROR response
            is_err <= (ins ? (dfail ? E_DEC : d_serr) : d_err) != 8'h00;
            e_code <= ins ? (dfail ? E_DEC : d_serr) : d_err;
            rt <= R_ERR;
            e_ver <= ins ? V14 : conn == 2'd0 || q_code == C_GVER || rq_n < 8'd2 ? V10 :
                     conn == 2'd1 && (q_ver == V12 || q_ver == V14) ? q_ver : hv;
            seg_en <= 10'd1; tgt <= '0; sgn <= 1'b0; need_ms <= 1'b0; crt_ssz <= 1'b0;
            need_rn <= 1'b0; cc_off <= '0; cc_cnt <= '0; kill_after <= ins && dfail;
            mb_mask <= '0; ms_mask <= '0; seg <= '0; k <= '0; ph <= '0;
            if (ins || d_err != 8'h00) st <= S_OUT; else st <= S_FRQ;
            if (ins) begin
              if (!dfail && d_serr == 8'h00) begin
                if (ses == 2'd1) begin             // FINISH
                  rt <= R_FIN; tgt <= 4'b1000; st <= S_FV;
                end else if (q_code == C_END) begin
                  rt <= R_END; kill_after <= 1'b1;
                end else begin                     // IDE_KM
                  rt <= R_VD;
                  km_dir <= !v_kss[1]; km_sid <= v_st[1:0]; km_ks <= v_kss[0]; km_sub <= v_kss[5:4];
                  if (v_oid == 8'h02 && v_status == 2'd0) begin
                    km_prog <= 1'b1;
                    for (int i = 0; i < 32; i++) km_key[255 - 8 * i -: 8] <= rqb[19 + i];
                  end
                  if (v_oid == 8'h04 && v_port == 8'h00 && v_ok) km_go <= 1'b1;
                  if (v_oid == 8'h05 && v_port == 8'h00 && v_ok) km_stop <= 1'b1;
                end
              end
            end else if (d_err == 8'h00) begin
              case (q_code)
                C_GVER: begin
                  rt <= R_VER; tgt <= 4'b0111; conn <= 2'd1; vca_n <= '0;
                  hash_ok <= 1'b0; asym_ok <= 1'b0; meas_ok <= 1'b0; v14 <= 1'b0; rflg <= '0;
                  fmt1 <= 1'b0; aead_ok <= 1'b0; ksch_ok <= 1'b0; kemsel <= '0; tab_n <= '0;
                end
                C_GCAP: begin
                  rt <= R_CAP; tgt <= 4'b0111; conn <= 2'd2;
                  dts <= q_dts < 32'(DTS) ? q_dts[12:0] : DTS13;
                  v14 <= q_ver == V14;
                  rflg <= q_ver == V14 ? {rqb[9][1], rqb[8][7], rqb[8][6]} : 3'd0;
                end
                C_NEG: begin
                  rt <= R_ALG; tgt <= 4'b0111; conn <= 2'd3;
                  hash_ok <= rqb[12][4]; meas_ok <= rqb[6][0];
                  if (v14) begin
                    asym_ok <= key_ok && rqb[16][{1'b0, key_pset}];
                    fmt1 <= rqb[7][1]; aead_ok <= pa_aead; ksch_ok <= pa_ks; tab_n <= pa_i;
                    kemsel <= (pa_kem[2] && kem_en[2]) ? 2'd3 : (pa_kem[1] && kem_en[1]) ? 2'd2 :
                              (pa_kem[0] && kem_en[0]) ? 2'd1 : 2'd0;
                  end else asym_ok <= q_asym;
                end
                C_GDIG: begin
                  rt <= R_DIG; seg_en <= {8'd0, slot_ok, 1'b1}; tgt <= 4'b0001;
                end
                C_GCRT: begin
                  rt <= R_CRT; cc_off <= CC_AW'(q_off); crt_ssz <= v14 && q_p2[0]; tgt <= 4'b0001;
                  cc_cnt <= v14 && q_p2[0] ? '0 : (CC_AW + 1)'(c_pn);
                  seg_en <= {7'd0, !(v14 && q_p2[0]) && c_pn != '0, 2'b01};
                end
                C_CHAL: begin
                  rt <= R_CHAL; seg_en <= {1'b0, v14, 1'b1, q_p2 != 8'h00, 1'b0, 1'b1, 2'b00, 2'b11};
                  need_ms <= q_p2 != 8'h00; ms_mask <= q_p2 == 8'h01 ? m_en & m_tcb : m_en;
                  need_rn <= 1'b1; sgn <= 1'b1; sg_cm <= SG_CHAL; tgt <= 4'b0001;
                end
                C_GMEAS: begin
                  rt <= R_MEAS; mb_mask <= q_mask;
                  seg_en <= {1'b0, v14, 1'b1, 1'b0, 1'b0, 1'b1, q_nb != '0, 3'b001};
                  need_rn <= 1'b1; sgn <= q_sig; sg_cm <= SG_MEAS; tgt <= 4'b0010;
                end
                default: begin           // KEY_EXCHANGE
                  rt <= R_KEX; seg_en <= {2'b00, 1'b1, q_p1 != 8'h00, 1'b1, 1'b1, 3'b000, 1'b1};
                  need_ms <= q_p1 != 8'h00; ms_mask <= q_p1 == 8'h01 ? m_en & m_tcb : m_en;
                  need_rn <= 1'b1; sgn <= 1'b1; sg_cm <= SG_KEX; tgt <= 4'b1000;
                  sm_v <= op_best - 2'd1;
                end
              endcase
              if (q_code == C_GDIG && slot_ok || q_code == C_CHAL || q_code == C_KEX) begin
                st <= S_AX; ax_ms <= 1'b0; mb_mask <= '0;
              end else if (q_code == C_GMEAS) st <= S_RN;
            end
          end
          // aux hash: the certificate chain (ax_ms 0), then the measurement summary
          S_AX: begin
            if (ph == 3'd0) begin
              ph <= 3'd1; k <= '0; seg <= ax_ms ? G_MB : G_CC;
              cc_off <= '0; cc_cnt <= cc_len; mb_mask <= ms_mask; mb_slot <= next_set(ms_mask, '0); mb_j <= '0;
              // an empty summary: close at once
              if (ax_ms && ms_mask == '0) k <= 16'hFFFE;
            end else if (k == 16'hFFFE) k <= 16'hFFFF;
            else if (k == 16'hFFFF) begin
              if (th_done[2]) begin
                ph <= '0;
                if (!ax_ms) cc_dig <= th_dig[2];
                if (!ax_ms && need_ms) ax_ms <= 1'b1;
                else begin
                  if (need_rn) st <= S_RN; else st <= S_FRQ;
                  k <= '0; seg <= '0; cc_off <= '0; cc_cnt <= '0; mb_mask <= '0;
                end
              end
            end else if (ax_go) begin
              k <= g_end ? 16'hFFFE : k + 16'd1;
              if (seg == G_MB) begin
                mb_j <= mb_j == 6'd54 ? 6'd0 : mb_j + 6'd1;
                if (mb_j == 6'd54) mb_slot <= next_set(mb_mask, mb_slot + SW'(1));
              end
            end
          end
          // random words: nonce / Random, rnd into the ML-DSA buffer (signed responses),
          // then for KEY_EXCHANGE m into the ML-KEM buffer and the RspSessionID
          S_RN: begin
            if ((k[4:3] == 2'd1 || k[4:3] == 2'd2) && ph == 3'd0) ph <= 3'd1;
            else if (rn_go) begin
              if (k[4:3] == 2'd0) nonce[32 * k[2:0] +: 32] <= rn_data;
              if (k[4:3] == 2'd3) rsp_id <= rn_data[15:0];
              k <= k + 16'd1;
              if (k[2:0] == 3'd7) ph <= '0;
              if (k[4:0] == 5'd7 && !sgn || k[4:0] == 5'd15 && rt != R_KEX) begin
                st <= S_FRQ; k <= '0; ph <= '0;
              end
              if (k[4:0] == 5'd24) begin st <= S_KQ; k <= '0; ph <= '0; end
            end
          end
          // the request into the transcripts
          S_FRQ: begin
            if (frq_go) begin
              if (tgt[T_V]) begin vca[vca_n] <= rqb[k[6:0]]; vca_n <= vca_n + 8'd1; end
              k <= k + 16'd1;
              if (k[7:0] == rq_n - 8'd1) begin
                st <= S_OUT; k <= '0; seg <= '0;
                mb_slot <= next_set(mb_mask, '0); mb_j <= '0;
              end
            end
          end
          // KEY_EXCHANGE into the session transcript: VCA, Hash(chain), the request
          S_KQ: begin
            if (ph == 3'd0) begin ph <= 3'd2; kq <= '0; k <= '0; end
            else if (kq == 3'd3 && ph == 3'd1) ph <= 3'd2;
            else if (kq_go) begin
              k <= k + 16'd1;
              if (k[10:0] == kq_len - 11'd1) begin
                k <= '0; kq <= kq + 3'd1;
                if (kq == 3'd2) ph <= 3'd1;
                if (kq == 3'd4) begin st <= S_KEM; ph <= '0; end
              end
            end
          end
          // Encaps, the shared secret, then the ciphertext pointer for the response
          S_KEM: begin
            case (ph)
              3'd0: ph <= 3'd1;
              3'd1: if (ek_done) ph <= 3'd2;
              3'd2: begin ph <= 3'd3; k <= '0; end
              3'd3: begin
                kss[32 * k[2:0] +: 32] <= kr_data;
                k <= k + 16'd1;
                if (k[2:0] == 3'd7) ph <= 3'd4;
              end
              default: begin
                st <= S_OUT; ph <= '0; k <= '0; seg <= '0; mb_slot <= next_set(mb_mask, '0); mb_j <= '0;
              end
            endcase
          end
          S_OUT: if (g_go) begin
            if (tgt[T_V]) begin vca[vca_n] <= g_byte; vca_n <= vca_n + 8'd1; end
            if (seg == G_MB) begin
              mb_j <= mb_j == 6'd54 ? 6'd0 : mb_j + 6'd1;
              if (mb_j == 6'd54) mb_slot <= next_set(mb_mask, mb_slot + SW'(1));
            end
            if (!g_end) k <= k + 16'd1;
            else begin
              k <= '0;
              if (seg_nx != G_NONE) begin
                seg <= seg_nx;
                if (seg_nx == G_MB) begin mb_slot <= next_set(mb_mask, '0); mb_j <= '0; end
              end else if (sgn) begin st <= S_FIN; ph <= '0; end
              else if (ins) st <= S_WO;
              else begin
                st <= S_IDLE; rsp_done <= 1'b1; rsp_err <= is_err;
                if (is_err) err_code <= e_code;
                if (rt == R_KEX) begin ses <= 2'd1; ses_id <= {rsp_id, rqb[5], rqb[4]}; end
              end
            end
          end
          // the response record out of the record layer
          S_WO: if (rc_done) begin
            rsp_done <= 1'b1; rsp_err <= is_err;
            if (is_err) err_code <= e_code;
            if (!is_err && rt == R_FIN) begin st <= S_TH; ph <= '0; end
            else st <= S_IDLE;
          end
          // the hash to sign: M1 / L1 (fin), or the session transcript (save, fin)
          S_FIN: begin
            case (ph)
              3'd0: if (sg_cm != SG_KEX || kc_br) ph <= 3'd1;
              3'd1: if (sg_cm == SG_KEX) ph <= 3'd2;
                    else if (th_done[{1'b0, sg_cm[0]}]) begin st <= S_MW; ph <= '0; k <= '0; end
              default: if (kc_done) begin st <= S_MW; ph <= '0; k <= '0; end
            endcase
          end
          S_MW: begin
            if (ph == 3'd0) ph <= 3'd1;
            else begin                  // the ML-DSA engine is idle: hw_ready
              k <= k + 16'd1;
              if (k[5:0] == 6'd37) begin st <= S_SG; ph <= '0; k <= '0; end
            end
          end
          S_SG: begin
            ph <= 3'd1;
            if (ph[0] && ml_done) begin st <= S_SIGO; ph <= '0; k <= '0; end
          end
          S_SIGO: begin
            if (ph == 3'd0) ph <= 3'd1;
            else if (rs_go) begin
              k <= k + 16'd1;
              if (k[12:0] == slen - 13'd1) begin
                if (sg_cm == SG_KEX) st <= S_TH; else st <= S_RPL;
                ph <= '0; k <= '0;
              end
            end
          end
          // TH1 (KEY_EXCHANGE: then ResponderVerifyData) or TH2 (FINISH: then the data keys)
          S_TH: begin
            case (ph)
              3'd0: if (kc_br) ph <= 3'd1;
              3'd1: ph <= 3'd2;
              3'd2: if (kc_done) ph <= 3'd3;
              default: if (ks_done) begin
                ph <= '0;
                if (rt == R_FIN) begin st <= S_IDLE; ses <= 2'd2; end
                else begin
                  st <= S_OUT; seg <= G_VD; seg_en <= 10'h200; sgn <= 1'b0; k <= '0;
                end
              end
            endcase
          end
          // FINISH: the transcript up to RequesterVerifyData, its HMAC, compare
          S_FV: begin
            case (ph)
              3'd0: if (k[7:0] == fv_n) ph <= 3'd1; else if (fv_go) k <= k + 16'd1;
              3'd1: if (kc_br) ph <= 3'd2;
              3'd2: ph <= 3'd3;
              3'd3: if (kc_done) ph <= 3'd4;
              3'd4: if (ks_done) begin
                k <= '0;
                if (vd_ok) ph <= 3'd5;
                else begin
                  ph <= '0; st <= S_OUT; rt <= R_ERR; is_err <= 1'b1; e_code <= E_DEC; kill_after <= 1'b1;
                  tgt <= '0;
                end
              end
              default: if (k[7:0] == 8'd48) begin st <= S_OUT; ph <= '0; k <= '0; end
                       else if (fv_go) k <= k + 16'd1;
            endcase
          end
          // restart the signed transcript with VCA
          S_RPL: begin
            if (ph == 3'd0) ph <= 3'd1;
            else if (k[7:0] == vca_n) begin st <= S_IDLE; rsp_done <= 1'b1; end
            else if (rpl_go) k <= k + 16'd1;
          end
          // KeyGen: seed into XI, run, wipe XI
          S_KG: begin
            if (ph == 3'd0) ph <= 3'd1;
            else begin
              k <= k + 16'd1;
              if (k[2:0] == 3'd7) begin st <= S_KGW; ph <= '0; k <= '0; kseed <= '0; end
            end
          end
          S_KGW: begin
            ph <= 3'd1;
            if (ph[0] && ml_done) begin st <= S_KGZ; ph <= '0; k <= '0; end
          end
          S_KGZ: begin
            if (ph == 3'd0) ph <= 3'd1;
            else begin
              k <= k + 16'd1;
              if (k[2:0] == 3'd7) begin st <= S_IDLE; key_ok <= 1'b1; kg_done <= 1'b1; end
            end
          end
          S_PK: begin
            if (ph == 3'd0) ph <= 3'd1;
            else if (pk_valid && pk_ready) begin
              k <= k + 16'd1;
              if (pk_last) st <= S_IDLE;
            end
          end
          default: begin               // S_CLR: wipe the key area of the ML-DSA buffer
            clr_p <= 1'b0;
            if (ph == 3'd0) begin
              ph <= 3'd1; key_ok <= 1'b0; conn <= 2'd0; vca_n <= '0; nonce <= '0; cc_dig <= '0;
              kseed <= '0; hash_ok <= 1'b0; asym_ok <= 1'b0; meas_ok <= 1'b0; v14 <= 1'b0; rflg <= '0;
              fmt1 <= 1'b0; aead_ok <= 1'b0; ksch_ok <= 1'b0; kemsel <= '0; tab_n <= '0; rsp_id <= '0;
              km_key <= '0;
            end else begin
              k <= k + 16'd1;
              if (k[11:0] == N_WIPE - 12'd1) st <= S_IDLE;
            end
          end
        endcase
      end
    end
  end

`ifdef FORMAL
  `include "SPDM_props.svh"
`endif
endmodule

// ----------------------------------------------------------------------------
// SPDM_th: a SHA3-384 hash over a byte stream (a transcript or the aux hash):
// start opens a message, bytes are packed into 64-bit lanes, fin closes the
// message and the 48-byte digest is held in dig (byte i in [8i +: 8]) with a
// done pulse. wipe clears the SHA3 state (a start with a reserved mode).
// ----------------------------------------------------------------------------
/* verilator lint_off DECLFILENAME */
module SPDM_th (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          start,
  input  logic          wipe,
  input  logic          b_valid,
  input  logic [7:0]    b_data,
  output logic          b_ready,
  input  logic          fin,
  output logic [383:0]  dig,
  output logic          done
);
  logic [63:0] lane;
  logic [3:0]  nb;
  logic        finp, rd;
  logic [2:0]  wi;
  logic        in_ready, out_valid, out_last;
  logic [63:0] out_data;
  wire         full = nb == 4'd8;
  wire         in_valid = full || finp;
  /* verilator lint_off PINCONNECTEMPTY */
  SHA3_top u_sha3 (.clk(clk), .rst_n(rst_n), .start(start || wipe), .mode(wipe ? 4'd15 : 4'd2),
                   .in_valid(in_valid), .in_data(lane), .in_bytes(nb), .in_last(finp && !full),
                   .in_ready(in_ready), .out_valid(out_valid), .out_data(out_data), .out_last(out_last),
                   .out_ready(rd), .busy(), .done(), .err());
  /* verilator lint_on PINCONNECTEMPTY */
  assign b_ready = !full && !finp && !rd && !start && !wipe;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      lane <= '0; nb <= '0; finp <= 1'b0; rd <= 1'b0; wi <= '0; dig <= '0; done <= 1'b0;
    end else begin
      done <= 1'b0;
      if (start || wipe) begin
        lane <= '0; nb <= '0; finp <= 1'b0; rd <= 1'b0; wi <= '0;
      end else begin
        if (b_valid && b_ready) begin
          lane[8 * nb[2:0] +: 8] <= b_data;
          nb <= nb + 4'd1;
        end
        if (fin) finp <= 1'b1;
        if (in_valid && in_ready) begin
          nb <= '0; lane <= '0;
          if (!full) begin finp <= 1'b0; rd <= 1'b1; wi <= '0; end
        end
        if (rd && out_valid) begin
          dig[64 * wi +: 64] <= out_data;
          wi <= wi + 3'd1;
          if (out_last) begin rd <= 1'b0; done <= 1'b1; end
        end
      end
    end
  end
endmodule

// ----------------------------------------------------------------------------
// SPDM_kc: SHA3-384 over a byte stream. start clears the state. Each byte is
// XORed into the state at the current position; at the end of the 104-byte
// rate the permutation runs (24 clocks, b_ready low). fin pads (0x06 ... 0x80)
// and permutes; done pulses with the digest in dig (byte i in [8i +: 8]).
// save copies the state and position, load restores them (taken when idle,
// not while a permutation or fin runs). wipe clears the state and the copy.
// ----------------------------------------------------------------------------
module SPDM_kc (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          start,
  input  logic          wipe,
  input  logic          b_valid,
  input  logic [7:0]    b_data,
  output logic          b_ready,
  input  logic          save,
  input  logic          load,
  input  logic          fin,
  output logic [383:0]  dig,
  output logic          done
);
  function automatic logic [63:0] rotl(input logic [63:0] v, input int n);
    rotl = (n == 0) ? v : ((v << n) | (v >> (64 - n)));
  endfunction
  function automatic int rho(input int i);
    case (i)
      0: rho = 0;   1: rho = 1;   2: rho = 62;  3: rho = 28;  4: rho = 27;
      5: rho = 36;  6: rho = 44;  7: rho = 6;   8: rho = 55;  9: rho = 20;
      10: rho = 3;  11: rho = 10; 12: rho = 43; 13: rho = 25; 14: rho = 39;
      15: rho = 41; 16: rho = 45; 17: rho = 15; 18: rho = 21; 19: rho = 8;
      20: rho = 18; 21: rho = 2;  22: rho = 61; 23: rho = 56; default: rho = 14;
    endcase
  endfunction
  function automatic logic [1599:0] kround(input logic [1599:0] s, input logic [63:0] rc);
    logic [319:0]  c, d;
    logic [1599:0] b, r;
    for (int x = 0; x < 5; x++)
      c[64 * x +: 64] = s[64 * x +: 64] ^ s[64 * (x + 5) +: 64] ^ s[64 * (x + 10) +: 64] ^ s[64 * (x + 15) +: 64] ^ s[64 * (x + 20) +: 64];
    for (int x = 0; x < 5; x++)
      d[64 * x +: 64] = c[64 * ((x + 4) % 5) +: 64] ^ rotl(c[64 * ((x + 1) % 5) +: 64], 1);
    for (int x = 0; x < 5; x++)
      for (int y = 0; y < 5; y++)
        b[64 * (y + 5 * ((2 * x + 3 * y) % 5)) +: 64] = rotl(s[64 * (x + 5 * y) +: 64] ^ d[64 * x +: 64], rho(x + 5 * y));
    for (int x = 0; x < 5; x++)
      for (int y = 0; y < 5; y++)
        r[64 * (x + 5 * y) +: 64] = b[64 * (x + 5 * y) +: 64] ^ (~b[64 * ((x + 1) % 5 + 5 * y) +: 64] & b[64 * ((x + 2) % 5 + 5 * y) +: 64]);
    r[63:0] = r[63:0] ^ rc;
    kround = r;
  endfunction
  localparam logic [64*24-1:0] KRC = {
    64'h8000000080008008, 64'h0000000080000001, 64'h8000000000008080, 64'h8000000080008081,
    64'h800000008000000A, 64'h000000000000800A, 64'h8000000000000080, 64'h8000000000008002,
    64'h8000000000008003, 64'h8000000000008089, 64'h800000000000008B, 64'h000000008000808B,
    64'h000000008000000A, 64'h0000000080008009, 64'h0000000000000088, 64'h000000000000008A,
    64'h8000000000008009, 64'h8000000080008081, 64'h0000000080000001, 64'h000000000000808B,
    64'h8000000080008000, 64'h800000000000808A, 64'h0000000000008082, 64'h0000000000000001};

  logic [1599:0] s, sv;
  logic [6:0]    p, pv;                 // byte position in the rate (0..103)
  logic [4:0]    rnd;
  logic          perm, fp;              // permuting; the permutation is the final one
  logic [1599:0] sn;
  assign sn = kround(s, KRC[64 * rnd +: 64]);
  assign b_ready = !perm;                // a byte with start, wipe, fin, save or load is not taken
  // the byte XORed in at position p
  function automatic logic [1599:0] xb(input logic [1599:0] st, input logic [6:0] pos, input logic [7:0] v);
    xb = st;
    xb[8 * pos +: 8] = st[8 * pos +: 8] ^ v;
  endfunction
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s <= '0; sv <= '0; p <= '0; pv <= '0; rnd <= '0; perm <= 1'b0; fp <= 1'b0; dig <= '0; done <= 1'b0;
    end else begin
      done <= 1'b0;
      if (wipe) begin
        s <= '0; sv <= '0; p <= '0; pv <= '0; rnd <= '0; perm <= 1'b0; fp <= 1'b0; dig <= '0;
      end else if (start) begin
        s <= '0; p <= '0; rnd <= '0; perm <= 1'b0; fp <= 1'b0;
      end else if (perm) begin
        s <= sn;
        rnd <= rnd + 5'd1;
        if (rnd == 5'd23) begin
          perm <= 1'b0; rnd <= '0;
          if (fp) begin fp <= 1'b0; done <= 1'b1; dig <= sn[383:0]; end
        end
      end else if (fin) begin
        // pad 0x06 at p, 0x80 into the last rate byte
        s <= xb(xb(s, p, 8'h06), 7'd103, 8'h80);
        p <= '0; perm <= 1'b1; fp <= 1'b1;
      end else if (save) begin
        sv <= s; pv <= p;
      end else if (load) begin
        s <= sv; p <= pv;
      end else if (b_valid) begin
        s <= xb(s, p, b_data);
        if (p == 7'd103) begin p <= '0; perm <= 1'b1; end
        else p <= p + 7'd1;
      end
    end
  end
endmodule

// ----------------------------------------------------------------------------
// SPDM_ks: the key schedule. op starts a step list:
//   1 handshake (shared secret ss, th = TH1): hs, req / rsp handshake secrets,
//     req / rsp finished keys, req / rsp handshake keys and IVs, then
//     vd = HMAC(rsp finished key, th) (ResponderVerifyData)
//   2 verify (th = hash of the transcript before RequesterVerifyData):
//     vd = HMAC(req finished key, th)
//   3 data (th = TH2): salt1 (derived), master secret, req / rsp data
//     secrets, req / rsp data keys and IVs; the handshake secret is cleared
//   0 wipe: every secret cleared at once
// done pulses at the end. Labels: bin_concat(length, "spdm1.4 " label
// [, th]) || 0x01 (one HKDF-Expand block: every output is at most 48 bytes).
// ----------------------------------------------------------------------------
module SPDM_ks (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          go,
  input  logic [1:0]    op,
  input  logic [255:0]  ss,                 // ML-KEM shared secret, byte i in [8i +: 8]
  input  logic [383:0]  th,                 // transcript hash, byte i in [8i +: 8]
  output logic          busy,
  output logic          done,
  output logic [383:0]  vd,                 // HMAC result of op 1 / 2
  output logic [255:0]  req_key,            // byte i in [8i +: 8]
  output logic [95:0]   req_iv,
  output logic [255:0]  rsp_key,
  output logic [95:0]   rsp_iv
);
  // steps: key source, message, destination
  //  key:  K_ZERO (48 zero bytes), K_HS, K_RQS (req secret), K_RSS, K_RQF, K_RSF, K_SALT, K_MS
  //  msg:  M_SS (shared secret, 32), M_Z48, M_TH (th, 48), M_LBL (label with or without th)
  //  dst:  D_HS, D_RQS, D_RSS, D_RQF, D_RSF, D_RQK, D_RQI, D_RSK, D_RSI, D_VD, D_SALT, D_MS
  localparam logic [2:0] K_ZERO = 3'd0, K_HS = 3'd1, K_RQS = 3'd2, K_RSS = 3'd3, K_RQF = 3'd4,
                         K_RSF = 3'd5, K_SALT = 3'd6, K_MS = 3'd7;
  localparam logic [1:0] M_SS = 2'd0, M_Z48 = 2'd1, M_TH = 2'd2, M_LBL = 2'd3;
  localparam logic [3:0] D_HS = 4'd0, D_RQS = 4'd1, D_RSS = 4'd2, D_RQF = 4'd3, D_RSF = 4'd4,
                         D_RQK = 4'd5, D_RQI = 4'd6, D_RSK = 4'd7, D_RSI = 4'd8, D_VD = 4'd9,
                         D_SALT = 4'd10, D_MS = 4'd11;
  // labels
  localparam logic [3:0] L_NONE = 4'd0, L_REQHS = 4'd1, L_RSPHS = 4'd2, L_FIN = 4'd3, L_KEY = 4'd4,
                         L_IV = 4'd5, L_DER = 4'd6, L_REQAPP = 4'd7, L_RSPAPP = 4'd8;

  // a step: {key, msg, label, dst}
  typedef struct packed { logic [2:0] k; logic [1:0] m; logic [3:0] l; logic [3:0] d; } step_t;
  function automatic step_t stp(input logic [4:0] i);
    case (i)
      // op 1: handshake (steps 0..10)
      5'd0:  stp = {K_ZERO, M_SS,  L_NONE,   D_HS};
      5'd1:  stp = {K_HS,   M_LBL, L_REQHS,  D_RQS};
      5'd2:  stp = {K_HS,   M_LBL, L_RSPHS,  D_RSS};
      5'd3:  stp = {K_RQS,  M_LBL, L_FIN,    D_RQF};
      5'd4:  stp = {K_RSS,  M_LBL, L_FIN,    D_RSF};
      5'd5:  stp = {K_RQS,  M_LBL, L_KEY,    D_RQK};
      5'd6:  stp = {K_RQS,  M_LBL, L_IV,     D_RQI};
      5'd7:  stp = {K_RSS,  M_LBL, L_KEY,    D_RSK};
      5'd8:  stp = {K_RSS,  M_LBL, L_IV,     D_RSI};
      5'd9:  stp = {K_RSF,  M_TH,  L_NONE,   D_VD};
      // op 2: verify (step 12)
      5'd12: stp = {K_RQF,  M_TH,  L_NONE,   D_VD};
      // op 3: data (steps 16..23)
      5'd16: stp = {K_HS,   M_LBL, L_DER,    D_SALT};
      5'd17: stp = {K_SALT, M_Z48, L_NONE,   D_MS};
      5'd18: stp = {K_MS,   M_LBL, L_REQAPP, D_RQS};
      5'd19: stp = {K_MS,   M_LBL, L_RSPAPP, D_RSS};
      5'd20: stp = {K_RQS,  M_LBL, L_KEY,    D_RQK};
      5'd21: stp = {K_RQS,  M_LBL, L_IV,     D_RQI};
      5'd22: stp = {K_RSS,  M_LBL, L_KEY,    D_RSK};
      default: stp = {K_RSS, M_LBL, L_IV,    D_RSI};   // 23
    endcase
  endfunction
  function automatic logic [4:0] last_step(input logic [1:0] o);
    last_step = o == 2'd1 ? 5'd9 : o == 2'd2 ? 5'd12 : 5'd23;
  endfunction
  // label text and the output length of the HKDF-Expand (bytes)
  function automatic logic [3:0] lbl_len(input logic [3:0] l);
    case (l)
      L_REQHS, L_RSPHS: lbl_len = 4'd11;    // "req hs data"
      L_FIN:            lbl_len = 4'd8;
      L_KEY:            lbl_len = 4'd3;
      L_IV:             lbl_len = 4'd2;
      L_DER:            lbl_len = 4'd7;
      L_REQAPP, L_RSPAPP: lbl_len = 4'd12;
      default:          lbl_len = 4'd0;
    endcase
  endfunction
  function automatic logic [7:0] out_len(input logic [3:0] l);
    out_len = l == L_KEY ? 8'd32 : l == L_IV ? 8'd12 : 8'd48;
  endfunction
  function automatic logic [7:0] lbl_byte(input logic [3:0] l, input logic [3:0] j);
    logic [95:0] t;
    case (l)
      L_REQHS:  t = "req hs data";
      L_RSPHS:  t = "rsp hs data";
      L_FIN:    t = "finished";
      L_KEY:    t = "key";
      L_IV:     t = "iv";
      L_DER:    t = "derived";
      L_REQAPP: t = "req app data";
      default:  t = "rsp app data";
    endcase
    // the text is right-aligned in t (a string literal fills from bit 0)
    lbl_byte = t[8 * (lbl_len(l) - 4'd1 - j) +: 8];
  endfunction
  // the label carries th for the secrets (not for finished / key / iv / derived)
  function automatic logic lbl_th(input logic [3:0] l);
    lbl_th = l == L_REQHS || l == L_RSPHS || l == L_REQAPP || l == L_RSPAPP;
  endfunction

  logic [383:0] hs, rqs, rss, rqf, rsf, salt, ms, ih;
  logic [4:0]   si;                     // step
  logic [1:0]   opr;
  logic [1:0]   ph;                     // 0 inner key block, 1 inner message, 2 outer key block, 3 outer digest
  logic [6:0]   j;                      // byte within the phase (at most 103)
  logic         run, wt;                // a step runs; waiting for the sponge digest
  step_t        cs;
  assign cs = stp(si);
  logic [383:0] kv;                     // the HMAC key of the step (48 bytes, the rest zero)
  always_comb
    case (cs.k)
      K_HS:   kv = hs;
      K_RQS:  kv = rqs;
      K_RSS:  kv = rss;
      K_RQF:  kv = rqf;
      K_RSF:  kv = rsf;
      K_SALT: kv = salt;
      K_MS:   kv = ms;
      default: kv = '0;
    endcase
  // message length and byte
  wire [3:0] ll = lbl_len(cs.l);
  logic [6:0] mlen;                     // at most 2 + 8 + 12 + 48 + 1
  logic [7:0] mb;
  always_comb begin
    case (cs.m)
      M_SS:   mlen = 7'd32;
      M_Z48:  mlen = 7'd48;
      M_TH:   mlen = 7'd48;
      default: mlen = 7'd11 + 7'(ll) + (lbl_th(cs.l) ? 7'd48 : 7'd0);
    endcase
    mb = 8'h00;
    case (cs.m)
      M_SS:  mb = ss[8 * j[4:0] +: 8];
      M_Z48: mb = 8'h00;
      M_TH:  mb = th[8 * j[5:0] +: 8];
      default: begin
        logic [63:0] pre;
        pre = "spdm1.4 ";
        if (j == 7'd0) mb = out_len(cs.l);
        else if (j == 7'd1) mb = 8'h00;
        else if (j < 7'd10) mb = pre[63 - 8 * (j - 7'd2) -: 8];
        else if (j < 7'd10 + 7'(ll)) mb = lbl_byte(cs.l, 4'(j - 7'd10));
        else if (lbl_th(cs.l) && j < 7'd58 + 7'(ll)) mb = th[8 * (j - 7'd10 - 7'(ll)) +: 8];
        else mb = 8'h01;
      end
    endcase
  end
  // sponge
  logic         kc_start, kc_v, kc_r, kc_fin, kc_done, kc_wipe;
  logic [7:0]   kc_b;
  logic [383:0] kc_dig;
  /* verilator lint_off PINCONNECTEMPTY */
  SPDM_kc u_kc (.clk(clk), .rst_n(rst_n), .start(kc_start), .wipe(kc_wipe), .b_valid(kc_v), .b_data(kc_b),
                .b_ready(kc_r), .save(1'b0), .load(1'b0), .fin(kc_fin), .dig(kc_dig), .done(kc_done));
  /* verilator lint_on PINCONNECTEMPTY */
  wire [7:0] kb = j < 7'd48 ? kv[8 * j[5:0] +: 8] : 8'h00;
  always_comb begin
    kc_b = 8'h00;
    case (ph)
      2'd0: kc_b = kb ^ 8'h36;
      2'd1: kc_b = mb;
      2'd2: kc_b = kb ^ 8'h5C;
      default: kc_b = ih[8 * j[5:0] +: 8];
    endcase
  end
  wire [6:0] plen = ph[0] ? (ph[1] ? 7'd48 : mlen) : 7'd104;
  assign kc_v = run && !wt && kc_r;
  assign kc_fin = run && !wt && ph[0] && kc_r && j == plen;
  // a new hash for each HMAC half
  assign kc_start = (go && !run) || (run && wt && kc_done);
  assign kc_wipe = go && op == 2'd0;
  assign busy = run;
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hs <= '0; rqs <= '0; rss <= '0; rqf <= '0; rsf <= '0; salt <= '0; ms <= '0; ih <= '0; vd <= '0;
      req_key <= '0; req_iv <= '0; rsp_key <= '0; rsp_iv <= '0;
      si <= '0; opr <= '0; ph <= '0; j <= '0; run <= 1'b0; wt <= 1'b0; done <= 1'b0;
    end else begin
      done <= 1'b0;
      if (go && op == 2'd0) begin
        hs <= '0; rqs <= '0; rss <= '0; rqf <= '0; rsf <= '0; salt <= '0; ms <= '0; ih <= '0; vd <= '0;
        req_key <= '0; req_iv <= '0; rsp_key <= '0; rsp_iv <= '0; run <= 1'b0; wt <= 1'b0;
      end else if (go && !run) begin
        run <= 1'b1; opr <= op; ph <= '0; j <= '0; wt <= 1'b0;
        si <= op == 2'd1 ? 5'd0 : op == 2'd2 ? 5'd12 : 5'd16;
      end else if (run) begin
        if (wt) begin
          if (kc_done) begin
            wt <= 1'b0; j <= '0;
            if (ph == 2'd1) begin ih <= kc_dig; ph <= 2'd2; end
            else begin
              // the HMAC is complete
              case (cs.d)
                D_HS:   hs <= kc_dig;
                D_RQS:  rqs <= kc_dig;
                D_RSS:  rss <= kc_dig;
                D_RQF:  rqf <= kc_dig;
                D_RSF:  rsf <= kc_dig;
                D_RQK:  req_key <= kc_dig[255:0];
                D_RQI:  req_iv <= kc_dig[95:0];
                D_RSK:  rsp_key <= kc_dig[255:0];
                D_RSI:  rsp_iv <= kc_dig[95:0];
                D_VD:   vd <= kc_dig;
                D_SALT: salt <= kc_dig;
                default: ms <= kc_dig;
              endcase
              ph <= '0; ih <= '0;
              if (si == last_step(opr)) begin
                run <= 1'b0; done <= 1'b1;
                if (opr == 2'd3) begin hs <= '0; salt <= '0; ms <= '0; end
              end else si <= si + 5'd1;
            end
          end
        end else if (kc_fin) begin
          wt <= 1'b1;
        end else if (kc_v) begin
          if (!ph[0] && j == 7'd103) begin ph <= ph + 2'd1; j <= '0; end
          else j <= j + 7'd1;
        end
      end
    end
  end
endmodule

// ----------------------------------------------------------------------------
// SPDM_rec: DSP0277 secured messages on the PCI DOE binding (no sequence
// number in the record, no random padding): SessionID (4) | Length (2) |
// AES-256-GCM(AppDataLength (2) | message) | MAC (16), AAD = the first six
// bytes, IV = iv XOR the 64-bit sequence number (little-endian, DSP0277 1.2).
// Keys and IVs are byte i in [8i +: 8] (as SPDM_ks gives them).
//  - unwrap (u_go): a record is taken on the in stream (at most RB = 152
//    bytes: a 128-byte message; a longer one is drained and fails), checked
//    and decrypted with the request key and sequence number; on success the
//    message comes out on the out stream and the request sequence number
//    advances. done pulses with res: 0 ok, 1 not this session (sid differs or
//    no session: drop it), 2 fails (length, MAC, AppDataLength).
//  - wrap (w_go): a message (at most 128 bytes) is taken on the in stream
//    and sent out as a record with the response key; the response sequence
//    number advances.
//  - seq_rst sets both sequence numbers to 0 (new keys); wipe also clears
//    the buffer. The buffer is cleared after every operation.
// ----------------------------------------------------------------------------
module SPDM_rec (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          ses_on,
  input  logic [31:0]   sid,
  input  logic [255:0]  rq_key,
  input  logic [95:0]   rq_iv,
  input  logic [255:0]  rs_key,
  input  logic [95:0]   rs_iv,
  input  logic          seq_rst,
  input  logic          wipe,
  input  logic          u_go,
  input  logic          w_go,
  input  logic          i_valid,
  input  logic [7:0]    i_data,
  input  logic          i_last,
  output logic          i_ready,
  output logic          o_valid,
  output logic [7:0]    o_data,
  output logic          o_last,
  input  logic          o_ready,
  output logic          busy,
  output logic          done,
  output logic [1:0]    res
);
  localparam int RB = 152;
  localparam logic [3:0] S_IDLE = 4'd0, S_URX = 4'd1, S_UCHK = 4'd2, S_AAD = 4'd3, S_TXT = 4'd4,
                         S_WAIT = 4'd5, S_UOUT = 4'd6, S_WRX = 4'd7, S_WOUT = 4'd8, S_END = 4'd9;
  logic [3:0]   st;
  logic [7:0]   b [RB];
  logic [7:0]   n, p, wp, ln;          // bytes held, read / write positions, text length
  logic         ovf, wr;               // too long; wrapping
  logic [63:0]  rq_seq, rs_seq;
  logic [127:0] tg;
  // the AES-GCM engine
  logic         g_start, g_iv, g_rdy, g_ov, g_done, g_ok, g_last;
  logic [127:0] g_in, g_out, g_tag, g_tin;
  logic [4:0]   g_bytes, g_obytes;
  logic         g_aad;
  logic [95:0]  g_ivv;
  logic [255:0] g_key;
  function automatic logic [255:0] rev32(input logic [255:0] v);
    for (int i = 0; i < 32; i++) rev32[255 - 8 * i -: 8] = v[8 * i +: 8];
  endfunction
  function automatic logic [95:0] ivx(input logic [95:0] v, input logic [63:0] q);
    // byte i of the IV XOR byte i of the sequence number, big-endian for the engine
    for (int i = 0; i < 12; i++) ivx[95 - 8 * i -: 8] = v[8 * i +: 8] ^ (i < 8 ? q[8 * i +: 8] : 8'h00);
  endfunction
  assign g_key = rev32(wr ? rs_key : rq_key);
  assign g_ivv = ivx(wr ? rs_iv : rq_iv, wr ? rs_seq : rq_seq);
  // 16 bytes of the buffer from p, big-endian
  always_comb
    for (int i = 0; i < 16; i++)
      g_in[127 - 8 * i -: 8] = (32'(p) + i < RB && 5'(i) < g_bytes) ? b[32'(p) + i] : 8'h00;
  always_comb
    for (int i = 0; i < 16; i++) g_tin[127 - 8 * i -: 8] = (32'(n) - 16 + i < RB) ? b[32'(n) - 16 + i] : 8'h00;
  wire [7:0] tend = wr ? 8'd8 + ln : n - 8'd16;           // end of the text
  wire [7:0] rem  = tend - p;
  assign g_bytes = st == S_AAD ? 5'd6 : (rem >= 8'd16 ? 5'd16 : rem[4:0]);
  assign g_aad = st == S_AAD;
  assign g_last = st == S_TXT && rem <= 8'd16;
  assign g_iv = st == S_AAD || st == S_TXT;
  /* verilator lint_off PINCONNECTEMPTY */
  AES_GCM_top #(.LEN_W(16)) u_gcm (
    .clk(clk), .rst_n(rst_n), .key256(1'b1), .decrypt(!wr), .key_sel(1'b0), .tag_len(4'd0),
    .key(g_key), .iv(g_ivv), .tag_in(g_tin), .sl_key(256'b0), .sl_valid(1'b0),
    .start(g_start), .clr(wipe), .busy(),
    .in_valid(g_iv), .in_ready(g_rdy), .in_data(g_in), .in_bytes(g_bytes),
    .in_aad(g_aad), .in_last(g_last),
    .out_valid(g_ov), .out_ready(1'b1), .out_data(g_out), .out_bytes(g_obytes), .out_last(),
    .done(g_done), .tag(g_tag), .tag_ok(g_ok), .err(), .err_code());
  /* verilator lint_on PINCONNECTEMPTY */
  assign g_start = st == S_UCHK && !(n < 8'd24 || ovf || {b[5], b[4]} != 16'(n - 8'd6) || !ses_on ||
                   {b[3], b[2], b[1], b[0]} != sid) || st == S_WRX && i_valid && i_last;
  assign busy = st != S_IDLE;
  assign i_ready = st == S_URX || st == S_WRX;
  // out stream: the message (unwrap, from byte 8) or the record (wrap: buffer, then the tag)
  wire [7:0] olen = wr ? 8'd8 + ln + 8'd16 : 8'd8 + ln;
  assign o_valid = st == S_UOUT || st == S_WOUT;
  assign o_data = (wr && p >= 8'd8 + ln) ? tg[127 - 8 * (p - 8'd8 - ln) -: 8] : b[p < 8'(RB) ? p : 8'd0];
  assign o_last = p == olen - 8'd1;
  wire [15:0] alen = {b[7], b[6]};
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_IDLE; n <= '0; p <= '0; wp <= '0; ln <= '0; ovf <= 1'b0; wr <= 1'b0; rq_seq <= '0; rs_seq <= '0;
      tg <= '0; done <= 1'b0; res <= '0;
      for (int i = 0; i < RB; i++) b[i] <= 8'h00;
    end else begin
      done <= 1'b0;
      if (seq_rst || wipe) begin rq_seq <= '0; rs_seq <= '0; end
      if (wipe) begin
        st <= S_IDLE; n <= '0; p <= '0; wp <= '0; ln <= '0; ovf <= 1'b0; wr <= 1'b0; tg <= '0;
        for (int i = 0; i < RB; i++) b[i] <= 8'h00;
      end else case (st)
        S_IDLE: begin
          n <= '0; p <= '0; ovf <= 1'b0; ln <= '0;
          if (u_go) begin st <= S_URX; wr <= 1'b0; end
          else if (w_go) begin st <= S_WRX; wr <= 1'b1; end
        end
        S_URX: if (i_valid) begin
          if (n < 8'(RB)) begin b[n] <= i_data; n <= n + 8'd1; end
          else ovf <= 1'b1;
          if (i_last) st <= S_UCHK;
        end
        S_UCHK: begin
          if (!ses_on || {b[3], b[2], b[1], b[0]} != sid) begin res <= 2'd1; st <= S_END; end
          else if (n < 8'd24 || ovf || {b[5], b[4]} != 16'(n - 8'd6)) begin res <= 2'd2; st <= S_END; end
          else begin st <= S_AAD; p <= '0; wp <= 8'd6; ln <= n - 8'd22; end
        end
        S_WRX: if (i_valid) begin
          // the core's messages in a session are at most 35 bytes (QUERY_RESP)
          b[8'd8 + n] <= i_data; n <= n + 8'd1;
          if (i_last) begin
            // header, AppDataLength
            {b[3], b[2], b[1], b[0]} <= sid;
            {b[5], b[4]} <= 16'(n) + 16'd19;
            {b[7], b[6]} <= 16'(n) + 16'd1;
            ln <= n + 8'd1;
            p <= '0; wp <= 8'd6; st <= S_AAD;
          end
        end
        S_AAD: if (g_rdy) begin st <= S_TXT; p <= 8'd6; end
        S_TXT: if (g_rdy) begin
          if (g_last) st <= S_WAIT;
          else p <= p + 8'd16;
        end
        S_WAIT: if (g_done) begin
          tg <= g_tag;
          if (wr) begin st <= S_WOUT; p <= '0; rs_seq <= rs_seq + 64'd1; end
          else if (g_ok && alen != 16'd0 && alen <= 16'(ln - 8'd2)) begin
            st <= S_UOUT; p <= 8'd8; ln <= alen[7:0]; rq_seq <= rq_seq + 64'd1;
          end else begin res <= 2'd2; st <= S_END; end
        end
        S_UOUT, S_WOUT: if (o_ready) begin
          p <= p + 8'd1;
          if (o_last) begin res <= 2'd0; st <= S_END; end
        end
        default: begin   // S_END: clear the buffer
          done <= 1'b1; st <= S_IDLE; tg <= '0;
          for (int i = 0; i < RB; i++) b[i] <= 8'h00;
        end
      endcase
      // decrypted / encrypted blocks back into the buffer
      if (!wipe && g_ov)
        for (int i = 0; i < 16; i++)
          if (5'(i) < g_obytes && 32'(wp) + i < RB) b[32'(wp) + i] <= g_out[127 - 8 * i -: 8];
      if (!wipe && g_ov) wp <= wp + 8'd16;
    end
  end
endmodule
