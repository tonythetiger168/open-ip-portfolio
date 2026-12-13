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
//    while idle, never both open while busy, done a single-clock pulse that
//    ends busy.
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

  `include "lms_model.svh"
  bit           active;

  // ---------------- run tracking ----------------
  int n_done = 0;
  bit v_gap_s, v_gap_m, v_clr_busy, v_start_busy, v_hss_spk, v_q0, v_qmax;
  bit v_empty_msg, v_idle_drop;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      active <= 1'b0;
      lm_sq.delete(); lm_mq.delete();
    end else begin
      if (clr) begin
        if (busy) v_clr_busy <= 1;
        active <= 1'b0;
        lm_sq.delete(); lm_mq.delete();
      end else if (start && !busy) begin
        active <= 1'b1;
        lm_sq.delete(); lm_mq.delete();
        lm_r_L <= pk_L; lm_r_lms <= pk_lms; lm_r_ots <= pk_ots; lm_r_I <= pk_I; lm_r_T <= pk_T;
      end else begin
        if (start && busy) v_start_busy <= 1;
        if (busy && s_valid && s_ready) lm_sq.push_back(s_data);
        if (busy && m_valid && m_ready) lm_mq.push_back({m_last, m_nb, m_data});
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
      lm_model();
      res_ok <= ok == lm_e_ok && int'(err_code) == lm_e_code && int'(err_lvl) == lm_e_lvl;
      used_ok <= lm_sq.size() == lm_e_used && lm_mq.size() == lm_e_mused;
      if (!(ok == lm_e_ok && int'(err_code) == lm_e_code && int'(err_lvl) == lm_e_lvl))
        $display("LMS model: ok %0d code %0d lvl %0d, expected %0d %0d %0d", ok, err_code, err_lvl, lm_e_ok, lm_e_code, lm_e_lvl);
      if (!(lm_sq.size() == lm_e_used && lm_mq.size() == lm_e_mused))
        $display("LMS model: took %0d / %0d words, expected %0d / %0d", lm_sq.size(), lm_mq.size(), lm_e_used, lm_e_mused);
      n_done++;
      if (lm_e_ok && lm_r_L > 1) v_hss_spk <= 1;
      if (lm_e_ok && lm_r_L == 1 && lm_sq.size() > 1 && lm_sq[1] == 0) v_q0 <= 1;
      if (lm_e_ok && lm_r_L == 1 && lm_sq.size() > 1 && lm_sq[1] == (1 << lm_lms_h(lm_r_lms)) - 1) v_qmax <= 1;
      if (lm_e_ok && lm_c_mlen == 0) v_empty_msg <= 1;
      s_code <= lm_e_code; s_lvl <= lm_e_lvl;
      s_L <= lm_e_ok ? int'(lm_r_L) : -1;
      s_nb <= (lm_e_ok && lm_mq.size() > 0) ? int'(lm_mq[lm_mq.size() - 1][34:32]) : -1;
      for (int k = 0; k < 8; k++) if (lm_c_lmst[k] >= 0) tq.push_back({32'(lm_c_lmst[k]), 32'(lm_c_otst[k])});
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
