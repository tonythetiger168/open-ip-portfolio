// SPDX-License-Identifier: Apache-2.0
// LMS_Verify_tb: self-checking testbench. Runs every record of
// tb/LMS_Verify_vec.hex (scripts/lms/gen_vec.py: the RFC 8554 test cases,
// pyhsslms signatures, synthetic signatures for every LMS / LM-OTS type,
// HSS up to 8 levels with mixed types, and a rejection for every error code
// and every corrupted field) with random gaps on both input streams. The
// expected ok / err_code / err_lvl and the number of signature words the
// core takes come from the Python model (lms_model.hw_verify). Then: start
// while busy is ignored, clr in the middle of every phase, reset in the
// middle of a run, and a stream that stops (the core waits).
`timescale 1ns/1ps
module LMS_Verify_tb;
  logic         clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  logic         start = 1'b0, clr = 1'b0;
  logic [3:0]   pk_L = '0;
  logic [31:0]  pk_lms = '0, pk_ots = '0;
  logic [127:0] pk_I = '0;
  logic [255:0] pk_T = '0;
  logic         s_valid = 1'b0, s_ready;
  logic [31:0]  s_data = '0;
  logic         m_valid = 1'b0, m_last = 1'b0, m_ready;
  logic [31:0]  m_data = '0;
  logic [2:0]   m_nb = '0;
  logic         busy, done, ok;
  logic [2:0]   err_code, err_lvl;

  LMS_Verify_top u_dut (.*);

  localparam int VMAX = 200000;
  logic [31:0] vec [0:VMAX-1];
  int errors = 0, ncase = 0, nvalid = 0;
  task automatic fail(input string m);
    $display("ERROR @%0t: %s", $time, m); errors++;
  endtask

  int gap = 0;                            // 0 no gaps, else 1 in gap clocks idle
  int sw;                                 // signature words taken
  int base_s, ns, base_m, nm;
  logic run_s = 1'b0, run_m = 1'b0;
  logic idle_poke = 1'b0;                 // offer words while idle (they must be dropped)
  int si, mi;

  // signature stream driver
  always @(posedge clk) begin
    if (s_valid && s_ready) begin
      si <= si + 1;
      sw <= sw + 1;
    end
  end
  // the random draws go to variables first: Verilator may evaluate a condition
  // once per assigned signal, so a $urandom inside it could differ between them
  bit s_go, m_go;
  always @(negedge clk) begin
    s_go = gap == 0 || $urandom % (gap + 1) != 0;
    m_go = gap == 0 || $urandom % (gap + 1) != 0;
    if (run_s && si < ns && s_go) begin
      s_valid <= 1'b1; s_data <= vec[base_s + si];
    end else begin
      s_valid <= idle_poke; s_data <= $urandom;
    end
    if (run_m && mi < nm && m_go) begin
      m_valid <= 1'b1; m_data <= vec[base_m + 2 * mi];
      m_last <= vec[base_m + 2 * mi + 1][4]; m_nb <= vec[base_m + 2 * mi + 1][2:0];
    end else begin
      m_valid <= idle_poke; m_data <= $urandom; m_last <= $urandom; m_nb <= $urandom;
    end
  end
  always @(posedge clk) if (m_valid && m_ready) mi <= mi + 1;

  int p;
  int short_at = -1, short_cyc = 0;      // a short valid case for the clr / reset runs
  logic [31:0] expv;
  int cyc;
  task automatic load(input int at);
    ns = vec[at]; nm = vec[at + 1]; expv = vec[at + 2];
    pk_L = vec[at + 3]; pk_lms = vec[at + 4]; pk_ots = vec[at + 5];
    pk_I = {vec[at + 6], vec[at + 7], vec[at + 8], vec[at + 9]};
    for (int k = 0; k < 8; k++) pk_T[255 - 32 * k -: 32] = vec[at + 10 + k];
    base_s = at + 18; base_m = base_s + ns;
  endtask

  task automatic run_case(input int at, input int g);
    load(at);
    gap = g;
    @(negedge clk);
    si = 0; mi = 0; sw = 0;
    start = 1'b1;
    @(negedge clk);
    start = 1'b0;
    if (!busy && !done) fail("neither busy nor done after start");
    run_s = 1'b1; run_m = 1'b1;
    cyc = 0;
    while (!done && cyc < 3_000_000) begin
      @(posedge clk); #1; cyc++;
      if (cyc == 3 && g == 2) begin
        // start while busy is ignored
        start = 1'b1; @(posedge clk); #1; start = 1'b0;
      end
    end
    run_s = 1'b0; run_m = 1'b0;
    if (!done) fail($sformatf("case %0d: no done", ncase));
    else begin
      if (ok !== expv[8] || err_code !== expv[6:4] || err_lvl !== expv[2:0])
        fail($sformatf("case %0d: ok %0d code %0d lvl %0d, expected %03x", ncase, ok, err_code, err_lvl, expv[11:0]));
      @(posedge clk); #1;
      if (done || busy) fail("done not a pulse / busy after done");
      if (expv[8] && sw != ns) fail($sformatf("case %0d: took %0d of %0d words", ncase, sw, ns));
    end
    ncase++;
    if (expv[8]) nvalid++;
    if (expv[8] && cyc < 40000 && cyc > 10000 && short_at < 0) begin short_at = at; short_cyc = cyc; end
    $display("case %0d  exp %03x  %0d clocks", ncase - 1, expv[11:0], cyc);
  endtask

  // clr after c clocks of a valid case, then run it again in full
  task automatic clr_case(input int at, input int c);
    load(at);
    gap = 3;
    @(negedge clk);
    si = 0; mi = 0; sw = 0;
    start = 1'b1; @(negedge clk); start = 1'b0;
    run_s = 1'b1; run_m = 1'b1;
    repeat (c) @(negedge clk);
    clr = 1'b1; @(negedge clk); clr = 1'b0;
    run_s = 1'b0; run_m = 1'b0;
    if (busy || done || ok) fail("clr: still busy (or a result left)");
    if (u_dut.tmp != '0 || u_dut.hk != '0 || u_dut.fb != '0 || u_dut.S != '0 || u_dut.odd || u_dut.cw)
      fail("clr: state not cleared");
    if (u_dut.srnd != 7'd64 || u_dut.cfin || u_dut.creq || u_dut.cdone) fail("clr: compression unit not idle");
    run_case(at, 0);
  endtask

  int lvl_at = -1, pk_at = -1;
  initial begin
    if ($fopen("tb/LMS_Verify_vec.hex", "r") != 0) $readmemh("tb/LMS_Verify_vec.hex", vec);
    else if ($fopen("../tb/LMS_Verify_vec.hex", "r") != 0) $readmemh("../tb/LMS_Verify_vec.hex", vec);
    else $readmemh("../../../../tb/LMS_Verify_vec.hex", vec);
    if (vec[0] === 32'hx) begin $display("TEST FAILED: tb/LMS_Verify_vec.hex not found"); $finish; end
    repeat (3) @(negedge clk);
    rst_n = 1'b1;
    p = 0;
    while (vec[p] !== 32'hFFFF_FFFF) begin
      run_case(p, ncase % 3);
      if (lvl_at < 0 && !expv[8] && expv[2:0] != 3'd0) lvl_at = p;
      if (pk_at < 0 && expv[6:4] == 3'd1) pk_at = p;
      p = base_m + 2 * nm;
    end
    $display("%0d cases, %0d valid", ncase, nvalid);
    // clr in every phase of a short valid case: the first words, C, y, the
    // chains, the path, and just before the end
    begin
      int sc = short_cyc;
      clr_case(short_at, 2); clr_case(short_at, 6); clr_case(short_at, 30); clr_case(short_at, 60);
      for (int k = 1; k < 10; k++) clr_case(short_at, sc * k / 10);
      clr_case(short_at, sc - 300);
    end
    // a bad public key right after a failure at a lower level: err_lvl 0
    // (not the level of the previous run)
    run_case(lvl_at, 0);
    run_case(pk_at, 0);
    // words offered while idle are dropped, then a verification runs as usual
    idle_poke = 1'b1;
    repeat (4) @(negedge clk);
    if (!s_ready || !m_ready) fail("idle: streams not drained");
    idle_poke = 1'b0;
    run_case(short_at, 0);
    // reset in the middle
    load(short_at);
    @(negedge clk); si = 0; mi = 0; sw = 0;
    start = 1'b1; @(negedge clk); start = 1'b0;
    run_s = 1'b1; run_m = 1'b1;
    repeat (short_cyc / 2) @(negedge clk);
    rst_n = 1'b0; run_s = 1'b0; run_m = 1'b0;
    @(negedge clk); rst_n = 1'b1;
    if (busy) fail("reset: busy");
    // nothing runs after reset: the compression unit is idle, no chain block is pending
    if (u_dut.srnd != 7'd64 || u_dut.cfin || u_dut.creq || u_dut.cdone) fail("reset: compression unit not idle");
    if (u_dut.odd || u_dut.cw || u_dut.ph != 2'd0) fail("reset: node hash state not cleared");
    run_case(short_at, 1);
    if (errors == 0) $display("TEST PASSED");
    else $display("TEST FAILED: %0d errors", errors);
    $finish;
  end
endmodule
