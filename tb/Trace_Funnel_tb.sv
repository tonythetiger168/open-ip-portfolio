// SPDX-License-Identifier: Apache-2.0
// Trace_Funnel_tb: self-checking testbench. Four ATB trace sources (random
// beats, valid and payload held until accepted, per-source flush answer
// delay) and an ATB sink with random back-pressure and flush requests.
// A reference model of the arbiter (priority, lowest port on a tie, hold
// time, a stalled beat never withdrawn) and of the flush state predicts
// grant, m_atvalid, every s_atready, s_afvalid and m_afready every clock.
// A scoreboard checks that the master stream is each source's stream in
// order with nothing lost or duplicated, and the master port's ATB rules
// (valid and payload held while not ready). Directed phases: each priority
// order, hold times 0 and 15, disabled ports, a port disabled while
// stalled (negative check: the beat must stay), flushes with ports
// answering in any order, a flush with all ports disabled, and a reset.
`timescale 1ns/1ps
module Trace_Funnel_tb;
  localparam int NP = 4, DW = 32;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  logic [NP-1:0]    port_en = '0;
  logic [NP*3-1:0]  port_pri = '0;
  logic [3:0]       hold_time = '0;
  logic [NP-1:0]    s_atvalid = '0, s_atready, s_afvalid, s_afready = '0;
  logic [NP*DW-1:0] s_atdata = '0;
  logic [NP*7-1:0]  s_atid = '0;
  logic [NP*2-1:0]  s_atbytes = '0;
  logic             m_atvalid, m_atready = 1'b0, m_afvalid = 1'b0, m_afready;
  logic [DW-1:0]    m_atdata;
  logic [6:0]       m_atid;
  logic [1:0]       m_atbytes;
  logic [1:0]       grant;
  logic             busy, flushing, flush_done;

  Trace_Funnel_top #(.NP(NP), .DW(DW)) u_dut (.*);

  int errors = 0;
  task automatic fail(input string m);
    $display("ERROR @%0t: %s", $time, m); errors++;
  endtask

  // ---------------- reference model ----------------
  bit [1:0] m_cur;
  bit       m_stall, m_fl;
  int       m_cnt;
  bit [3:0] m_ack;
  // returns {valid, grant, keep}
  function automatic bit [3:0] m_arb();
    bit [3:0] req;
    bit bv, keep;
    int b, bp;
    bit [1:0] g;
    req = s_atvalid & port_en;
    bv = 0; b = 0; bp = 8;
    for (int i = 0; i < NP; i++)
      if (req[i] && port_pri[3 * i +: 3] < bp) begin bv = 1; b = i; bp = port_pri[3 * i +: 3]; end
    keep = req[m_cur] && m_cnt >= 1 && m_cnt <= hold_time;
    g = (m_stall || keep) ? m_cur : 2'(b);
    m_arb = {m_stall || (bv && req[g]), g, keep};
  endfunction
  function automatic bit [3:0] m_afv();
    m_afv = m_fl ? (port_en & ~m_ack) : 4'h0;
  endfunction
  function automatic bit m_afr();
    m_afr = m_fl && &(m_ack | (m_afv() & s_afready) | ~port_en);
  endfunction
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_cur = 0; m_stall = 0; m_cnt = 0; m_fl = 0; m_ack = 0;
    end else begin
      bit [3:0] a;
      bit afr;
      bit [3:0] afv;
      a = m_arb(); afr = m_afr(); afv = m_afv();
      if (a[3]) begin
        if (!a[0] && !m_stall) m_cnt = m_atready;
        else if (m_atready) m_cnt = m_cnt + 1;
        m_cur = a[2:1];
      end else m_cnt = 0;
      m_stall = a[3] && !m_atready;
      if (!m_fl) begin m_fl = m_afvalid; m_ack = 0; end
      else if (afr) begin m_fl = 0; m_ack = 0; end
      else m_ack = m_ack | (afv & s_afready);
    end
  end

  // ---------------- compare + scoreboard ----------------
  // offered beats per source: ring buffers (iverilog has no arrays of queues)
  logic [DW+8:0] qm [0:NP*1024-1];
  int qh [0:NP-1], qt [0:NP-1];
  int nbeats = 0, nflush = 0, nstall = 0;
  int tenure = 0;
  logic           pv = 0;
  logic [DW+8:0]  pbeat;
  always @(negedge clk) if (rst_n) begin
    bit [3:0] a;
    #2;
    a = m_arb();
    if (m_atvalid !== a[3]) fail($sformatf("m_atvalid %b, model %b", m_atvalid, a[3]));
    if (a[3] && grant !== a[2:1]) fail($sformatf("grant %0d, model %0d", grant, a[2:1]));
    if (s_afvalid !== m_afv()) fail($sformatf("s_afvalid %b, model %b", s_afvalid, m_afv()));
    if (m_afready !== m_afr()) fail($sformatf("m_afready %b, model %b", m_afready, m_afr()));
    if (flushing !== m_fl) fail("flushing differs from the model");
    if (flush_done !== m_afready) fail("flush_done is not m_afready");
    if (busy !== m_atvalid) fail("busy is not m_atvalid");
    if (s_atready !== ((m_atvalid && m_atready) ? 4'(1) << grant : 4'h0)) fail($sformatf("s_atready %b", s_atready));
    if (m_atvalid && {m_atbytes, m_atid, m_atdata} !== {s_atbytes[2 * grant +: 2], s_atid[7 * grant +: 7], s_atdata[DW * grant +: DW]})
      fail("master payload is not the granted port's");
    // ATB master rule: an offered beat stays, unchanged, until accepted
    if (pv && !(m_atvalid && {m_atbytes, m_atid, m_atdata} === pbeat)) fail("master beat withdrawn or changed while not ready");
  end
  always @(posedge clk or negedge rst_n) if (!rst_n) pv <= 1'b0; else begin
    pv <= m_atvalid && !m_atready;
    pbeat <= {m_atbytes, m_atid, m_atdata};
    if (m_atvalid && m_atready) begin
      nbeats++;
      if (qh[grant] == qt[grant]) fail("beat from a port with nothing outstanding");
      else begin
        if (qm[1024 * grant + qh[grant] % 1024] !== {m_atbytes, m_atid, m_atdata}) fail($sformatf("port %0d: beat out of order", grant));
        qh[grant] = qh[grant] + 1;
      end
    end
    if (m_atvalid && !m_atready) nstall++;
    if (m_afready) nflush++;
  end

  // ---------------- sources and sink ----------------
  int src_rate = 60, rdy_rate = 70, af_delay [0:NP-1];
  bit [NP-1:0] want, acc = '0;
  always @(posedge clk) acc <= s_atvalid & s_atready;
  // a source keeps valid and payload until its beat is accepted
  always @(negedge clk) begin
    if (!rst_n) s_atvalid = '0;
    else for (int i = 0; i < NP; i++) begin
      if (!s_atvalid[i] || acc[i]) begin
        if (want[i] && $urandom_range(0, 99) < src_rate) begin
          logic [DW+8:0] b;
          b = {2'($urandom), 7'($urandom), 32'($urandom)};
          {s_atbytes[2 * i +: 2], s_atid[7 * i +: 7], s_atdata[DW * i +: DW]} = b;
          s_atvalid[i] = 1'b1;
          qm[1024 * i + qt[i] % 1024] = b; qt[i] = qt[i] + 1;
        end else s_atvalid[i] = 1'b0;
      end
    end
  end
  // q holds every offered beat: the master must take them in order
  always @(negedge clk) if (rst_n) m_atready <= ($urandom_range(0, 99) < rdy_rate);
  // flush answers: each port answers after af_delay[i] clocks of s_afvalid
  int afc [0:NP-1];
  always @(negedge clk) begin
    for (int i = 0; i < NP; i++) begin
      if (s_afvalid[i] && !s_afready[i]) begin
        afc[i]++;
        if (afc[i] >= af_delay[i]) s_afready[i] = 1'b1;
      end else begin
        s_afready[i] = 1'b0; afc[i] = 0;
      end
    end
  end

  task automatic cycles(input int n);
    repeat (n) @(negedge clk);
  endtask
  task automatic flush(input int timeout);
    int k;
    m_afvalid = 1'b1;
    k = 0;
    @(negedge clk);
    while (!m_afready && k < timeout) begin @(negedge clk); #2; k++; end
    if (!m_afready && k >= timeout) fail("flush did not complete");
    @(negedge clk);
    m_afvalid = 1'b0;
  endtask
  task automatic drain();
    int k;
    want = '0;
    k = 0;
    while (s_atvalid != 0 && k < 2000) begin cycles(1); k++; end
    if (s_atvalid != 0) fail("sources did not drain");
    cycles(3);
  endtask
  task automatic set_pri(input int p0, input int p1, input int p2, input int p3);
    port_pri = {3'(p3), 3'(p2), 3'(p1), 3'(p0)};
  endtask

  initial begin
    for (int i = 0; i < NP; i++) begin af_delay[i] = 1; afc[i] = 0; qh[i] = 0; qt[i] = 0; end
    want = '0;
    cycles(3);
    rst_n = 1'b1;
    cycles(2);
    if (m_atvalid || s_atready != 0 || s_afvalid != 0 || flushing) fail("outputs after reset");
    // all requesting, every priority order; hold 0 then 15
    port_en = '1;
    for (int h = 0; h < 2; h++) begin
      hold_time = h ? 4'd15 : 4'd0;
      for (int o = 0; o < 6; o++) begin
        case (o)
          0: set_pri(0, 1, 2, 3);
          1: set_pri(3, 2, 1, 0);
          2: set_pri(1, 1, 1, 1);
          3: set_pri(7, 0, 7, 0);
          4: set_pri(2, 5, 0, 4);
          default: set_pri(6, 6, 3, 3);
        endcase
        src_rate = 100; rdy_rate = 100;
        want = '1; cycles(300); drain();
        src_rate = 50; rdy_rate = 50;
        want = '1; cycles(300); drain();
      end
    end
    // disabled ports are never granted
    set_pri(0, 0, 0, 0);
    port_en = 4'b0101; want = 4'b0101; src_rate = 80;
    cycles(200);
    want = 4'b1111; cycles(50);
    port_en = 4'b1111; cycles(100); drain();
    // a port disabled while its beat is stalled: the beat stays (negative check in the compare)
    rdy_rate = 0; want = 4'b0001; port_en = 4'b0001;
    cycles(5);
    want = 0;
    port_en = 4'b0000; cycles(5);
    if (!m_atvalid) fail("stalled beat withdrawn when its port was disabled");
    rdy_rate = 100; cycles(3);
    if (m_atvalid) fail("disabled port still offered after its stalled beat");
    port_en = '1; drain();
    // flushes: ports answering in different orders, while trace flows
    rdy_rate = 60; src_rate = 40;
    for (int f = 0; f < 8; f++) begin
      for (int i = 0; i < NP; i++) af_delay[i] = $urandom_range(1, 12);
      port_en = (f == 3) ? 4'b1010 : 4'b1111;
      want = '1;
      flush(200);
      cycles($urandom_range(0, 5));
    end
    port_en = 0; want = 0;
    cycles(5);
    flush(5);                                         // no port enabled: done at once
    port_en = '1;
    drain();
    // reset with a flush and a stall in progress
    rdy_rate = 0; want = '1; m_afvalid = 1'b1; cycles(4);
    @(negedge clk); rst_n = 1'b0; m_afvalid = 1'b0; want = 0;
    cycles(1);
    for (int i = 0; i < NP; i++) qh[i] = qt[i];
    cycles(1); rst_n = 1'b1; cycles(2);
    if (m_atvalid || flushing) fail("state after reset");
    // random mix
    for (int r = 0; r < 40; r++) begin
      port_en = $urandom | 4'b0001;
      port_pri = $urandom;
      hold_time = $urandom;
      src_rate = $urandom_range(20, 100); rdy_rate = $urandom_range(10, 100);
      want = '1;
      for (int i = 0; i < NP; i++) af_delay[i] = $urandom_range(1, 6);
      cycles($urandom_range(50, 300));
      if ($urandom_range(0, 2) == 0) flush(200);
      port_en = '1;
      drain();
    end
    for (int i = 0; i < NP; i++) if (qh[i] != qt[i]) fail($sformatf("port %0d: %0d beats never accepted", i, qt[i] - qh[i]));
    $display("Trace_Funnel: %0d beats, %0d stalled clocks, %0d flushes", nbeats, nstall, nflush);
    if (nbeats < 5000 || nflush < 15) fail("too little traffic");
    if (errors == 0) $display("TEST PASSED: Trace_Funnel");
    else $display("TEST FAILED: %0d errors", errors);
    $finish;
  end
  initial begin
    #50ms;
    $display("TEST FAILED: watchdog TIMEOUT");
    $finish;
  end
endmodule
