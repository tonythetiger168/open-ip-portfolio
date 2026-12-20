// SPDX-License-Identifier: Apache-2.0
// Cross_Trigger_tb: self-checking testbench. A reference model of the
// cross-trigger interface runs on the same register writes, trigger inputs
// and channel inputs; every register read and trig_out / ch_out / irq_trig
// are compared with it every clock. Directed tests: reset values (GATE all
// ones), register read-back, each trigger input to each channel to each
// trigger output, software channel levels and pulses, gating, the channel
// inputs from the matrix, handshake outputs held until INTACK (and a set
// winning over INTACK), disable while outputs are latched, and a reset.
// Then a long random mix. Negative check: an INTACK of a non-handshake
// output and writes to read-only words change nothing.
`timescale 1ns/1ps
module Cross_Trigger_tb;
  localparam int NTRIG = 8, NCH = 4;
  logic        clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;
  logic        wen = 1'b0;
  logic [4:0]  waddr = '0, raddr = '0;
  logic [31:0] wdata = '0;
  logic [7:0] rdata;
  logic [NTRIG-1:0] trig_in = '0, trig_out;
  logic [NCH-1:0]   ch_in = '0, ch_out;
  logic        irq_trig;

  Cross_Trigger_top #(.NTRIG(NTRIG), .NCH(NCH)) u_dut (.*);

  int errors = 0;
  task automatic fail(input string m);
    $display("ERROR @%0t: %s", $time, m); errors++;
  endtask

  // ---------------- reference model ----------------
  bit       m_en;
  bit [3:0] m_app, m_pul, m_gate, m_cin, m_cout;
  bit [7:0] m_hsk, m_tin, m_tout;
  bit [3:0] m_inen [0:7];
  bit [3:0] m_outen [0:7];
  function automatic bit [3:0] m_local();
    m_local = m_app | m_pul;
    for (int i = 0; i < 8; i++) if (m_tin[i]) m_local |= m_inen[i];
  endfunction
  function automatic bit [31:0] m_read(input bit [4:0] a);
    case (a)
      0: m_read = m_en;
      2, 3: m_read = m_app;
      5: m_read = m_tin;
      6: m_read = m_tout;
      7: m_read = m_cin;
      8: m_read = m_cout;
      9: m_read = m_gate;
      10: m_read = m_hsk;
      11: m_read = 8;
      12: m_read = 4;
      default: m_read = (a >= 16 && a < 24) ? 32'(m_inen[a - 16]) : (a >= 24) ? 32'(m_outen[a - 24]) : 0;
    endcase
  endfunction
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      m_en = 0; m_app = 0; m_pul = 0; m_gate = 4'hF; m_cin = 0; m_cout = 0;
      m_hsk = 0; m_tin = 0; m_tout = 0;
      for (int i = 0; i < 8; i++) begin m_inen[i] = 0; m_outen[i] = 0; end
    end else begin
      bit [3:0] loc, ch;
      bit [7:0] raw, ack;
      loc = m_local();
      ch = loc | m_cin;
      for (int j = 0; j < 8; j++) raw[j] = |(ch & m_outen[j]);
      ack = (wen && waddr == 1) ? wdata[7:0] : 0;
      if (m_en) begin
        m_cout = loc & m_gate;
        m_tout = (m_tout & m_hsk & ~ack) | raw;
      end else begin
        m_cout = 0; m_tout = 0;
      end
      m_pul = (wen && waddr == 4) ? wdata[3:0] : 0;
      if (wen) begin
        if (waddr == 0) m_en = wdata[0];
        if (waddr == 2) m_app = m_app | wdata[3:0];
        if (waddr == 3) m_app = m_app & ~wdata[3:0];
        if (waddr == 9) m_gate = wdata[3:0];
        if (waddr == 10) m_hsk = wdata[7:0];
        if (waddr >= 16 && waddr < 24) m_inen[waddr - 16] = wdata[3:0];
        if (waddr >= 24) m_outen[waddr - 24] = wdata[3:0];
      end
      m_tin = trig_in; m_cin = ch_in;
    end
  end
  int nreads = 0, ntrig = 0, nirq = 0;
  always @(negedge clk) if (rst_n) begin
    #2;
    if (trig_out !== m_tout) fail($sformatf("trig_out %h, model %h", trig_out, m_tout));
    if (ch_out !== m_cout) fail($sformatf("ch_out %h, model %h", ch_out, m_cout));
    if (irq_trig !== |(m_tout & m_hsk)) fail("irq_trig differs from the model");
    if (rdata !== 8'(m_read(raddr))) fail($sformatf("read [%0d] = %h, model %h", raddr, rdata, m_read(raddr)));
    nreads++;
    if (|trig_out) ntrig++;
    if (irq_trig) nirq++;
  end

  // ---------------- tasks ----------------
  logic [7:0] rv;
  task automatic cycles(input int n);
    repeat (n) @(negedge clk);
  endtask
  task automatic wr(input int a, input logic [31:0] d);
    @(negedge clk);
    wen = 1'b1; waddr = 5'(a); wdata = d;
    @(negedge clk);
    wen = 1'b0; wdata = '0;
  endtask
  task automatic rd_exp(input int a, input logic [31:0] e);
    @(negedge clk);
    raddr = 5'(a);
    #1 rv = rdata;
    if (rv !== 8'(e)) fail($sformatf("read [%0d] = %h, expected %h", a, rv, e));
  endtask
  task automatic do_reset();
    @(negedge clk);
    rst_n = 1'b0; wen = 0; trig_in = 0; ch_in = 0;
    cycles(2);
    rst_n = 1'b1;
    cycles(1);
  endtask

  task automatic rnd_op();
    int k;
    k = $urandom_range(0, 99);
    if (k < 15) trig_in = trig_in ^ (8'(1) << $urandom_range(0, 7));
    else if (k < 20) trig_in = $urandom & $urandom;
    else if (k < 28) ch_in = $urandom;
    else if (k < 36) begin raddr = 5'($urandom); cycles(1); end
    else if (k < 44) wr(1, $urandom);
    else if (k < 48) wr(2, $urandom);
    else if (k < 52) wr(3, $urandom);
    else if (k < 58) wr(4, $urandom);
    else if (k < 62) wr(9, $urandom);
    else if (k < 66) wr(10, $urandom);
    else if (k < 74) wr($urandom_range(16, 23), $urandom);
    else if (k < 82) wr($urandom_range(24, 31), $urandom);
    else if (k < 84) wr(0, ($urandom_range(0, 7) != 0));
    else if (k < 87) wr($urandom_range(0, 31), $urandom);
    else cycles($urandom_range(1, 3));
  endtask

  initial begin
    cycles(3);
    rst_n = 1'b1;
    cycles(2);
    // reset values
    for (int a = 0; a < 32; a++) rd_exp(a, (a == 9) ? 32'hF : (a == 11) ? 8 : (a == 12) ? 4 : 0);
    // read-back
    for (int a = 16; a < 32; a++) begin wr(a, '1); rd_exp(a, 32'hF); wr(a, 0); rd_exp(a, 0); end
    wr(9, 0); rd_exp(9, 0); wr(9, '1); rd_exp(9, 32'hF);
    wr(10, '1); rd_exp(10, 32'hFF); wr(10, 0); rd_exp(10, 0);
    wr(2, '1); rd_exp(3, 32'hF); wr(3, '1); rd_exp(2, 0);
    wr(6, '1); wr(11, 0); rd_exp(6, 0); rd_exp(11, 8);   // read-only: ignored
    // disabled: nothing comes out
    wr(16, 32'h1); wr(24, 32'h1);
    trig_in = 8'h01; cycles(3);
    if (trig_out !== 0 || ch_out !== 0) fail("outputs while disabled");
    trig_in = 0;
    // every trigger input to every channel to every trigger output
    wr(0, 1);
    for (int i = 0; i < 8; i++)
      for (int c = 0; c < 4; c++) begin
        int j;
        j = (i + c) % 8;
        for (int a = 16; a < 32; a++) wr(a, 0);
        wr(16 + i, 32'(1) << c); wr(24 + j, 32'(1) << c);
        trig_in[i] = 1; cycles(3);
        if (trig_out !== 8'(1) << j) fail($sformatf("trigger %0d -> channel %0d -> output %0d: trig_out %h", i, c, j, trig_out));
        if (ch_out !== 4'(1) << c) fail($sformatf("trigger %0d: ch_out %h", i, ch_out));
        trig_in[i] = 0; cycles(3);
        if (trig_out !== 0) fail("pulse output did not fall");
      end
    // gating, channel inputs, software levels and pulses
    for (int a = 16; a < 32; a++) wr(a, 0);
    wr(16, 32'hF); wr(24, 32'hF); wr(25, 32'h5);
    wr(9, 32'h3); trig_in = 1; cycles(3);
    if (ch_out !== 4'h3) fail("GATE does not mask ch_out");
    trig_in = 0; wr(9, 32'hF);
    ch_in = 4'h4; cycles(3);
    if (trig_out !== 8'h03 || ch_out !== 0) fail("channel input from the matrix");
    ch_in = 0;
    wr(2, 32'h8); cycles(2);
    if (ch_out !== 4'h8 || trig_out !== 8'h01) fail("APPSET level");
    wr(3, 32'h8); cycles(2);
    if (ch_out !== 0) fail("APPCLEAR");
    wr(4, 32'h1);
    cycles(1);
    if (ch_out !== 4'h1) fail("APPPULSE: no channel event");
    cycles(1);
    if (ch_out !== 0) fail("APPPULSE longer than one clock");
    // handshake: latched until INTACK, INTACK of a pulse output is a no-op
    wr(10, 32'h01);
    wr(4, 32'h1); cycles(4);
    if (trig_out !== 8'h01 || !irq_trig) fail("handshake output not latched");
    wr(1, 32'hFE); cycles(2);
    if (trig_out !== 8'h01) fail("INTACK of other outputs cleared it");
    wr(1, 32'h01); cycles(2);
    if (trig_out !== 0 || irq_trig) fail("INTACK did not clear");
    wr(2, 32'h1); wr(1, 32'h01); cycles(2);
    if (trig_out !== 8'h03) fail("INTACK won over a held channel");
    wr(3, 32'h1); wr(1, 32'h01);
    wr(4, 32'h1); cycles(3);
    wr(0, 0); cycles(2);
    if (trig_out !== 0 || irq_trig) fail("disable did not clear latched outputs");
    wr(0, 1);
    do_reset();
    rd_exp(9, 32'hF); rd_exp(10, 0);
    // random mix
    for (int run = 0; run < 4; run++) begin
      wr(0, 1);
      for (int n = 0; n < 4000; n++) rnd_op();
    end
    $display("Cross_Trigger: %0d clocks checked, %0d with a trigger out, %0d with irq_trig", nreads, ntrig, nirq);
    if (ntrig < 1000 || nirq < 200) fail("random mix too thin");
    if (errors == 0) $display("TEST PASSED: Cross_Trigger");
    else $display("TEST FAILED: %0d errors", errors);
    $finish;
  end
  initial begin
    #50ms;
    $display("TEST FAILED: watchdog TIMEOUT");
    $finish;
  end
endmodule
