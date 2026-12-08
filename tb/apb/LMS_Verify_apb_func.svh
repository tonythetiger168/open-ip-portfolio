// SPDX-License-Identifier: Apache-2.0
// LMS_Verify-specific part of tb/LMS_Verify_apb_tb.sv: whole verifications
// through the registers, with records of tb/LMS_Verify_vec.hex (see
// tb/LMS_Verify_tb.sv for the format): a valid one-level signature with a
// short last message word (3 bytes), the 8-level HSS signature, an HSS
// signature with a corrupted message (root mismatch at level 1), a bad
// public key, and a run aborted by CMD.clr then repeated. The driver writes
// SIG and MSG whenever their holding registers are free and stops at
// IRQ_STATUS.DONE. Then the interrupts masked, and SIG / MSG written while
// full (OVF) at points where the core does not take them.
localparam int LV_VMAX = 200000;
logic [31:0] lv_vec [0:LV_VMAX-1];

task automatic lv_run(input int at, input int clr_after, output logic [31:0] st);
  int ns, nm, si, mi, k;
  logic [31:0] f, irqs;
  ns = lv_vec[at]; nm = lv_vec[at + 1];
  wr(A_PK_LEVELS, lv_vec[at + 3]);
  wr(A_PK_LMS, lv_vec[at + 4]);
  wr(A_PK_OTS, lv_vec[at + 5]);
  for (int j = 0; j < 4; j++) wr(A_PK_I3 - 12'(4 * j), lv_vec[at + 6 + j]);
  for (int j = 0; j < 8; j++) wr(A_PK_T7 - 12'(4 * j), lv_vec[at + 10 + j]);
  wr(A_IRQ_STATUS, IRQ_ALL);
  wr(A_CMD, 32'h1);
  si = 0; mi = 0; k = 0;
  irqs = 0;
  while (!irqs[IRQ_DONE] && k < 100000) begin
    rd(A_FLAGS); f = rdv;
    if (!f[FLAG_SIG_FULL] && si < ns) begin wr(A_SIG, lv_vec[at + 18 + si]); si++; end
    if (!f[FLAG_MSG_FULL] && mi < nm) begin
      wr(A_MSG0, lv_vec[at + 18 + ns + 2 * mi]);
      wr(A_MSG1, {lv_vec[at + 18 + ns + 2 * mi + 1][4], lv_vec[at + 18 + ns + 2 * mi + 1][2:0]});
      mi++;
    end
    if (si == ns && mi == nm || f[FLAG_SIG_FULL] && f[FLAG_MSG_FULL]) cycles(200);
    rd(A_IRQ_STATUS); irqs = rdv;
    k++;
    if (clr_after != 0 && si == clr_after) begin
      wr(A_CMD, 32'h2);
      rd(A_STATUS);
      if (rdv[0]) fail("busy after CMD.clr");
      cycles(5);
      st = rdv;
      return;
    end
  end
  if (!irqs[IRQ_DONE]) fail("verification did not finish");
  if (irq !== 1'b1) fail("irq low with DONE set");
  cycles(5);
  rd(A_FLAGS);
  if (rdv[1:0] != 2'b00) fail("holding registers not drained after DONE");
  rd(A_STATUS); st = rdv;
  wr(A_IRQ_STATUS, IRQ_ALL);
endtask

task automatic ip_func;
  int p, ns, nm, at_ok, at_bad, at_pk, at_l8;
  logic [31:0] st, e;
  if ($fopen("tb/LMS_Verify_vec.hex", "r") != 0) $readmemh("tb/LMS_Verify_vec.hex", lv_vec);
  else if ($fopen("../tb/LMS_Verify_vec.hex", "r") != 0) $readmemh("../tb/LMS_Verify_vec.hex", lv_vec);
  else $readmemh("../../../../tb/LMS_Verify_vec.hex", lv_vec);
  if (lv_vec[0] === 32'hx) begin $display("TEST FAILED: tb/LMS_Verify_vec.hex not found"); $finish; end
  at_ok = -1; at_bad = -1; at_pk = -1; at_l8 = -1;
  p = 0;
  while (lv_vec[p] !== 32'hFFFF_FFFF) begin
    ns = lv_vec[p]; nm = lv_vec[p + 1]; e = lv_vec[p + 2];
    if (at_ok < 0 && e[8] && lv_vec[p + 3] == 1 && ns < 1200 && nm >= 2 && lv_vec[p + 5] == 2
        && lv_vec[p + 18 + ns + 2 * nm - 1][2:0] == 3'd3) at_ok = p;
    if (at_l8 < 0 && e[11:0] == 12'h107) at_l8 = p;
    if (at_bad < 0 && e[11:0] == 12'h071) at_bad = p;
    if (at_pk < 0 && e[11:0] == 12'h010) at_pk = p;
    p = p + 18 + ns + 2 * nm;
  end
  if (at_ok < 0 || at_bad < 0 || at_pk < 0 || at_l8 < 0) fail("vector records not found");
  wr(A_IRQ_ENABLE, IRQ_ALL);
  rd_exp(A_STATUS, 32'h0);
  // valid: busy 0, ok 1, code 0, level 0
  lv_run(at_ok, 0, st);
  if (st[7:0] !== 8'h02) fail($sformatf("valid signature: STATUS %h", st));
  // HSS with 8 levels: valid, err_lvl 7
  lv_run(at_l8, 0, st);
  if (st[7:0] !== {3'd7, 3'd0, 2'b10}) fail($sformatf("8 levels: STATUS %h", st));
  // HSS, corrupted message: root mismatch at level 1
  lv_run(at_bad, 0, st);
  if (st[7:0] !== {3'd1, 3'd7, 2'b00}) fail($sformatf("corrupted message: STATUS %h", st));
  // bad public key
  lv_run(at_pk, 0, st);
  if (st[7:0] !== {3'd0, 3'd1, 2'b00}) fail($sformatf("bad public key: STATUS %h", st));
  // abort with CMD.clr in the middle of y, then the same signature again
  lv_run(at_ok, 300, st);
  if (st[7:0] !== 8'h00) fail($sformatf("after clr: STATUS %h", st));
  lv_run(at_ok, 0, st);
  if (st[7:0] !== 8'h02) fail($sformatf("valid signature after clr: STATUS %h", st));
  // overflow: right after start the core waits for Nspk, so MSG stays full;
  // a second MSG word is dropped (MSG_OVF). Then Nspk = 5 with L = 1 fails
  // at once; in IDLE the core drains MSG. SIG: the core is in the chains of
  // a valid signature (no SIG word taken for a while) after its y[0] words.
  wr(A_IRQ_ENABLE, 32'h0);
  wr(A_IRQ_STATUS, IRQ_ALL);
  wr(A_PK_LEVELS, 32'd1); wr(A_PK_LMS, 32'h5); wr(A_PK_OTS, 32'h2);
  wr(A_CMD, 32'h1);
  wr(A_MSG0, 32'h1234_5678); wr(A_MSG1, 32'h0B);
  wr(A_MSG0, 32'h9ABC_DEF0); wr(A_MSG1, 32'h0B);
  rd(A_IRQ_STATUS);
  if (!rdv[IRQ_MSG_OVF] || rdv[IRQ_MSG_DONE]) fail($sformatf("MSG overflow: IRQ_STATUS %h", rdv));
  if (irq !== 1'b0) fail("irq with every source masked");
  wr(A_IRQ_ENABLE, 32'h1 << IRQ_MSG_OVF);
  if (irq !== 1'b1) fail("irq low with MSG_OVF set and enabled");
  wr(A_IRQ_ENABLE, 32'h0);
  wr(A_SIG, 32'd5);
  cycles(20);
  rd(A_IRQ_STATUS);
  if (!rdv[IRQ_DONE] || !rdv[IRQ_SIG_DONE] || !rdv[IRQ_MSG_DONE]) fail($sformatf("Nspk refused: IRQ_STATUS %h", rdv));
  if (irq !== 1'b0) fail("irq with every source masked");
  rd(A_STATUS);
  if (rdv[7:0] !== {3'd0, 3'd2, 2'b00}) fail($sformatf("Nspk refused: STATUS %h", rdv));
  wr(A_IRQ_STATUS, IRQ_ALL);
  wr(A_IRQ_ENABLE, IRQ_ALL);
  begin
    int ns_ok;
    ns_ok = lv_vec[at_ok];
    for (int j = 0; j < 6; j++) wr(A_PK_I3 - 12'(4 * (j % 4)), lv_vec[at_ok + 6 + j % 4]);
    wr(A_PK_LEVELS, lv_vec[at_ok + 3]); wr(A_PK_LMS, lv_vec[at_ok + 4]); wr(A_PK_OTS, lv_vec[at_ok + 5]);
    wr(A_CMD, 32'h1);
    // Nspk, q, type, C (11 words), then the message would come: feed it all
    for (int j = 0; j < 11; j++) begin poll(A_FLAGS, 32'h1, 32'h0, 100); wr(A_SIG, lv_vec[at_ok + 18 + j]); end
    for (int j = 0; j < lv_vec[at_ok + 1]; j++) begin
      poll(A_FLAGS, 32'h2, 32'h0, 100);
      wr(A_MSG0, lv_vec[at_ok + 18 + ns_ok + 2 * j]);
      wr(A_MSG1, {lv_vec[at_ok + 18 + ns_ok + 2 * j + 1][4], lv_vec[at_ok + 18 + ns_ok + 2 * j + 1][2:0]});
    end
    // y[0] (8 words): the core then runs chain 0 and takes no SIG word
    for (int j = 11; j < 19; j++) begin poll(A_FLAGS, 32'h1, 32'h0, 2000); wr(A_SIG, lv_vec[at_ok + 18 + j]); end
    wr(A_SIG, lv_vec[at_ok + 18 + 19]);
    wr(A_SIG, 32'hDEAD_BEEF);                             // while full: dropped
    rd(A_IRQ_STATUS);
    if (!rdv[IRQ_SIG_OVF]) fail($sformatf("SIG overflow: IRQ_STATUS %h", rdv));
    if (irq !== 1'b1) fail("irq low with SIG_OVF set and enabled");
    wr(A_IRQ_ENABLE, 32'h0);
    if (irq !== 1'b0) fail("irq with SIG_OVF masked");
    wr(A_IRQ_ENABLE, IRQ_ALL);
    wr(A_CMD, 32'h2);                                     // abandon it
  end
  // leave DONE pending: the reset that follows must clear it
  wr(A_IRQ_STATUS, IRQ_ALL);
  wr(A_PK_LEVELS, 32'd0);
  wr(A_CMD, 32'h1);
  cycles(5);
  rd(A_IRQ_STATUS);
  if (!rdv[IRQ_DONE]) fail("bad key: no DONE");
endtask
