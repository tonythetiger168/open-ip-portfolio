// SPDX-License-Identifier: Apache-2.0
// Cross_Trigger-specific part of tb/Cross_Trigger_apb_tb.sv. The core TB
// (tb/Cross_Trigger_tb.sv) has the reference model and the random mix; this
// part drives the core through the APB registers and its pins:
// - read-back of every RW word with ones and zeros, the ID words, reads of
//   the write-only words and writes to the read-only words;
// - each trigger input routed to an output through a channel, the matrix
//   input, software levels and pulses, GATE and CHOUTSTATUS;
// - a partial write to a core word dropped with PSLVERR;
// - TRIG: a handshake output latches it (masked: irq low); INTACK and W1C;
//   enabled, a second one raises irq; one is left pending into reset.
initial begin trig_in = '0; ch_in = '0; end

task automatic ip_func;
  rd_exp(A_DEVID_TRIG, 8); rd_exp(A_DEVID_CH, 4); rd_exp(A_GATE, 32'hF);
  for (int k = 0; k < 8; k++) begin
    wr(A_INEN0 + 12'(4 * k), '1);  rd_exp(A_INEN0 + 12'(4 * k), 32'hF);
    wr(A_INEN0 + 12'(4 * k), 0);   rd_exp(A_INEN0 + 12'(4 * k), 0);
    wr(A_OUTEN0 + 12'(4 * k), '1); rd_exp(A_OUTEN0 + 12'(4 * k), 32'hF);
    wr(A_OUTEN0 + 12'(4 * k), 0);  rd_exp(A_OUTEN0 + 12'(4 * k), 0);
  end
  wr(A_HSK, '1); rd_exp(A_HSK, 32'hFF); wr(A_HSK, 0); rd_exp(A_HSK, 0);
  wr(A_GATE, 0); rd_exp(A_GATE, 0); wr(A_GATE, '1); rd_exp(A_GATE, 32'hF);
  wr(A_APPSET, '1); rd_exp(A_APPCLEAR, 32'hF); wr(A_APPCLEAR, '1); rd_exp(A_APPSET, 0);
  rd_exp(A_INTACK, 0); rd_exp(A_APPPULSE, 0); rd_exp(A_FLAGS, 0);
  wr(A_TRIGINSTATUS, '1); wr(A_TRIGOUTSTATUS, '1); wr(A_CHINSTATUS, '1); wr(A_CHOUTSTATUS, '1);
  wr(A_DEVID_TRIG, 0); wr(A_DEVID_CH, 0);
  rd_exp(A_DEVID_TRIG, 8); rd_exp(A_TRIGOUTSTATUS, 0);
  apb(1, A_GATE, 0, 4'h1);                                 // partial: dropped
  if (!rerr) fail("no PSLVERR on a partial write to GATE");
  rd_exp(A_GATE, 32'hF);
  // routing: input i -> channel i % 4 -> output 7 - i
  wr(A_CTRL, 1); rd_exp(A_CTRL, 1);
  for (int i = 0; i < 8; i++) begin
    for (int k = 0; k < 8; k++) begin wr(A_INEN0 + 12'(4 * k), 0); wr(A_OUTEN0 + 12'(4 * k), 0); end
    wr(A_INEN0 + 12'(4 * i), 32'(1) << (i % 4));
    wr(A_OUTEN0 + 12'(4 * (7 - i)), 32'(1) << (i % 4));
    trig_in = 8'(1) << i;
    cycles(3);
    if (trig_out !== 8'(1) << (7 - i)) fail($sformatf("input %0d: trig_out %h", i, trig_out));
    rd_exp(A_TRIGINSTATUS, 32'(1) << i);
    rd_exp(A_TRIGOUTSTATUS, 32'(1) << (7 - i));
    rd_exp(A_CHOUTSTATUS, 32'(1) << (i % 4));
    trig_in = 0;
  end
  // matrix input, software level and pulse
  for (int k = 0; k < 8; k++) wr(A_OUTEN0 + 12'(4 * k), 32'(1) << (k % 4));
  ch_in = 4'hF; cycles(3);
  rd_exp(A_CHINSTATUS, 32'hF); rd_exp(A_TRIGOUTSTATUS, 32'hFF);
  ch_in = 0;
  wr(A_APPSET, 32'h2); cycles(2);
  rd_exp(A_CHOUTSTATUS, 32'h2); rd_exp(A_TRIGOUTSTATUS, 32'h22);
  wr(A_APPCLEAR, 32'h2);
  wr(A_APPPULSE, 32'h4);
  // TRIG interrupt: output 3 latched
  wr(A_IRQ_ENABLE, 0);
  wr(A_HSK, 32'h08);
  wr(A_APPPULSE, 32'h8);
  cycles(3);
  rd_exp(A_TRIGOUTSTATUS, 32'h08);
  rd_exp(A_IRQ_STATUS, 32'(1) << IRQ_TRIG);
  if (irq) fail("irq with TRIG masked");
  wr(A_INTACK, 32'h08); cycles(1);
  wr(A_IRQ_STATUS, IRQ_ALL); rd_exp(A_IRQ_STATUS, 0);
  wr(A_IRQ_ENABLE, IRQ_ALL);
  wr(A_APPPULSE, 32'h8);
  cycles(3);
  if (!irq) fail("irq low with TRIG enabled");
  wr(A_INTACK, 32'h08); cycles(1);
  wr(A_IRQ_STATUS, IRQ_ALL);
  cycles(1);
  if (irq) fail("irq after INTACK and W1C");
  wr(A_IRQ_ENABLE, 0);
  wr(A_APPPULSE, 32'h8);                                   // left latched into reset
  cycles(3);
  rd_exp(A_IRQ_STATUS, 32'(1) << IRQ_TRIG);
endtask
