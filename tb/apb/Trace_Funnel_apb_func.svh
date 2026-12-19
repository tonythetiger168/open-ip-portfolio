// SPDX-License-Identifier: Apache-2.0
// Trace_Funnel-specific part of tb/Trace_Funnel_apb_tb.sv. The core TB
// (tb/Trace_Funnel_tb.sv) has the arbiter model and the random mix; this
// part configures the funnel through CTRL / PRIORITY and drives its pins:
// - four ATB sources (beats held until accepted) and a sink; for each
//   priority setting the sources' streams are checked in order at the
//   master port, and STATUS.grant / busy are read during a stall;
// - flushes through m_afvalid / s_afready, STATUS.flushing;
// - FLUSH_DONE: a flush latches it (masked: irq low); W1C; enabled, a
//   second flush raises irq; W1C; one is left pending into reset.
logic [3:0]  f_want = 0, f_acc = 0;
int          f_rdy = 100;
bit          f_ans = 1;                   // sources answer flushes
logic [40:0] f_q [0:4*256-1];
int          f_h [0:3], f_t [0:3];
initial begin
  s_atvalid = 0; s_atdata = 0; s_atid = 0; s_atbytes = 0; s_afready = 0;
  m_atready = 0; m_afvalid = 0;
  for (int i = 0; i < 4; i++) begin f_h[i] = 0; f_t[i] = 0; end
end
always @(posedge PCLK) f_acc <= s_atvalid & s_atready;
always @(negedge PCLK) begin
  m_atready = ($urandom_range(0, 99) < f_rdy);
  s_afready = f_ans ? s_afvalid : 4'h0;
  for (int i = 0; i < 4; i++)
    if (!s_atvalid[i] || f_acc[i]) begin
      if (f_want[i] && $urandom_range(0, 1)) begin
        logic [40:0] b;
        b = {2'($urandom), 7'($urandom), 32'($urandom)};
        {s_atbytes[2 * i +: 2], s_atid[7 * i +: 7], s_atdata[32 * i +: 32]} = b;
        s_atvalid[i] = 1;
        f_q[256 * i + f_t[i] % 256] = b; f_t[i]++;
      end else s_atvalid[i] = 0;
    end
end
always @(posedge PCLK) if (PRESETN && m_atvalid && m_atready) begin : f_sb
  int p;
  p = dut.u_core.grant;
  if (f_h[p] == f_t[p]) fail("funnel: beat from an idle port");
  else if (f_q[256 * p + f_h[p] % 256] !== {m_atbytes, m_atid, m_atdata}) fail("funnel: beat out of order");
  f_h[p]++;
end

task automatic f_drain;
  int k;
  f_want = 0; k = 0;
  while (s_atvalid != 0 && k < 1000) begin cycles(1); k++; end
  cycles(3);
endtask
task automatic f_flush;
  int k;
  m_afvalid = 1; cycles(2); m_afvalid = 0; k = 0;
  while (dut.u_core.flushing && k < 100) begin cycles(1); k++; end
  if (dut.u_core.flushing) fail("flush did not complete");
  cycles(2);
endtask

task automatic ip_func;
  rd_exp(A_CTRL, 32'h30); rd_exp(A_PRIORITY, 0); rd_exp(A_STATUS, 0);
  rw_test(A_CTRL, 32'hFF, 32'h30);
  rw_test(A_PRIORITY, 32'hFFF, 0);
  wr(A_STATUS, '1); rd_exp(A_STATUS, 0); rd_exp(A_FLAGS, 0);
  // traffic under several priority settings and hold times
  for (int r = 0; r < 6; r++) begin
    wr(A_CTRL, {24'h0, 4'(r * 3), 4'hF});
    wr(A_PRIORITY, (r == 0) ? 32'h0 : (r == 1) ? 32'hFFF : 32'($urandom));
    f_rdy = (r % 2) ? 40 : 100;
    f_want = 4'hF;
    cycles(150);
    f_drain();
  end
  // a stall: STATUS shows the grant and busy
  wr(A_PRIORITY, {3'd0, 3'd7, 3'd7, 3'd7});                  // port 3 first
  f_rdy = 0; f_want = 4'b1000;
  cycles(5);
  rd_exp(A_STATUS, 32'h7);
  f_rdy = 100; f_drain();
  for (int i = 0; i < 4; i++) if (f_h[i] != f_t[i]) fail($sformatf("funnel: port %0d beats never accepted", i));
  // flushes and FLUSH_DONE
  wr(A_IRQ_ENABLE, 0);
  f_ans = 0;
  m_afvalid = 1; cycles(2); m_afvalid = 0;
  rd(A_STATUS);
  if (!rdv[3]) fail("STATUS.flushing low during a flush");
  f_ans = 1;
  cycles(3);
  rd_exp(A_IRQ_STATUS, 32'(1) << IRQ_FLUSH_DONE);
  if (irq) fail("irq with FLUSH_DONE masked");
  wr(A_IRQ_STATUS, IRQ_ALL); rd_exp(A_IRQ_STATUS, 0);
  wr(A_IRQ_ENABLE, IRQ_ALL);
  f_flush();
  if (!irq) fail("irq low with FLUSH_DONE enabled");
  wr(A_IRQ_STATUS, IRQ_ALL);
  cycles(1);
  if (irq) fail("irq after W1C");
  wr(A_IRQ_ENABLE, 0);
  f_flush();                                                // left pending into reset
  wr(A_CTRL, 32'h30);
endtask
