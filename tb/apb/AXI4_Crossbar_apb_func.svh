// SPDX-License-Identifier: Apache-2.0
// AXI4_Crossbar-specific part of tb/AXI4_Crossbar_apb_tb.sv. The core TB
// (tb/AXI4_Crossbar_tb.sv) has the full random mix with many outstanding
// bursts; this part programs the address map through MAP_BASE / MAP_MASK /
// MAP_EN and drives the AXI pins:
// - two managers, one burst at a time each (both run at once, so the
//   subordinates see contention), W sometimes before AW, random gaps and
//   ready; two memory-less subordinates that check W data against the
//   manager's burst and return R data computed from the address, with
//   every RESP value;
// - the reset map, random maps, a disabled region, an all-unmapped map;
// - DECERR: unmapped accesses latch it (masked: irq low), irq when
//   enabled, W1C; a map that covers every address leaves it clear.
logic [1:0]  x_go = 0, x_busy = 0;
int          x_maxlen = 15, x_rdy = 80;
int          x_n [0:1];                        // bursts done per manager
logic [31:0] x_mb [0:1], x_mk [0:1];
logic [1:0]  x_me;
logic [31:0] x_wexp [0:2 * 256 - 1];           // W data of each manager's burst
// subordinate state: AW / AR rings (4 deep), W / R beat counts, B / R heads
logic [44:0] x_aw [0:7], x_ar [0:7];           // {id[4:0], len, addr}
int          x_awh [0:1], x_awt [0:1], x_arh [0:1], x_art [0:1];
int          x_wb [0:1], x_rb [0:1];
logic [6:0]  x_b [0:7];                        // {id, resp}
int          x_bh [0:1], x_bt [0:1];
logic [1:0]  x_bacc = 0, x_racc = 0;           // B / R beat taken at the last posedge
logic [1:0]  x_mawacc = 0, x_mwacc = 0, x_maracc = 0, x_mbacc = 0, x_mracc = 0;
logic [31:0] x_cnt_dec = 0;
int          x_rcnt [0:1];                     // R beats taken in the current burst

function automatic logic [1:0] x_resp(input logic [31:0] a);
  x_resp = a[5:4];                             // OKAY, EXOKAY, SLVERR, DECERR by address
