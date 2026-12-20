// SPDX-License-Identifier: Apache-2.0
// Trace_Buffer-specific part of tb/Trace_Buffer_apb_tb.sv. The core TB
// (tb/Trace_Buffer_tb.sv) has the reference model and the random mix; this
// part drives an ATB source and trig_in and uses the APB registers:
// - read-back of RRP, RWP, TRG, FFCR, DEPTH, reads of the RO words;
// - a capture that wraps (FULL interrupt), read out through RRD / RID and
//   compared with the beats sent (oldest first);
// - a triggered acquisition (ACQ_COMP interrupt, masked then enabled),
//   a flush on the trigger answered on afready, a flush by hand;
// - a partial write to a core word dropped with PSLVERR; ACQ_COMP is left
//   pending into reset.
logic [40:0] t_sent [0:1023];
int          t_n = 0;
bit          t_on = 0;
initial begin atvalid = 0; atdata = 0; atid = 0; atbytes = 0; afready = 0; trig_in = 0; end
// the beats the buffer takes while capturing (its CTRL and ACQCOMP decide,
// as they stand between the falling edge and the next rising edge)
bit t_take = 0;
always @(negedge PCLK) begin
  if (t_take) begin t_sent[t_n % 1024] = {atbytes, atid, atdata}; t_n++; end
  afready = afvalid && $urandom_range(0, 1);
  atvalid = t_on && $urandom_range(0, 1);
  atdata = $urandom; atid = $urandom; atbytes = $urandom;
  t_take = PRESETN && atvalid && dut.u_core.en && !dut.u_core.acq;
end

task automatic ip_func;
  int first, n0;
  rd_exp(A_DEPTH, 64); rd_exp(A_STS, 0); rd_exp(A_CTRL, 0); rd_exp(A_RID, 0);
  wr(A_RRP, '1); rd_exp(A_RRP, 63); wr(A_RRP, 0); rd_exp(A_RRP, 0);
  wr(A_RWP, '1); rd_exp(A_RWP, 63); wr(A_RWP, 0); rd_exp(A_RWP, 0);
  wr(A_TRG, '1); rd_exp(A_TRG, 127); wr(A_TRG, 0); rd_exp(A_TRG, 0);
  wr(A_FFCR, '1); rd_exp(A_FFCR, 3); wr(A_FFCR, 0); rd_exp(A_FFCR, 0);
  wr(A_STS, '1); wr(A_RRD, '1); wr(A_RID, '1); wr(A_DEPTH, 0);
  rd_exp(A_STS, 0); rd_exp(A_DEPTH, 64); rd_exp(A_FLAGS, 0);
  apb(1, A_TRG, 32'h5, 4'h1);                              // partial: dropped
  if (!rerr) fail("no PSLVERR on a partial write to TRG");
  rd_exp(A_TRG, 0);
  // ---- capture that wraps: FULL ----
  wr(A_IRQ_ENABLE, 0);
  n0 = t_n;
  t_on = 1;
  wr(A_CTRL, 1);
  while (t_n - n0 < 100) cycles(1);
  wr(A_CTRL, 0);
  cycles(2);
  t_on = 0;
  rd_exp(A_STS, 1);
  rd_exp(A_IRQ_STATUS, 32'(1) << IRQ_FULL);
  if (irq) fail("irq with FULL masked");
  wr(A_IRQ_ENABLE, 32'(1) << IRQ_FULL);
  if (!irq) fail("irq low with FULL enabled");
  wr(A_IRQ_STATUS, IRQ_ALL);
  // read out the last 64 beats, oldest first
  rd(A_RWP);
  wr(A_RRP, rdv);
  first = t_n - 64;
  for (int i = 0; i < 64; i++) begin
    rd(A_RRD);
    if (rdv !== t_sent[(first + i) % 1024][31:0]) fail($sformatf("RRD word %0d = %h", i, rdv));
    rd(A_RID);
    if (rdv !== {23'h0, t_sent[(first + i) % 1024][40:32]}) fail($sformatf("RID word %0d = %h", i, rdv));
  end
  // ---- triggered acquisition with flush on the trigger ----
  wr(A_IRQ_ENABLE, IRQ_ALL);
  wr(A_RWP, 0); wr(A_TRG, 10); wr(A_FFCR, 3);
  t_on = 1;
  wr(A_CTRL, 1);
  cycles(8);
  @(negedge PCLK) trig_in = 1;
  @(negedge PCLK) trig_in = 0;
  cycles(2);
  rd(A_STS);
  if (!rdv[1]) fail("STS.TRIGGERED not set");
  cycles(60);
  rd_exp(A_STS, 32'h6);
  if (!irq) fail("irq low with ACQ_COMP enabled");
  rd_exp(A_IRQ_STATUS, 32'(1) << IRQ_ACQ_COMP);
  wr(A_IRQ_STATUS, IRQ_ALL);
  cycles(1);
  if (irq) fail("irq after W1C");
  // flush by hand
  wr(A_FFCR, 32'h4);
  cycles(1);
  rd(A_STS);
  cycles(10);
  rd_exp(A_STS, 32'h6);
  t_on = 0;
  wr(A_CTRL, 0);
  // ACQ_COMP left pending into reset
  wr(A_IRQ_ENABLE, 0);
  wr(A_TRG, 0); wr(A_FFCR, 1);
  t_on = 1;
  wr(A_CTRL, 1);
  @(negedge PCLK) trig_in = 1;
  @(negedge PCLK) trig_in = 0;
  cycles(3);
  t_on = 0;
  rd_exp(A_IRQ_STATUS, 32'(1) << IRQ_ACQ_COMP);
endtask
