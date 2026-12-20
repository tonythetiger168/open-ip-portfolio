// SPDX-License-Identifier: Apache-2.0
// Interrupt_Controller-specific part of tb/Interrupt_Controller_apb_tb.sv.
// The core TB (tb/Interrupt_Controller_tb.sv) has the reference model and
// the random mix; this part drives the core through the APB registers:
// - every RW word written with ones and zeros and read back, TYPE, the
//   reserved bits of PRIO, CFG and the CPU registers;
// - every peripheral line raised and acknowledged by alternating CPUs,
//   every SGI sent to each CPU, a preemption and the running priority;
// - a partial write to a core word dropped with PSLVERR;
// - EOI_ERR: a wrong EOI latches it (masked: irq low); W1C; enabled, a
//   second wrong EOI raises irq; W1C; one is left pending into reset.
initial irq_in = '0;

function automatic logic [11:0] creg(input int c, input int off);
  creg = (c == 0 ? A_C0_CTRL : A_C1_CTRL) + 12'(4 * off);
endfunction

task automatic ip_func;
  logic [31:0] v;
  // ---- read-back of every RW word ----
  rd_exp(A_TYPE, 32'h0000_4220);
  for (int k = 0; k < 8; k++) begin
    wr(A_PRIO0 + 12'(4 * k), '1);    rd_exp(A_PRIO0 + 12'(4 * k), 32'hF0F0_F0F0);
    wr(A_PRIO0 + 12'(4 * k), 0);     rd_exp(A_PRIO0 + 12'(4 * k), 0);
    wr(A_TARGET0 + 12'(4 * k), '1);  rd_exp(A_TARGET0 + 12'(4 * k), 32'h0303_0303);
    wr(A_TARGET0 + 12'(4 * k), 0);   rd_exp(A_TARGET0 + 12'(4 * k), 0);
  end
  wr(A_CFG, '1); rd_exp(A_CFG, '1); wr(A_CFG, 0); rd_exp(A_CFG, 32'hFF);
  wr(A_ISENABLE, '1); rd_exp(A_ICENABLE, '1); wr(A_ICENABLE, '1); rd_exp(A_ISENABLE, 0);
  wr(A_ISPEND, '1); rd_exp(A_ICPEND, '1); wr(A_ICPEND, '1); rd_exp(A_ISPEND, 0);
  rd_exp(A_ACTIVE, 0);
  for (int c = 0; c < 2; c++) begin
    wr(creg(c, 1), '1); rd_exp(creg(c, 1), 32'hF0);
    wr(creg(c, 0), '1); rd_exp(creg(c, 0), 1);
    rd_exp(creg(c, 2), 1023); rd_exp(creg(c, 4), 32'hFF); rd_exp(creg(c, 5), 1023);
  end
  // write-only words read 0; writes to read-only words are ignored
  rd_exp(A_SGIR, 0); rd_exp(A_C0_EOIR, 0); rd_exp(A_C1_EOIR, 0); rd_exp(A_FLAGS, 0);
  wr(A_TYPE, 0); rd_exp(A_TYPE, 32'h0000_4220);
  for (int c = 0; c < 2; c++) begin
    wr(creg(c, 2), '1); wr(creg(c, 4), 0); wr(creg(c, 5), 0);
    rd_exp(creg(c, 2), 1023); rd_exp(creg(c, 4), 32'hFF);
  end
  apb(1, A_PRIO0, '1, 4'h3);                               // partial: dropped
  if (!rerr) fail("no PSLVERR on a partial write to PRIO0");
  rd_exp(A_PRIO0, 0);
  // ---- peripheral lines, alternating CPUs ----
  wr(A_CTRL, 1); rd_exp(A_CTRL, 1);
  wr(A_ISENABLE, '1);
  wr(A_CFG, 32'hAAAA_AA00);                                // odd IDs edge, even level
  for (int k = 2; k < 8; k++) wr(A_TARGET0 + 12'(4 * k), 32'h0201_0201);
  for (int k = 2; k < 8; k++) wr(A_PRIO0 + 12'(4 * k), 32'h3070_50A0);
  for (int i = 0; i < 24; i++) begin
    irq_in[i] = 1;
    cycles(4);
    if (irq_out !== 2'(1 << (i % 2))) fail($sformatf("line %0d: irq_out %b", i, irq_out));
    rd_exp(creg(i % 2, 5), i + 8);
    rd_exp(creg(i % 2, 2), i + 8);
    rd_exp(A_ACTIVE, 32'(1) << (i + 8));
    irq_in[i] = 0;
    wr(creg(i % 2, 3), i + 8);
    rd_exp(A_ACTIVE, 0);
  end
  // ---- SGIs to each CPU, preemption ----
  wr(A_PRIO0, 32'h1020_3040); wr(A_PRIO1, 32'h5060_7080);
  for (int c = 0; c < 2; c++)
    for (int s = 0; s < 8; s++) begin
      wr(A_SGIR, {8'h0, 6'h0, 2'(1 << c), 13'h0, 3'(s)});
      cycles(2);
      rd_exp(creg(c, 2), s);
      wr(creg(c, 3), s);
    end
  wr(A_SGIR, {16'h01, 16'd0});                             // SGI 0 (priority 4)
  cycles(2);
  rd_exp(creg(0, 2), 0);
  wr(A_SGIR, {16'h01, 16'd3});                             // SGI 3 (priority 1): preempts
  cycles(2);
  if (!irq_out[0]) fail("no preemption");
  rd_exp(creg(0, 2), 3);
  rd_exp(creg(0, 4), 32'h10);
  wr(creg(0, 3), 3); wr(creg(0, 3), 0);
  rd_exp(creg(0, 4), 32'hFF);
  // ---- EOI_ERR ----
  wr(A_IRQ_ENABLE, 0);
  wr(creg(1, 3), 32'h3FF);                                 // not an active ID
  cycles(2);
  rd_exp(A_IRQ_STATUS, 32'(1) << IRQ_EOI_ERR);
  if (irq) fail("irq with EOI_ERR masked");
  wr(A_IRQ_STATUS, IRQ_ALL); rd_exp(A_IRQ_STATUS, 0);
  wr(A_IRQ_ENABLE, IRQ_ALL);
  wr(creg(0, 3), 32'h0000_0005);
  cycles(2);
  if (!irq) fail("irq low with EOI_ERR enabled");
  wr(A_IRQ_STATUS, IRQ_ALL);
  cycles(1);
  if (irq) fail("irq after W1C");
  wr(A_IRQ_ENABLE, 0);
  wr(creg(0, 3), 32'h0000_0007);                           // left pending into reset
  // wdata high bits: a reserved write with all ones
  wr(A_ACTIVE, '1); rd_exp(A_ACTIVE, 0);
endtask
