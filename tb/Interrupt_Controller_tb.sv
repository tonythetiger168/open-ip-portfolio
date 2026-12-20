// SPDX-License-Identifier: Apache-2.0
// Interrupt_Controller_tb: self-checking testbench. A reference model of the
// distributor and both CPU interfaces runs next to the core on the same
// register accesses and interrupt lines; every register read is compared
// with the model and irq_out / eoi_err are compared every clock.
// Directed tests: reset values, register read-back, level and edge
// sources, SGIs, priority order and the lowest-ID tie break, the priority
// mask, preemption and nested EOIs, a level line re-pending after its EOI,
// spurious IAR reads, invalid EOIs (negative checks: not active, other
// CPU, ID out of range) and a reset with active IDs. Then a long random
// mix of every access on random lines.
`timescale 1ns/1ps
module Interrupt_Controller_tb;
  localparam int NCPU = 2;
  logic        clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  logic        wen = 1'b0, ren = 1'b0;
  logic [5:0]  waddr = '0, raddr = '0;
  logic [31:0] wdata = '0;
  logic [31:0] rdata;
  logic [23:0] irq_in = '0;
  logic [NCPU-1:0] irq_out;
  logic        eoi_err;

  Interrupt_Controller_top #(.NCPU(NCPU)) u_dut (.*);

  int errors = 0;
  task automatic fail(input string m);
    $display("ERROR @%0t: %s", $time, m); errors++;
  endtask

  // ---------------- reference model ----------------
  bit        m_den;
  bit [31:0] m_en, m_pl, m_act, m_cfg;     // m_cfg: 1 edge (bits 0..7 fixed 1)
  bit [3:0]  m_pr  [0:31];
  bit [1:0]  m_tg  [0:31];
  bit        m_own [0:31];
  bit [1:0]  m_cen;
  bit [3:0]  m_pmr [0:1];
  bit [23:0] m_lq, m_ld;
  bit [1:0]  m_irq;
  bit        m_eerr;

  function automatic bit [31:0] m_pend();
    m_pend = m_pl | ({m_lq, 8'h00} & ~m_cfg);
  endfunction
  // highest pending for CPU c: returns {valid, id}
  function automatic bit [5:0] m_hp(input int c);
    bit [31:0] p;
    bit v; bit [4:0] id; bit [3:0] pr;
    p = m_pend();
    v = 0; id = 0; pr = 15;
    for (int i = 0; i < 32; i++)
      if (m_en[i] && p[i] && !m_act[i] && m_tg[i][c] && (!v || m_pr[i] < pr)) begin
        v = 1; id = 5'(i); pr = m_pr[i];
      end
    m_hp = {v, id};
  endfunction
  function automatic int m_rp(input int c);   // 16 idle
    m_rp = 16;
    for (int i = 0; i < 32; i++)
      if (m_act[i] && m_own[i] == c[0] && m_pr[i] < m_rp) m_rp = m_pr[i];
  endfunction
  function automatic bit m_sig(input int c);
    bit [5:0] h;
    h = m_hp(c);
    m_sig = m_den && m_cen[c] && h[5] && m_pr[h[4:0]] < m_pmr[c] && m_pr[h[4:0]] < m_rp(c);
  endfunction
  function automatic bit [31:0] m_read(input bit [5:0] a);
    bit [5:0] h;
    int c;
    m_read = 0;
    if (!a[5]) begin
      if (a == 0) m_read = {31'h0, m_den};
      else if (a == 1) m_read = 32'h0000_4220;
      else if (a == 2 || a == 3) m_read = m_en;
      else if (a == 4 || a == 5) m_read = m_pend();
      else if (a == 6) m_read = m_act;
      else if (a == 7) m_read = m_cfg;
      else if (a >= 8 && a < 16) for (int j = 0; j < 4; j++) m_read[8 * j +: 8] = {m_pr[4 * (a - 8) + j], 4'h0};
      else if (a >= 16 && a < 24) for (int j = 0; j < 4; j++) m_read[8 * j +: 8] = {6'h0, m_tg[4 * (a - 16) + j]};
    end else if (a[4:3] < 2) begin
      c = a[3];
      h = m_hp(c);
      case (a[2:0])
        0: m_read = {31'h0, m_cen[c]};
        1: m_read = {24'h0, m_pmr[c], 4'h0};
        2: m_read = m_sig(c) ? {27'h0, h[4:0]} : 32'd1023;
        4: m_read = (m_rp(c) == 16) ? 32'hFF : {24'h0, 4'(m_rp(c)), 4'h0};
        5: m_read = h[5] ? {27'h0, h[4:0]} : 32'd1023;
        default: m_read = 0;
      endcase
    end
  endfunction

  // model update at every rising edge, from the inputs the TB drives
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_den = 0; m_en = 0; m_pl = 0; m_act = 0; m_cfg = 32'hFF; m_cen = 0;
      m_lq = 0; m_ld = 0; m_irq = 0; m_eerr = 0;
      for (int i = 0; i < 32; i++) begin m_pr[i] = 0; m_tg[i] = 0; m_own[i] = 0; end
      m_pmr[0] = 0; m_pmr[1] = 0;
    end else begin
      bit [31:0] npl, nact, ocfg;
      bit [5:0] h;
      bit [1:0] sig;
      int c;
      sig[0] = m_sig(0); sig[1] = m_sig(1);
      npl = m_pl;
      nact = m_act;
      ocfg = m_cfg;
      m_eerr = 0;
      // acknowledge
      if (ren && raddr[5] && raddr[4:3] < 2 && raddr[2:0] == 2) begin
        c = raddr[3];
        if (sig[c]) begin
          h = m_hp(c);
          npl[h[4:0]] = 0; nact[h[4:0]] = 1; m_own[h[4:0]] = c[0];
        end
      end
      if (wen && !waddr[5]) begin
        case (waddr)
          0: m_den = wdata[0];
          2: m_en = m_en | wdata;
          3: m_en = m_en & ~wdata;
          4: ;
          5: npl = npl & ~wdata;
          7: m_cfg = {wdata[31:8], 8'hFF};
          24: m_tg[wdata[2:0]] = wdata[17:16];
          default: begin
            if (waddr >= 8 && waddr < 16) for (int j = 0; j < 4; j++) m_pr[4 * (waddr - 8) + j] = wdata[8 * j + 4 +: 4];
            if (waddr >= 16 && waddr < 24) for (int j = 0; j < 4; j++) m_tg[4 * (waddr - 16) + j] = wdata[8 * j +: 2];
          end
        endcase
        // ICPEND clears after the set terms, as the acknowledge does
      end
      if (wen && waddr[5] && waddr[4:3] < 2) begin
        c = waddr[3];
        case (waddr[2:0])
          0: m_cen[c] = wdata[0];
          1: m_pmr[c] = wdata[7:4];
          3: if (wdata[9:5] == 0 && m_act[wdata[4:0]] && m_own[wdata[4:0]] == c[0])
               nact[wdata[4:0]] = 0;
             else m_eerr = 1;
          default: ;
        endcase
      end
      // set terms after the clears
      npl = npl | ({m_lq & ~m_ld, 8'h00} & ocfg);   // CFG as it was before this write
      if (wen && waddr == 4) npl = npl | wdata;
      if (wen && waddr == 24) npl[wdata[2:0]] = 1;
      m_pl = npl; m_act = nact;
      m_ld = m_lq; m_lq = irq_in;
      m_irq = sig;
    end
  end
  // the core checks only EOIR bits [9:0]: keep wdata[31:10] at 0 on EOIR writes

  // compare outputs just after every falling edge (once the inputs the TB
  // drives at the edge have settled)
  int nreads = 0, nacks = 0, nspur = 0, neoi = 0, neerr = 0;
  always @(negedge clk) if (rst_n) begin
    #2;
    if (irq_out !== m_irq) fail($sformatf("irq_out %b, model %b", irq_out, m_irq));
    if (eoi_err !== m_eerr) fail($sformatf("eoi_err %b, model %b", eoi_err, m_eerr));
    if (ren) begin
      nreads++;
      if (rdata !== m_read(raddr)) fail($sformatf("read [%0d] = %h, model %h", raddr, rdata, m_read(raddr)));
      if (raddr[5] && raddr[4:3] < 2 && raddr[2:0] == 2) begin
        if (rdata == 1023) nspur++; else nacks++;
      end
    end
    if (eoi_err) neerr++;
  end

  // ---------------- bus tasks (drive at the falling edge) ----------------
  logic [31:0] rv;
  task automatic cycles(input int n);
    repeat (n) @(negedge clk);
  endtask
  task automatic wr(input int a, input logic [31:0] d);
    @(negedge clk);
    wen = 1'b1; waddr = 6'(a); wdata = d;
    @(negedge clk);
    wen = 1'b0; wdata = '0;
  endtask
  task automatic rdw(input int a);
    @(negedge clk);
    ren = 1'b1; raddr = 6'(a);
    #1 rv = rdata;
    @(negedge clk);
    ren = 1'b0;
  endtask
  task automatic rd_exp(input int a, input logic [31:0] e);
    rdw(a);
    if (rv !== e) fail($sformatf("read [%0d] = %h, expected %h", a, rv, e));
  endtask
  localparam int CPU0 = 32, CPU1 = 40;
  localparam int CCTRL = 0, PMR = 1, IAR = 2, EOIR = 3, RPR = 4, HPPIR = 5;
  function automatic int cb(input int c);
    cb = 32 + 8 * c;
  endfunction
  task automatic set_prio(input int id, input logic [3:0] p);
    logic [31:0] w;
    rdw(8 + id / 4);
    w = rv;
    w[8 * (id % 4) +: 8] = {p, 4'h0};
    wr(8 + id / 4, w);
  endtask
  task automatic set_tgt(input int id, input logic [1:0] t);
    logic [31:0] w;
    rdw(16 + id / 4);
    w = rv;
    w[8 * (id % 4) +: 8] = {6'h0, t};
    wr(16 + id / 4, w);
  endtask
  task automatic ack_exp(input int c, input int id);
    rd_exp(cb(c) + IAR, id);
  endtask
  task automatic eoi(input int c, input int id);
    wr(cb(c) + EOIR, id);
  endtask
  task automatic do_reset();
    @(negedge clk);
    rst_n = 1'b0; wen = 0; ren = 0; irq_in = 0;
    cycles(2);
    rst_n = 1'b1;
    cycles(1);
  endtask
  task automatic base_cfg();
    wr(0, 1);
    wr(cb(0) + CCTRL, 1); wr(cb(1) + CCTRL, 1);
    wr(cb(0) + PMR, 32'hF0); wr(cb(1) + PMR, 32'hF0);
  endtask

  // ---------------- random mix ----------------
  task automatic rnd_op();
    int k, c;
    k = $urandom_range(0, 99);
    c = $urandom_range(0, 1);
    if (k < 12) irq_in = irq_in ^ (24'(1) << $urandom_range(0, 23));
    else if (k < 14) irq_in = $urandom;
    else if (k < 30) rdw(cb(c) + IAR);
    else if (k < 42) begin                                   // EOI of an active ID (or a random one)
      int id;
      bit got;
      id = $urandom_range(0, 31);
      got = 0;
      for (int i = 0; i < 32; i++) if (!got && m_act[(id + i) % 32] && $urandom_range(0, 3) != 0) begin id = (id + i) % 32; got = 1; end
      if ($urandom_range(0, 15) == 0) id = $urandom_range(32, 1023);
      eoi(c, id);
    end
    else if (k < 50) rdw($urandom_range(0, 63));
    else if (k < 54) wr(2, $urandom & $urandom);
    else if (k < 57) wr(3, $urandom & $urandom & $urandom);
    else if (k < 60) wr(4, $urandom & $urandom & $urandom);
    else if (k < 63) wr(5, $urandom & $urandom);
    else if (k < 65) wr(7, $urandom);
    else if (k < 70) wr($urandom_range(8, 15), $urandom);
    else if (k < 74) wr($urandom_range(16, 23), $urandom | 32'h0101_0101);
    else if (k < 77) wr(24, {8'h0, 6'h0, 2'($urandom_range(1, 3)), 13'h0, 3'($urandom)});
    else if (k < 80) wr(cb(c) + PMR, $urandom);
    else if (k < 82) wr(cb(c) + CCTRL, ($urandom_range(0, 5) != 0));
    else if (k < 83) wr(0, ($urandom_range(0, 7) != 0));
    else if (k < 86) wr($urandom_range(0, 63), $urandom);           // anywhere, incl. RO and reserved
    else cycles($urandom_range(1, 4));
  endtask

  initial begin
    int id;
    cycles(3);
    rst_n = 1'b1;
    cycles(2);
    // reset values
    rd_exp(0, 0); rd_exp(1, 32'h0000_4220); rd_exp(2, 0); rd_exp(4, 0); rd_exp(6, 0); rd_exp(7, 32'hFF);
    for (int a = 8; a < 24; a++) rd_exp(a, 0);
    for (int c = 0; c < 2; c++) begin
      rd_exp(cb(c) + CCTRL, 0); rd_exp(cb(c) + PMR, 0); rd_exp(cb(c) + IAR, 1023);
      rd_exp(cb(c) + RPR, 32'hFF); rd_exp(cb(c) + HPPIR, 1023);
    end
    for (int a = 25; a < 32; a++) rd_exp(a, 0);
    for (int a = 48; a < 64; a++) rd_exp(a, 0);
    // read-back of the RW words, all ones and all zeros
    for (int a = 8; a < 24; a++) begin wr(a, '1); wr(a, 0); end
    wr(7, '1); rd_exp(7, '1); wr(7, 0); rd_exp(7, 32'hFF);
    wr(2, '1); rd_exp(2, '1); wr(3, '1); rd_exp(3, 0);

    // ---- level source, one CPU ----
    base_cfg();
    set_prio(8, 4'h8); set_tgt(8, 2'b01); wr(2, 32'h100);
    irq_in[0] = 1; cycles(3);
    if (irq_out !== 2'b01) fail("level line: no irq_out[0]");
    rd_exp(cb(0) + HPPIR, 8);
    ack_exp(0, 8);
    rd_exp(6, 32'h100); rd_exp(cb(0) + RPR, 32'h80);
    cycles(2);
    if (irq_out !== 0) fail("irq_out with the only ID active");
    ack_exp(0, 1023);
    eoi(0, 8);                                     // line still high: pending again
    cycles(2);
    if (irq_out !== 2'b01) fail("level line held high: not re-signalled after EOI");
    irq_in[0] = 0; cycles(3);
    if (irq_out !== 0) fail("level line low: still signalled");
    // ---- edge source, CPU 1 ----
    wr(7, 32'h200); set_prio(9, 4'h4); set_tgt(9, 2'b10); wr(2, 32'h200);
    irq_in[1] = 1; cycles(1); irq_in[1] = 0; cycles(3);
    if (irq_out !== 2'b10) fail("edge: no irq_out[1]");
    ack_exp(1, 9);
    eoi(0, 9);                                     // negative: other CPU
    cycles(1);
    rd_exp(6, 32'h200);
    eoi(1, 9);
    rd_exp(6, 0);
    eoi(1, 9);                                     // negative: not active
    eoi(1, 40);                                    // negative: out of range
    // ---- SGIs, priority order, tie break, preemption ----
    for (int i = 0; i < 8; i++) set_prio(i, 4'(8 - i / 2));
    wr(2, 32'hFF);
    wr(24, {8'h0, 8'h01, 13'h0, 3'd5});            // SGI 5 to CPU 0
    wr(24, {8'h0, 8'h01, 13'h0, 3'd4});            // SGI 4, same priority
    cycles(2);
    ack_exp(0, 4);                                  // lowest ID wins the tie
    ack_exp(0, 1023);                               // 5 is not of higher priority than 4
    wr(24, {8'h0, 8'h01, 13'h0, 3'd7});            // higher priority: preempts
    cycles(2);
    ack_exp(0, 7);
    rd_exp(cb(0) + RPR, 32'h50);
    eoi(0, 7); eoi(0, 4);
    ack_exp(0, 5);
    eoi(0, 5);
    // priority mask
    wr(cb(0) + PMR, 32'h60);
    wr(24, {8'h0, 8'h01, 13'h0, 3'd1});            // priority 8: masked
    cycles(2);
    if (irq_out[0]) fail("signalled above the priority mask");
    ack_exp(0, 1023);
    rd_exp(cb(0) + HPPIR, 1);
    wr(cb(0) + PMR, 32'hF0);
    cycles(2);
    ack_exp(0, 1);
    eoi(0, 1);
    // both CPUs targeted: the first to acknowledge takes it
    wr(24, {8'h0, 8'h03, 13'h0, 3'd2});
    cycles(2);
    if (irq_out !== 2'b11) fail("SGI to both CPUs: not on both");
    ack_exp(1, 2);
    cycles(2);
    if (irq_out !== 0) fail("SGI taken by CPU 1 still on CPU 0");
    eoi(1, 2);
    // ISPEND / ICPEND, disabled distributor and CPU interface
    wr(24, {8'h0, 8'h01, 13'h0, 3'd6});
    cycles(2);
    if (irq_out !== 2'b01) fail("SGI 6 not signalled");
    wr(0, 0); cycles(2);
    if (irq_out !== 0) fail("signalled with the distributor disabled");
    wr(0, 1); wr(cb(0) + CCTRL, 0); cycles(2);
    if (irq_out[0]) fail("signalled with CPU interface 0 disabled");
    wr(cb(0) + CCTRL, 1);
    wr(5, 32'h40); rd_exp(4, 0);
    // every ID taken by each CPU, every priority taken
    wr(7, 32'hFFFF_FF00);                           // all peripheral IDs edge
    wr(2, '1);
    for (int c = 1; c >= 0; c--)
      for (int i = 0; i < 32; i++) begin
        set_prio(i, 4'((i + c) % 15));
        if (i < 8) wr(24, {8'h0, 6'h0, 2'(1 << c), 13'h0, 3'(i)});
        else begin
          set_tgt(i, 2'(1 << c));
          irq_in[i - 8] = 1; cycles(1); irq_in[i - 8] = 0;
        end
        cycles(2);
        ack_exp(c, i);
        eoi(c, i);
      end
    wr(7, 0);
    // reset with active IDs
    wr(24, {8'h0, 8'h01, 13'h0, 3'd3}); cycles(2); ack_exp(0, 3);
    do_reset();
    rd_exp(6, 0); rd_exp(cb(0) + RPR, 32'hFF);

    // ---- random mix ----
    for (int run = 0; run < 6; run++) begin
      base_cfg();
      for (int i = 0; i < 8; i++) wr(8 + i, $urandom);
      for (int i = 0; i < 8; i++) wr(16 + i, $urandom | 32'h0101_0101);
      wr(2, $urandom | 32'hFF);
      wr(7, $urandom);
      for (int n = 0; n < 2500; n++) rnd_op();
      if (run == 3) do_reset();
    end

    $display("Interrupt_Controller: %0d reads checked, %0d acknowledges, %0d spurious IAR reads, %0d EOI errors",
             nreads, nacks, nspur, neerr);
    if (nacks < 500 || nspur < 100 || neerr < 20) fail("random mix too thin");
    if (errors == 0) $display("TEST PASSED: Interrupt_Controller");
    else $display("TEST FAILED: %0d errors", errors);
    $finish;
  end
  initial begin
    #50ms;
    $display("TEST FAILED: watchdog TIMEOUT");
    $finish;
  end
endmodule