endfunction
function automatic logic [31:0] x_rdata(input logic [31:0] a, input int beat);
  x_rdata = {a[15:0] ^ 16'(beat), a[31:16] ^ a[15:0]} ^ 32'hA5C3_0F96;
endfunction
function automatic int x_dec(input logic [31:0] a);
  x_dec = 2;
  for (int s = 1; s >= 0; s--) if (x_me[s] && ((a ^ x_mb[s]) & x_mk[s]) == 0) x_dec = s;
endfunction

initial begin
  s_awid = 0; s_awaddr = 0; s_awlen = 0; s_awsize = 0; s_awburst = 0; s_awvalid = 0;
  s_wdata = 0; s_wstrb = 0; s_wlast = 0; s_wvalid = 0; s_bready = 0;
  s_arid = 0; s_araddr = 0; s_arlen = 0; s_arsize = 0; s_arburst = 0; s_arvalid = 0; s_rready = 0;
  m_awready = 0; m_wready = 0; m_bid = 0; m_bresp = 0; m_bvalid = 0;
  m_arready = 0; m_rid = 0; m_rdata = 0; m_rresp = 0; m_rlast = 0; m_rvalid = 0;
  x_mb[0] = 0; x_mb[1] = 32'h8000_0000; x_mk[0] = 32'h8000_0000; x_mk[1] = 32'h8000_0000; x_me = 3;
  for (int s = 0; s < 2; s++) begin
    x_awh[s] = 0; x_awt[s] = 0; x_arh[s] = 0; x_art[s] = 0; x_wb[s] = 0; x_rb[s] = 0;
    x_bh[s] = 0; x_bt[s] = 0; x_n[s] = 0; x_rcnt[s] = 0;
  end
end

// ---- subordinates: capture at posedge (pre-edge values), drive at negedge
always @(posedge PCLK) begin : x_sub
  logic [44:0] e;
  int          g;
  x_bacc <= m_bvalid & m_bready;
  x_racc <= m_rvalid & m_rready;
  x_mawacc <= s_awvalid & s_awready; x_mwacc <= s_wvalid & s_wready;
  x_maracc <= s_arvalid & s_arready; x_mbacc <= s_bvalid & s_bready; x_mracc <= s_rvalid & s_rready;
  if (PRESETN) for (int s = 0; s < 2; s++) begin
    if (m_awvalid[s] && m_awready[s]) begin
      x_aw[4 * s + x_awt[s] % 4] = {m_awid[5 * s +: 5], m_awlen[8 * s +: 8], m_awaddr[32 * s +: 32]};
      x_awt[s]++;
      if (x_dec(m_awaddr[32 * s +: 32]) != s) fail("xbar: AW routed to the wrong subordinate");
    end
    if (m_wvalid[s] && m_wready[s]) begin
      if (x_awh[s] == x_awt[s]) fail("xbar: W beat before its AW reached the subordinate");
      else begin
        e = x_aw[4 * s + x_awh[s] % 4];
        g = e[44];
        if (m_wdata[32 * s +: 32] !== x_wexp[256 * g + x_wb[s]] || m_wstrb[4 * s +: 4] !== 4'hF)
          fail("xbar: W data");
        if (m_wlast[s] !== (x_wb[s] == e[39:32])) fail("xbar: WLAST");
        if (m_wlast[s]) begin
          x_b[4 * s + x_bt[s] % 4] = {e[44:40], x_resp(e[31:0])}; x_bt[s]++;
          x_awh[s]++; x_wb[s] = 0;
        end else x_wb[s]++;
      end
    end
    if (m_arvalid[s] && m_arready[s]) begin
      x_ar[4 * s + x_art[s] % 4] = {m_arid[5 * s +: 5], m_arlen[8 * s +: 8], m_araddr[32 * s +: 32]};
      x_art[s]++;
      if (x_dec(m_araddr[32 * s +: 32]) != s) fail("xbar: AR routed to the wrong subordinate");
    end
  end
end
always @(negedge PCLK) if (PRESETN) for (int s = 0; s < 2; s++) begin
  logic [44:0] e;
  m_awready[s] = ($urandom_range(0, 99) < x_rdy) && (x_awt[s] - x_awh[s] < 4);
  m_wready[s]  = ($urandom_range(0, 99) < x_rdy);
  m_arready[s] = ($urandom_range(0, 99) < x_rdy) && (x_art[s] - x_arh[s] < 4);
  if (x_bacc[s]) begin m_bvalid[s] = 0; x_bh[s]++; end
  if (!m_bvalid[s] && x_bh[s] != x_bt[s] && $urandom_range(0, 99) < x_rdy) begin
    {m_bid[5 * s +: 5], m_bresp[2 * s +: 2]} = x_b[4 * s + x_bh[s] % 4];
    m_bvalid[s] = 1;
  end
  if (x_racc[s]) begin
    m_rvalid[s] = 0;
    if (m_rlast[s]) begin x_arh[s]++; x_rb[s] = 0; end else x_rb[s]++;
  end
  if (!m_rvalid[s] && x_arh[s] != x_art[s] && $urandom_range(0, 99) < x_rdy) begin
    e = x_ar[4 * s + x_arh[s] % 4];
    m_rid[5 * s +: 5] = e[44:40]; m_rresp[2 * s +: 2] = x_resp(e[31:0]);
    m_rdata[32 * s +: 32] = x_rdata(e[31:0], x_rb[s]);
    m_rlast[s] = (x_rb[s] == e[39:32]);
    m_rvalid[s] = 1;
  end
end

// ---- managers: one burst at a time, while x_go
for (genvar g = 0; g < 2; g++) begin : x_mgr
  initial forever begin : run
    logic [31:0] a;
    logic [3:0]  id;
    int          len, beat, dly, t, k;
    logic [1:0]  er;
    bit          aw_done, wr_op;
    @(negedge PCLK);
    if (x_go[g]) begin
      x_busy[g] = 1;
      a = $urandom;
      id = $urandom;
      len = ($urandom_range(0, 9) == 0) ? $urandom_range(0, x_maxlen) : $urandom_range(0, x_maxlen < 3 ? x_maxlen : 3);
      if (x_maxlen == 255 && $urandom_range(0, 2) == 0) len = 255;
      t = x_dec(a);
      er = (t == 2) ? 2'b11 : x_resp(a);
      if (t == 2) x_cnt_dec++;
      wr_op = $urandom_range(0, 1);
      if (wr_op) begin
        for (int b = 0; b <= len; b++) x_wexp[256 * g + b] = $urandom;
        dly = ($urandom_range(0, 3) == 0) ? $urandom_range(1, 4) : 0;   // W first
        aw_done = 0; beat = 0;
        while (!aw_done || beat <= len) begin
          if (x_mawacc[g]) begin aw_done = 1; s_awvalid[g] = 0; end
          if (x_mwacc[g]) begin beat++; s_wvalid[g] = 0; end
          if (!aw_done && !s_awvalid[g]) begin
            if (dly > 0) dly--;
            else begin
              {s_awid[4 * g +: 4], s_awaddr[32 * g +: 32], s_awlen[8 * g +: 8]} = {id, a, 8'(len)};
              s_awsize[3 * g +: 3] = $urandom; s_awburst[2 * g +: 2] = $urandom;
              s_awvalid[g] = 1;
            end
          end
          if (beat <= len && !s_wvalid[g] && $urandom_range(0, 99) < x_rdy) begin
            s_wdata[32 * g +: 32] = x_wexp[256 * g + beat]; s_wstrb[4 * g +: 4] = 4'hF;
            s_wlast[g] = (beat == len); s_wvalid[g] = 1;
          end
          if (!aw_done || beat <= len) @(negedge PCLK);
        end
        k = 0;
        while (!x_mbacc[g] && k < 2000) begin
          s_bready[g] = ($urandom_range(0, 99) < x_rdy);
          @(negedge PCLK); k++;
        end
        s_bready[g] = 0; s_wstrb[4 * g +: 4] = 0;
        if (k == 2000) fail("xbar: no B");
      end else begin
        s_arid[4 * g +: 4] = id; s_araddr[32 * g +: 32] = a; s_arlen[8 * g +: 8] = len;
        s_arsize[3 * g +: 3] = $urandom; s_arburst[2 * g +: 2] = $urandom;
        s_arvalid[g] = 1;
        k = 0;
        while (!x_maracc[g] && k < 2000) begin @(negedge PCLK); k++; end
        s_arvalid[g] = 0;
        beat = 0; k = 0;
        while (beat <= len && k < 20000) begin
          s_rready[g] = ($urandom_range(0, 99) < x_rdy);
          @(negedge PCLK); k++;
          if (x_mracc[g]) beat++;
        end
        s_rready[g] = 0;
        if (beat <= len) fail("xbar: R beats missing");
      end
      x_n[g]++;
      x_busy[g] = 0;
    end
  end
  // R / B checks at the posedge the beat is taken
  always @(posedge PCLK) if (PRESETN && x_busy[g]) begin
    if (s_bvalid[g] && s_bready[g]) begin
      if (s_bid[4 * g +: 4] !== s_awid[4 * g +: 4]) fail("xbar: BID");
      if (s_bresp[2 * g +: 2] !== ((x_dec(s_awaddr[32 * g +: 32]) == 2) ? 2'b11 : x_resp(s_awaddr[32 * g +: 32])))
        fail("xbar: BRESP");
    end
    if (s_rvalid[g] && s_rready[g]) begin : rchk
      logic [31:0] ad;
      ad = s_araddr[32 * g +: 32];
      if (s_rid[4 * g +: 4] !== s_arid[4 * g +: 4]) fail("xbar: RID");
      if (x_dec(ad) == 2) begin
        if (s_rresp[2 * g +: 2] !== 2'b11 || s_rdata[32 * g +: 32] !== 0) fail("xbar: unmapped R beat");
      end else if (s_rresp[2 * g +: 2] !== x_resp(ad)) fail("xbar: RRESP");
      else if (s_rdata[32 * g +: 32] !== x_rdata(ad, x_rcnt[g])) fail("xbar: RDATA");
      if (s_rlast[g] !== (x_rcnt[g] == s_arlen[8 * g +: 8])) fail("xbar: RLAST");
    end
  end
end
always @(posedge PCLK) for (int g = 0; g < 2; g++)
  if (s_rvalid[g] && s_rready[g]) x_rcnt[g] <= s_rlast[g] ? 0 : x_rcnt[g] + 1;

task automatic x_map(input logic [31:0] b0, input logic [31:0] k0, input logic [31:0] b1,
                     input logic [31:0] k1, input logic [1:0] en);
  x_mb[0] = b0; x_mk[0] = k0; x_mb[1] = b1; x_mk[1] = k1; x_me = en;
  wr(A_MAP_BASE0, b0); wr(A_MAP_MASK0, k0); wr(A_MAP_BASE1, b1); wr(A_MAP_MASK1, k1);
  wr(A_MAP_EN, {30'h0, en});
endtask
// run until each manager finished n more bursts, then wait for idle
task automatic x_run(input int n);
  int n0, n1, k;
  n0 = x_n[0] + n; n1 = x_n[1] + n;
  x_go = 2'b11; k = 0;
  while ((x_n[0] < n0 || x_n[1] < n1) && k < 400000) begin cycles(1); k++; end
  x_go = 0; k = 0;
  while (x_busy != 0 && k < 40000) begin cycles(1); k++; end
  if (x_busy != 0 || x_n[0] < n0 || x_n[1] < n1) fail("xbar: traffic stalled");
  cycles(4);
endtask

task automatic ip_func;
  logic [31:0] d0;
  wr(A_IRQ_ENABLE, 0); wr(A_IRQ_STATUS, 1);
  rd_exp(A_FLAGS, 0);                          // no stream registers
  // reset map: every address is mapped
  x_map(0, 32'h8000_0000, 32'h8000_0000, 32'h8000_0000, 2'b11);
  x_run(40);
  rd_exp(A_IRQ_STATUS, 0);
  // all-unmapped: DECERR latched, masked irq stays low
  x_map(32'hFFFF_FFFF, 32'hFFFF_FFFF, 0, 0, 2'b00);
  x_run(10);
  rd_exp(A_IRQ_STATUS, 1);
  if (irq !== 0) fail("irq with DECERR masked");
  wr(A_IRQ_ENABLE, 1);
  if (irq !== 1) fail("no irq for DECERR");
  wr(A_IRQ_STATUS, 1); rd_exp(A_IRQ_STATUS, 0);
  if (irq !== 0) fail("irq after W1C");
  // random maps, some holes, one region disabled now and then, every map bit
  for (int p = 0; p < 12; p++) begin
    d0 = $urandom;
    x_map(d0, $urandom | ((p % 2) ? 32'h8000_0000 : 32'h4000_0000), ~d0,
          $urandom | ((p % 2) ? 32'h4000_0000 : 32'h8000_0000), (p % 4 == 3) ? 2'(p / 4) : 2'b11);
    x_rdy = (p % 3 == 0) ? 40 : 90;
    x_run(25);
  end
  // long bursts
  x_maxlen = 255; x_rdy = 95;
  x_map(0, 32'h8000_0000, 32'h8000_0000, 32'hC000_0000, 2'b11);  // 0xC.. unmapped
  x_run(12);
  x_maxlen = 15; x_rdy = 80;
  wr(A_IRQ_ENABLE, 0); wr(A_IRQ_STATUS, 1);
  // a DECERR left pending into reset
  x_map(32'hFFFF_FFFF, 32'hFFFF_FFFF, 0, 0, 2'b00);
  x_run(2);
  rd_exp(A_IRQ_STATUS, 1);
  wr(A_IRQ_ENABLE, 1);
  x_map(0, 32'h8000_0000, 32'h8000_0000, 32'h8000_0000, 2'b11);
  if (x_cnt_dec == 0) fail("xbar: no unmapped accesses");
  $display("AXI4_Crossbar_apb: %0d + %0d bursts, %0d unmapped", x_n[0], x_n[1], x_cnt_dec);
endtask
