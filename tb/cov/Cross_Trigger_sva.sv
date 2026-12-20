// SPDX-License-Identifier: Apache-2.0
// Cross_Trigger: concurrent SVA and functional coverage. The checker
// rebuilds the channel events from the registered trigger inputs, INEN and
// the software levels and pulses with its own code, and checks ch_out,
// every trigger output (pulse and handshake), irq_trig, the input
// registers, the register writes, the status reads and the reset state.
`include "cov_macros.svh"
module Cross_Trigger_sva #(parameter int NTRIG = 8, parameter int NCH = 4) (
  input logic             clk, rst_n,
  input logic             wen,
  input logic [4:0]       waddr, raddr,
  input logic [31:0]      wdata,
  input logic [7:0]       rdata,
  input logic [NTRIG-1:0] trig_in, trig_out,
  input logic [NCH-1:0]   ch_in, ch_out,
  input logic             irq_trig,
  // internal state
  input logic             en,
  input logic [NCH-1:0]   app, apulse, gate, cin_q,
  input logic [NTRIG-1:0] hsk, tin_q,
  input logic [NTRIG*NCH-1:0] inen, outen
);
  `COV_CLOCKING(clk, !rst_n)

  logic [NCH-1:0]   k_loc, k_ch;
  logic [NTRIG-1:0] k_raw, k_ack;
  always_comb begin
    k_loc = '0;
    for (int c = 0; c < NCH; c++) begin
      k_loc[c] = app[c] | apulse[c];
      for (int i = 0; i < NTRIG; i++) k_loc[c] = k_loc[c] | (tin_q[i] & inen[NCH * i + c]);
    end
    k_ch = k_loc | cin_q;
    for (int j = 0; j < NTRIG; j++) begin
      k_raw[j] = 1'b0;
      for (int c = 0; c < NCH; c++) k_raw[j] = k_raw[j] | (k_ch[c] & outen[NCH * j + c]);
    end
    k_ack = (wen && waddr == 5'd1) ? wdata[NTRIG-1:0] : '0;
  end

  `SVA_NXT(a_ch_out, 1'b1, ch_out == ($past(en) ? $past(k_loc & gate) : '0))
  `SVA_NXT(a_trig_out, 1'b1,
           trig_out == ($past(en) ? (($past(trig_out) & $past(hsk) & ~$past(k_ack)) | $past(k_raw)) : '0))
  `SVA_INV(a_irq_trig, irq_trig == |(trig_out & hsk))
  `SVA_NXT(a_inputs_registered, 1'b1, tin_q == $past(trig_in) && cin_q == $past(ch_in))
  `SVA_NXT(a_apulse, 1'b1, apulse == (($past(wen) && $past(waddr) == 5'd4) ? $past(wdata[NCH-1:0]) : '0))
  `SVA_NXT(a_appset, wen && waddr == 5'd2, app == ($past(app) | $past(wdata[NCH-1:0])))
  `SVA_NXT(a_appclear, wen && waddr == 5'd3, app == ($past(app) & ~$past(wdata[NCH-1:0])))
  `SVA_NXT(a_app_hold, !(wen && (waddr == 5'd2 || waddr == 5'd3)), app == $past(app))
  `SVA_NXT(a_cfg_write, wen && waddr >= 5'd16 && 32'(waddr[2:0]) < NTRIG,
           (waddr[3] ? outen[NCH * $past(waddr[2:0]) +: NCH] : inen[NCH * $past(waddr[2:0]) +: NCH]) == $past(wdata[NCH-1:0]))
  `SVA_IMP(a_status_read, raddr inside {5'd5, 5'd6, 5'd7, 5'd8},
           rdata == (raddr == 5'd5 ? 8'(tin_q) : raddr == 5'd6 ? 8'(trig_out) : raddr == 5'd7 ? 8'(cin_q) : 8'(ch_out)))
  `SVA_IMP(a_unused_reads_zero, raddr inside {5'd1, 5'd4, [5'd13:5'd15]}, rdata == 8'h0)
  `SVA_RST(a_reset, 1'b1, trig_out == '0 && ch_out == '0 && !irq_trig && !en && gate == '1 && hsk == '0 &&
                         app == '0 && inen == '0 && outen == '0)

  // ---------------- functional coverage ----------------
  logic [NTRIG-1:0] f_tin, f_fire, f_hskfire;
  logic [NCH-1:0]   f_trigch, f_app, f_pul, f_cin, f_gated;
  int   f_ackk;
  always_ff @(posedge clk) begin
    f_tin <= tin_q;
    for (int c = 0; c < NCH; c++) begin
      f_trigch[c] <= en && |(tin_q & {NTRIG{1'b1}}) && (k_loc[c] & ~app[c] & ~apulse[c]);
      f_app[c]    <= en && app[c];
      f_pul[c]    <= en && apulse[c];
      f_cin[c]    <= en && cin_q[c] && !k_loc[c];
      f_gated[c]  <= en && k_loc[c] && !gate[c];
    end
    f_fire    <= en ? (k_raw & ~hsk) : '0;
    f_hskfire <= en ? (k_raw & hsk & ~trig_out) : '0;
    // INTACK: 0 clears a latched output, 1 a held channel keeps it, 2 on a pulse output, 3 on an idle latch
    f_ackk <= -1;
    for (int j = 0; j < NTRIG; j++)
      if (en && k_ack[j]) f_ackk <= (hsk[j] && trig_out[j] && !k_raw[j]) ? 0 : (hsk[j] && trig_out[j]) ? 1 :
                                    !hsk[j] ? 2 : 3;
  end
  covergroup cg_xtrig @(posedge clk);
    option.per_instance = 1;
    cp_ack: coverpoint f_ackk iff (f_ackk >= 0)
      { bins clears = {0}; bins held = {1}; bins pulse_out = {2}; bins idle = {3}; }
  endgroup
  cg_xtrig u_cg = new;
  // one cover per channel and per trigger (named by index: the score merges
  // generate scopes); written out for the defaults NCH = 4, NTRIG = 8
  `FC(ch_from_trigger_0, f_trigch[0 % NCH])
  `FC(ch_from_app_level_0, f_app[0 % NCH])
  `FC(ch_from_app_pulse_0, f_pul[0 % NCH])
  `FC(ch_from_matrix_only_0, f_cin[0 % NCH])
  `FC(ch_gated_0, f_gated[0 % NCH])
  `FC(ch_from_trigger_1, f_trigch[1 % NCH])
  `FC(ch_from_app_level_1, f_app[1 % NCH])
  `FC(ch_from_app_pulse_1, f_pul[1 % NCH])
  `FC(ch_from_matrix_only_1, f_cin[1 % NCH])
  `FC(ch_gated_1, f_gated[1 % NCH])
  `FC(ch_from_trigger_2, f_trigch[2 % NCH])
  `FC(ch_from_app_level_2, f_app[2 % NCH])
  `FC(ch_from_app_pulse_2, f_pul[2 % NCH])
  `FC(ch_from_matrix_only_2, f_cin[2 % NCH])
  `FC(ch_gated_2, f_gated[2 % NCH])
  `FC(ch_from_trigger_3, f_trigch[3 % NCH])
  `FC(ch_from_app_level_3, f_app[3 % NCH])
  `FC(ch_from_app_pulse_3, f_pul[3 % NCH])
  `FC(ch_from_matrix_only_3, f_cin[3 % NCH])
  `FC(ch_gated_3, f_gated[3 % NCH])
  `FC(trig_in_seen_0, f_tin[0 % NTRIG])
  `FC(pulse_output_fired_0, f_fire[0 % NTRIG])
  `FC(handshake_output_latched_0, f_hskfire[0 % NTRIG])
  `FC(trig_in_seen_1, f_tin[1 % NTRIG])
  `FC(pulse_output_fired_1, f_fire[1 % NTRIG])
  `FC(handshake_output_latched_1, f_hskfire[1 % NTRIG])
  `FC(trig_in_seen_2, f_tin[2 % NTRIG])
  `FC(pulse_output_fired_2, f_fire[2 % NTRIG])
  `FC(handshake_output_latched_2, f_hskfire[2 % NTRIG])
  `FC(trig_in_seen_3, f_tin[3 % NTRIG])
  `FC(pulse_output_fired_3, f_fire[3 % NTRIG])
  `FC(handshake_output_latched_3, f_hskfire[3 % NTRIG])
  `FC(trig_in_seen_4, f_tin[4 % NTRIG])
  `FC(pulse_output_fired_4, f_fire[4 % NTRIG])
  `FC(handshake_output_latched_4, f_hskfire[4 % NTRIG])
  `FC(trig_in_seen_5, f_tin[5 % NTRIG])
  `FC(pulse_output_fired_5, f_fire[5 % NTRIG])
  `FC(handshake_output_latched_5, f_hskfire[5 % NTRIG])
  `FC(trig_in_seen_6, f_tin[6 % NTRIG])
  `FC(pulse_output_fired_6, f_fire[6 % NTRIG])
  `FC(handshake_output_latched_6, f_hskfire[6 % NTRIG])
  `FC(trig_in_seen_7, f_tin[7 % NTRIG])
  `FC(pulse_output_fired_7, f_fire[7 % NTRIG])
  `FC(handshake_output_latched_7, f_hskfire[7 % NTRIG])
  `FC(disable_with_latched, $past(en) && !en && |(trig_out & hsk))
endmodule

bind Cross_Trigger_top Cross_Trigger_sva #(.NTRIG(NTRIG), .NCH(NCH)) u_sva (.*);
