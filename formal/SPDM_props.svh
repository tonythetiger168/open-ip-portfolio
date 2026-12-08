// SPDX-License-Identifier: Apache-2.0
// Formal properties of SPDM_top (included at the end of the module under
// `ifdef FORMAL; run with scripts/formal/run_formal.sh SPDM). Every input is
// free after the first clock: request bytes and lengths, commands, clr,
// random words, secured-message flags and back-pressure come in any order,
// and the cut engines (SHA3 transcripts, the session sponge, the key
// schedule, the record layer, ML-DSA and ML-KEM) answer anything at any time,
// except that the record layer drops records while there is no session (the
// one assumption below). Each property is a wire (fa_*)
// with its own assertion, so a counterexample shows which one failed.
  logic f_done = 1'b0;                   // past the first clock (reset)
  wire  f_init = !f_done;
  always @(posedge clk) f_done <= 1'b1;
  always @(*) if (f_init) assume (!rst_n);
  // the record layer is cut: it keeps its contract of dropping every secured
  // record while there is no session (checked in simulation by a_drop_*)
  always @(*) if (st == S_SRX && rc_done && ses == 2'd0) assume (rc_res == 2'd1);

  wire f_chk = !f_init && rst_n;
  wire f_sign = st == S_FIN || st == S_MW || st == S_SG || st == S_SIGO || st == S_RPL;
  wire f_km   = km_prog || km_go || km_stop;
  wire f_kg   = st == S_KG || st == S_KGW || st == S_KGZ;
  function automatic logic f_code(input logic [7:0] c);
    f_code = c == 8'h00 || c == E_INV || c == E_UNEXP || c == E_UNSPEC || c == E_DEC || c == E_UNSUP ||
             c == E_LIMIT || c == E_SREQ || c == E_BIG || c == E_VER;
  endfunction
  // the control state, the segment and the response kind are legal ones
  wire fa_state = st <= S_CLR && seg <= G_VD && (st != S_OUT || seg_en[seg]) && ses != 2'd3;
  // a request is taken only when idle or receiving; a response byte is offered
  // only from the response states, and never while a request is taken; a
  // secured response comes only out of the record layer
  wire fa_rq    = !rq_ready || st == S_IDLE || st == S_RX || st == S_SRX;
  wire fa_rs    = !rs_valid || st == S_OUT && !ins || st == S_SIGO || st == S_WO;
  wire fa_sec   = rs_sec == (st == S_WO) && (!rc_ugo || st == S_IDLE && rq_sec);
  wire fa_excl  = !(rq_ready && rs_valid) && !(rs_valid && pk_valid) && !(rn_ready && rs_valid);
  // the public key goes out only in S_PK and only with a key
  wire fa_pk    = !pk_valid || st == S_PK && key_ok;
  // random words are taken only for a nonce / signing randomness
  wire fa_rn    = !rn_ready || st == S_RN;
  // ML-DSA starts only to sign or for KeyGen; signing only with a key
  wire fa_ml    = !ml_start || st == S_SG && key_ok || st == S_KGW;
  // ML-KEM Encaps only for KEY_EXCHANGE, with a KEM negotiated
  wire fa_kem   = !ek_start || st == S_KEM && rt == R_KEX && kemsel != 2'd0;
  // a signing sequence belongs to CHALLENGE_AUTH, a signed MEASUREMENTS or KEY_EXCHANGE_RSP, with a key
  wire fa_sign  = !f_sign || sgn && key_ok && (rt == R_CHAL || rt == R_MEAS || rt == R_KEX);
  wire fa_sgn   = !sgn || rt == R_CHAL && sg_cm == SG_CHAL || rt == R_MEAS && sg_cm == SG_MEAS ||
                  rt == R_KEX && sg_cm == SG_KEX;
  // the encapsulation key streams only for a 1.4 KEY_EXCHANGE with a KEM negotiated
  wire fa_kst   = !kst || conn == 2'd3 && v14 && kemsel != 2'd0;
  // IDE key port: a command only from a secured request in an established
  // session (one clock after the decision), the key only with km_prog
  wire fa_km    = (!f_km || ins && ses == 2'd2 && st == S_OUT) &&
                  !(km_prog && km_go) && !(km_prog && km_stop) && !(km_go && km_stop) &&
                  (km_prog || km_key == '0);
  // no session ID without a session; a session only on a 1.4 connection
  wire fa_ses   = (ses != 2'd0 || ses_id == '0) && (ses == 2'd0 || conn == 2'd3 && v14);
  // there is no key while KeyGen runs
  wire fa_kg    = !f_kg || !key_ok;
  // negotiated algorithms only once ALGORITHMS was sent
  wire fa_alg   = conn == 2'd3 || !hash_ok && !asym_ok && !meas_ok && kemsel == 2'd0 && !aead_ok && !ksch_ok;
  // only the ERROR codes of the design are ever chosen or reported
  wire fa_err   = f_code(d_err) && f_code(d_serr) && f_code(e_code) && f_code(err_code) && (!is_err || e_code != 8'h00);
  // the done / error / KeyGen pulses: an ERROR is a response; one kind per clock
  wire fa_flags = (!rsp_err || rsp_done) && !(rsp_done && kg_done) && !(rsp_drop && (rsp_done || rs_valid));
  // a request cut by clr is drained only while idle (or wiping again)
  wire fa_drain = !drain || st == S_IDLE || st == S_CLR;
  // a request being decoded holds at least one byte, unless it came in a
  // secured message (an empty or undecryptable record is decoded to an error)
  wire fa_dec   = st != S_DEC || rq_n != 8'd0 || ins;
  always @(*) if (f_chk) assert (fa_state);
  always @(*) if (f_chk) assert (fa_rq);
  always @(*) if (f_chk) assert (fa_rs);
  always @(*) if (f_chk) assert (fa_sec);
  always @(*) if (f_chk) assert (fa_kem);
  always @(*) if (f_chk) assert (fa_kst);
  always @(*) if (f_chk) assert (fa_km);
  always @(*) if (f_chk) assert (fa_ses);
  always @(*) if (f_chk) assert (fa_excl);
  always @(*) if (f_chk) assert (fa_pk);
  always @(*) if (f_chk) assert (fa_rn);
  always @(*) if (f_chk) assert (fa_ml);
  always @(*) if (f_chk) assert (fa_sign);
  always @(*) if (f_chk) assert (fa_sgn);
  always @(*) if (f_chk) assert (fa_kg);
  always @(*) if (f_chk) assert (fa_alg);
  always @(*) if (f_chk) assert (fa_err);
  always @(*) if (f_chk) assert (fa_flags);
  always @(*) if (f_chk) assert (fa_drain);
  always @(*) if (f_chk) assert (fa_dec);
