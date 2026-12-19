// SPDX-License-Identifier: Apache-2.0
// Trace_Buffer_tb: self-checking testbench. A reference model of the trace
// buffer (RAM, write and read pointers, FULL, trigger counter, ACQCOMP,
// flush) runs on the same ATB beats, triggers and register accesses; every
// register read, atready, afvalid, acq_comp and full_evt are compared with
// it every clock. Directed tests: reset values, register read-back, a
// capture without trigger that wraps (FULL, read-out of the whole buffer
// oldest first), stop after TRG words for TRG = 0, 1, 5 and DEPTH, a
// trigger while not capturing and a second trigger (both ignored: negative
// checks), flush on trigger and by hand, beats dropped after ACQCOMP and
// while disabled, re-enable clearing the flags, RWP write clearing FULL,
// and a reset. Then a long random mix.
`timescale 1ns/1ps
module Trace_Buffer_tb;
  localparam int DEPTH = 64, AW = 6;
  logic        clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  logic        wen = 1'b0, ren = 1'b0;
  logic [3:0]  waddr = '0, raddr = '0;
  logic [31:0] wdata = '0, rdata;
  logic        atvalid = 1'b0, atready, afvalid, afready = 1'b0, trig_in = 1'b0, acq_comp, full_evt;
  logic [31:0] atdata = '0;
  logic [6:0]  atid = '0;
  logic [1:0]  atbytes = '0;

  Trace_Buffer_top #(.DEPTH(DEPTH)) u_dut (.*);

  int errors = 0;
  task automatic fail(input string m);
    $display("ERROR @%0t: %s", $time, m); errors++;
  endtask

  // ---------------- reference model ----------------
  logic [40:0] mm [0:DEPTH-1];
  bit       m_en, m_full, m_trg_d, m_acq, m_stop, m_fl, m_tq, m_afv, m_acqp, m_fullp;
  int       m_rwp, m_rrp, m_trg, m_cnt;
  bit [8:0] m_rid;
  function automatic logic [31:0] m_read(input int a);
    case (a)
      0: m_read = m_en;
      1: m_read = {m_afv, m_acq, m_trg_d, m_full};
      2: m_read = mm[m_rrp][31:0];
      3: m_read = m_rid;
      4: m_read = m_rrp;
      5: m_read = m_rwp;
      6: m_read = m_trg;
      7: m_read = {m_fl, m_stop};
      8: m_read = DEPTH;
      default: m_read = 0;
    endcase
  endfunction
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_en = 0; m_full = 0; m_trg_d = 0; m_acq = 0; m_stop = 0; m_fl = 0; m_tq = 0; m_afv = 0;
      m_acqp = 0; m_fullp = 0; m_rwp = 0; m_rrp = 0; m_trg = 0; m_cnt = 0; m_rid = 0;
    end else begin
      bit cap, beat, tev, done, fgo;
      cap = m_en && !m_acq;
      beat = cap && atvalid;
      tev = cap && !m_trg_d && trig_in && !m_tq;
      done = m_stop && ((tev && m_trg == 0) || (m_trg_d && beat && m_cnt == 1));
      fgo = (tev && m_fl) || (wen && waddr == 7 && wdata[2]);
      m_acqp = done;
      m_fullp = beat && m_rwp == DEPTH - 1 && !m_full;
      if (ren && raddr == 2) begin
        m_rid = mm[m_rrp][40:32];
        m_rrp = (m_rrp + 1) % DEPTH;
      end
      if (beat) begin
        mm[m_rwp] = {atbytes, atid, atdata};
        if (m_rwp == DEPTH - 1) m_full = 1;
        m_rwp = (m_rwp + 1) % DEPTH;
      end
      if (tev) begin m_trg_d = 1; m_cnt = m_trg; end
      else if (m_trg_d && beat && m_cnt != 0) m_cnt--;
      if (done) m_acq = 1;
      if (m_afv && afready) m_afv = 0;
      else if (fgo) m_afv = 1;
      if (wen) begin
        case (waddr)
          0: begin
               if (wdata[0] && !m_en) begin m_full = 0; m_trg_d = 0; m_acq = 0; end
               m_en = wdata[0];
             end
          4: m_rrp = wdata[AW-1:0];
          5: begin m_rwp = wdata[AW-1:0]; m_full = 0; end
          6: m_trg = wdata[AW:0];
          7: begin m_stop = wdata[0]; m_fl = wdata[1]; end
          default: ;
        endcase
      end
      m_tq = trig_in;
    end
  end
  int nchk = 0, nbeats = 0, nacq = 0, nfull = 0, nrrd = 0;
  always @(negedge clk) if (rst_n) begin
    #2;
    nchk++;
    if (atready !== 1'b1) fail("atready low");
    if (afvalid !== m_afv) fail($sformatf("afvalid %b, model %b", afvalid, m_afv));
    if (acq_comp !== m_acqp) fail($sformatf("acq_comp %b, model %b", acq_comp, m_acqp));
    if (full_evt !== m_fullp) fail($sformatf("full_evt %b, model %b", full_evt, m_fullp));
    if (rdata !== m_read(raddr)) fail($sformatf("read [%0d] = %h, model %h", raddr, rdata, m_read(raddr)));
    if (acq_comp) nacq++;
    if (full_evt) nfull++;
    if (ren && raddr == 2) nrrd++;
  end

  // ---------------- stimulus ----------------
  int beat_rate = 50, afr_rate = 50;
  always @(negedge clk) begin
    atvalid = ($urandom_range(0, 99) < beat_rate);
    atdata = $urandom; atid = $urandom; atbytes = $urandom;
    // afready without afvalid is ignored by the buffer: drive it now and then
    afready = afvalid ? ($urandom_range(0, 99) < afr_rate) : ($urandom_range(0, 9) == 0);
    if (rst_n && atvalid && m_en && !m_acq) nbeats++;
  end
  task automatic cycles(input int n);
    repeat (n) @(negedge clk);
  endtask
  task automatic wr(input int a, input logic [31:0] d);
    @(negedge clk);
    wen = 1'b1; waddr = 4'(a); wdata = d;
    @(negedge clk);
    wen = 1'b0; wdata = '0;
  endtask
  logic [31:0] rv;
  task automatic rd(input int a);
    @(negedge clk);
    ren = 1'b1; raddr = 4'(a);
    #1 rv = rdata;
    @(negedge clk);
    ren = 1'b0;
  endtask
  task automatic rd_exp(input int a, input logic [31:0] e);
    rd(a);
    if (rv !== e) fail($sformatf("read [%0d] = %h, expected %h", a, rv, e));
  endtask
  task automatic trig();
    @(negedge clk); trig_in = 1'b1;
    @(negedge clk); trig_in = 1'b0;
  endtask
  task automatic wait_acq(input int n);
    int k;
    k = 0;
    while (!m_acq && k < n) begin cycles(1); k++; end
    if (!m_acq) fail("acquisition did not complete");
  endtask
  task automatic do_reset();
    @(negedge clk);
    rst_n = 1'b0; wen = 0; ren = 0; trig_in = 0;
    cycles(2);
    rst_n = 1'b1;
    cycles(1);
  endtask

  initial begin
    int start;
    cycles(3);
    rst_n = 1'b1;
    cycles(2);
    // reset values (RRD reads the unwritten RAM: not checked)
    for (int a = 0; a < 16; a++) if (a != 2) rd_exp(a, (a == 8) ? DEPTH : 0);
    wr(4, '1); rd_exp(4, DEPTH - 1); wr(4, 0);
    wr(5, '1); rd_exp(5, DEPTH - 1); wr(5, 0);
    wr(6, '1); rd_exp(6, 2 * DEPTH - 1); wr(6, 0);
    wr(7, 32'h3); rd_exp(7, 3); wr(7, 0); rd_exp(7, 0);
    wr(1, '1); wr(8, 0); rd_exp(1, 0); rd_exp(8, DEPTH);        // read-only
    // beats while disabled are dropped
    beat_rate = 100; cycles(10);
    rd_exp(5, 0);
    // capture without a trigger: wraps, FULL; read out the whole buffer
    wr(0, 1);
    cycles(3 * DEPTH);
    wr(0, 0);
    rd_exp(1, 1);
    rd(5); start = rv;
    wr(4, start);                                     // oldest word first
    for (int i = 0; i < DEPTH; i++) rd(2);
    rd(4); if (rv !== start) fail("RRP did not wrap back after DEPTH reads");
    wr(5, start); rd_exp(1, 0);                       // RWP write clears FULL
    // stop after TRG words: 0, 1, 5, DEPTH, DEPTH + 20; 0 and 1 again after a wrap
    for (int t = 0; t < 7; t++) begin
      int n;
      n = (t == 0 || t == 4) ? 0 : (t == 1 || t == 5) ? 1 : (t == 2) ? 5 : (t == 3) ? DEPTH : DEPTH + 20;
      wr(6, n); wr(7, 32'h1);
      beat_rate = 60;
      wr(0, 1);
      cycles((t >= 4) ? 3 * DEPTH : 20);
      trig();
      wait_acq(10 * DEPTH + 50);
      rd_exp(1, {29'h0, 1'b1, 1'b1, m_full});
      rd(5); start = rv;
      cycles(10);
      rd_exp(5, start);                               // beats after ACQCOMP dropped
      trig();                                         // second trigger: ignored
      rd_exp(1, {29'h0, 1'b1, 1'b1, m_full});
      wr(0, 0);
    end
    // a trigger level already high when the capture starts is not an edge
    wr(6, 0); wr(7, 32'h1);
    trig_in = 1'b1;
    wr(0, 1); cycles(5);
    rd(1);
    if (rv[1]) fail("a trigger level held over the enable triggered");
    trig_in = 1'b0; cycles(2);
    trig();
    wait_acq(20);
    wr(0, 0);
    // a trigger while disabled is ignored
    rd(1); start = rv;
    trig(); rd_exp(1, start);
    // flush on trigger, and by hand
    wr(7, 32'h3); wr(6, 3); afr_rate = 20;
    wr(0, 1); cycles(5); trig();
    cycles(2);
    if (!afvalid && m_afv) fail("no flush on the trigger");
    wait_acq(200);
    cycles(30);
    if (afvalid) fail("flush never answered");
    wr(7, 32'h4); cycles(1);
    if (!afvalid) fail("no flush by hand");
    cycles(40);
    wr(0, 0);
    // re-enable clears the flags; reset mid-capture
    wr(0, 1); rd(1);
    if (rv[2:0] !== 3'b000) fail("re-enable did not clear FULL / TRIGGERED / ACQCOMP");
    cycles(DEPTH + 5);
    do_reset();
    rd_exp(1, 0); rd_exp(5, 0);
    // random mix
    for (int r = 0; r < 30; r++) begin
      beat_rate = $urandom_range(10, 100); afr_rate = $urandom_range(5, 100);
      wr(6, $urandom_range(0, (r % 3 == 0) ? 2 * DEPTH - 1 : 20)); wr(7, $urandom | ($urandom_range(0, 3) != 0));
      if ($urandom_range(0, 3) == 0) wr(5, $urandom);
      wr(0, 1);
      for (int n = 0; n < 200; n++) begin
        int k;
        k = $urandom_range(0, 99);
        if (k < 4) trig();
        else if (k < 25) rd(2);
        else if (k < 35) rd($urandom_range(0, 15));
        else if (k < 37) wr(4, $urandom);
        else if (k < 38) wr(5, $urandom);
        else if (k < 40) wr(7, $urandom | ($urandom_range(0, 3) != 0));
        else if (k < 41) wr(0, $urandom_range(0, 1));
        else if (k < 42) wr($urandom_range(0, 15), $urandom);
        else cycles(1);
      end
      wr(0, 0);
    end
    $display("Trace_Buffer: %0d clocks checked, %0d beats captured, %0d acquisitions, %0d wraps, %0d RRD reads",
             nchk, nbeats, nacq, nfull, nrrd);
    if (nacq < 15 || nfull < 10 || nrrd < 500) fail("random mix too thin");
    if (errors == 0) $display("TEST PASSED: Trace_Buffer");
    else $display("TEST FAILED: %0d errors", errors);
    $finish;
  end
  initial begin
    #50ms;
    $display("TEST FAILED: watchdog TIMEOUT");
    $finish;
  end
endmodule
