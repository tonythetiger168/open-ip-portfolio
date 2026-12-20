// SPDX-License-Identifier: Apache-2.0
// AXI4_Crossbar_tb: self-checking testbench. Two random AXI4 managers
// (AW and W as separate processes, so W may lead its AW; random VALID gaps
// and READY) and two subordinate memory models (random READY, in-order B
// and R with random latency, response OKAY or SLVERR by address).
// Scoreboards check that
//  - every AW / AR reaches the subordinate its address decodes to, with
//    {manager, ID}, address, length, size and burst unchanged, in the
//    manager's issue order; unmapped ones never reach a subordinate;
//  - every W beat reaches that subordinate in AW order, unchanged;
//  - every B and R beat reaches the manager that issued the request, with
//    its ID, in order, data and response unchanged; unmapped requests get
//    DECERR (one B; arlen + 1 R beats of 0 with RLAST on the last);
//  - after each phase every subordinate memory equals the reference.
// Phases: each manager alone and both together on each subordinate, all
// mixes of mapped and unmapped addresses, back-pressure on every channel,
// long bursts, address maps with overlaps (lowest subordinate wins) and
// disabled regions, random maps (one manager), a reset with traffic in
// flight. Negative checks: unmapped accesses (DECERR), a disabled region.
`timescale 1ns/1ps
module AXI4_Crossbar_tb;
  localparam int NM = 2, NS = 2, IDW = 4, MAXOUT = 4, OW = IDW + 1;
  logic clk = 1'b0, rst_n = 1'b0;
  always #5 clk = ~clk;

  logic [NS*32-1:0]  map_base = '0, map_mask = '0;
  logic [NS-1:0]     map_en = '0;
  logic [NM*IDW-1:0] s_awid = '0, s_arid = '0, s_bid, s_rid;
  logic [NM*32-1:0]  s_awaddr = '0, s_araddr = '0, s_wdata = '0, s_rdata;
  logic [NM*8-1:0]   s_awlen = '0, s_arlen = '0;
  logic [NM*3-1:0]   s_awsize = '0, s_arsize = '0;
  logic [NM*2-1:0]   s_awburst = '0, s_arburst = '0, s_bresp, s_rresp;
  logic [NM*4-1:0]   s_wstrb = '0;
  logic [NM-1:0]     s_awvalid = '0, s_awready, s_wlast = '0, s_wvalid = '0, s_wready;
  logic [NM-1:0]     s_bvalid, s_bready = '0, s_arvalid = '0, s_arready, s_rlast, s_rvalid, s_rready = '0;
  logic [NS*OW-1:0]  m_awid, m_bid = '0, m_arid, m_rid = '0;
  logic [NS*32-1:0]  m_awaddr, m_wdata, m_araddr, m_rdata = '0;
  logic [NS*8-1:0]   m_awlen, m_arlen;
  logic [NS*3-1:0]   m_awsize, m_arsize;
  logic [NS*2-1:0]   m_awburst, m_arburst, m_bresp = '0, m_rresp = '0;
  logic [NS*4-1:0]   m_wstrb;
  logic [NS-1:0]     m_awvalid, m_awready = '0, m_wlast, m_wvalid, m_wready = '0;
  logic [NS-1:0]     m_bvalid = '0, m_bready, m_arvalid, m_arready = '0, m_rlast = '0, m_rvalid = '0, m_rready;
  logic              dec_err;

  AXI4_Crossbar_top #(.NM(NM), .NS(NS), .IDW(IDW), .MAXOUT(MAXOUT)) u_dut (.*);

  int errors = 0;
  task automatic fail(input string m);
    $display("ERROR @%0t: %s", $time, m); errors++;
  endtask
  task automatic cycles(input int n);
    repeat (n) @(negedge clk);
  endtask

  // decode with the TB's own copy of the map rules
  function automatic int dec(input logic [31:0] a);
    dec = NS;
    for (int s = NS - 1; s >= 0; s--)
      if (map_en[s] && ((a ^ map_base[32 * s +: 32]) & map_mask[32 * s +: 32]) == 0) dec = s;
  endfunction
  function automatic logic [1:0] resp_of(input logic [31:0] a);
    // OKAY mostly; SLVERR, EXOKAY and DECERR from the subordinate for some addresses
    resp_of = (a[7:4] == 4'hF) ? 2'b10 : (a[7:4] == 4'hE) ? 2'b01 : (a[7:4] == 4'hD) ? 2'b11 : 2'b00;
  endfunction

  // ---------------- ring buffers (iverilog has no arrays of queues) ----------------
  localparam int QN = 4096;
  // per manager: issued AW / AR {id, addr, len, size, burst} awaiting a subordinate
  logic [48:0] awq [0:NM*QN-1]; int awq_h [0:NM-1], awq_t [0:NM-1];
  logic [48:0] arq [0:NM*QN-1]; int arq_h [0:NM-1], arq_t [0:NM-1];
  // per manager: W beats {strb, last, data} in issue order; W bursts {dec, len, addr}
  logic [36:0] wbq [0:NM*QN-1]; int wbq_h [0:NM-1], wbq_t [0:NM-1];
  logic [40:0] wdq [0:NM*QN-1]; int wdq_h [0:NM-1], wdq_t [0:NM-1];
  // per manager: expected B {id, resp}; expected R head {dec, id, len}
  logic [5:0]  bq  [0:NM*QN-1]; int bq_h [0:NM-1], bq_t [0:NM-1];
  logic [12:0] rq  [0:NM*QN-1]; int rq_h [0:NM-1], rq_t [0:NM-1];
  // per manager: R beats the subordinates sent {id, resp, last, data}
  logic [38:0] rbq [0:NM*QN-1]; int rbq_h [0:NM-1], rbq_t [0:NM-1];
  // per subordinate: accepted AW {mgr, id, addr, len} for W; pending B {mgr+id, resp}; pending AR
  logic [45:0] sawq [0:NS*QN-1]; int sawq_h [0:NS-1], sawq_t [0:NS-1];
  logic [6:0]  sbq  [0:NS*QN-1]; int sbq_h [0:NS-1], sbq_t [0:NS-1];
  logic [44:0] sarq [0:NS*QN-1]; int sarq_h [0:NS-1], sarq_t [0:NS-1];

  // subordinate memories and the reference (word index addr[11:2])
  logic [31:0] smem [0:NS*1024-1];
  logic [31:0] rmem [0:NS*1024-1];

  // ---------------- stimulus knobs ----------------
  int   n_wr [0:NM-1], n_rd [0:NM-1];          // transactions left to issue
  int   gap = 30, rdy = 70, srdy = 70, lat = 3;
  int   maxlen = 15, unm = 10;                 // % unmapped
  int   long_pct = 10;                         // % of bursts drawn from 0..maxlen (else 0..7)
  int   aw_late = 0;                           // % of AWs issued a few clocks after their W data
  bit   one_slave = 0; int only_s = 0;         // all traffic to one subordinate
  bit   free_addr = 0;                         // random-map phases: any address that decodes
  bit   active [0:NM-1];

  // pick an address for manager m: mostly mapped (inside m's half of a word range)
  function automatic logic [32:0] pick(input int m, input int len);   // {unmapped, address}
    logic [31:0] a;
    int s, w;
    if ($urandom_range(0, 99) < unm) begin
      a = $urandom;
      for (int k = 0; k < 16 && dec(a) != NS; k++) a = $urandom;
      if (dec(a) != NS) a = 32'hFFFF_FFF0;    // fallback; checked by dec() at issue
    end else begin
      s = one_slave ? only_s : $urandom_range(0, NS - 1);
      if (!map_en[s]) s = 1 - s;
      w = $urandom_range(0, 511 - len);
      a = (map_base[32 * s +: 32] & map_mask[32 * s +: 32]) | ($urandom & ~map_mask[32 * s +: 32]);
      if (!free_addr) a = (a & ~32'hFFF) | {20'h0, 1'(m), 9'(w), 2'b00};
    end
    pick = {dec(a) == NS, a};
  endfunction

  // ---------------- managers ----------------
  logic [NM-1:0] aw_acc = 0, w_acc = 0, ar_acc = 0;
  always @(posedge clk) begin
    aw_acc <= s_awvalid & s_awready;
    w_acc  <= s_wvalid & s_wready;
    ar_acc <= s_arvalid & s_arready;
  end
  int nwr = 0, nrd = 0, ndec = 0, nbeats = 0;
  for (genvar gm = 0; gm < NM; gm++) begin : g_mgr
    // AW: issue a write, queue its W burst
    initial begin
      forever begin
        @(negedge clk);
        if (!rst_n) begin s_awvalid[gm] = 0; continue; end
        if (s_awvalid[gm] && !aw_acc[gm]) continue;
        s_awvalid[gm] = 0;
        if (active[gm] && n_wr[gm] > 0 && $urandom_range(0, 99) >= gap) begin
          logic [31:0] a; bit d; int len; logic [IDW-1:0] id; logic [2:0] sz; logic [1:0] bu;
          len = ($urandom_range(0, 99) < long_pct) ? $urandom_range(0, maxlen) : $urandom_range(0, maxlen < 7 ? maxlen : 7);
          if (maxlen == 255 && $urandom_range(0, 4) == 0) len = 255;
          {d, a} = pick(gm, len);
          id = $urandom; sz = $urandom; bu = $urandom;
          awq[QN * gm + awq_t[gm] % QN] = {id, a, 8'(len), sz, bu}; awq_t[gm]++;
          wdq[QN * gm + wdq_t[gm] % QN] = {d, 8'(len), a}; wdq_t[gm]++;
          if ($urandom_range(0, 99) < aw_late) repeat ($urandom_range(1, 4)) @(negedge clk);
          {s_awid[IDW * gm +: IDW], s_awaddr[32 * gm +: 32], s_awlen[8 * gm +: 8], s_awsize[3 * gm +: 3], s_awburst[2 * gm +: 2]} =
            {id, a, 8'(len), sz, bu};
          s_awvalid[gm] = 1;
          bq[QN * gm + bq_t[gm] % QN] = {id, d ? 2'b11 : resp_of(a)}; bq_t[gm]++;
          n_wr[gm]--;
          if (d) ndec++;
          nwr++;
        end
      end
    end
    // W: the bursts in AW order, possibly ahead of their AW
    initial begin
      int left, beat;
      logic [40:0] cur;
      left = 0; beat = 0; cur = 0;
      forever begin
        @(negedge clk);
        if (!rst_n) begin s_wvalid[gm] = 0; left = 0; continue; end
        if (s_wvalid[gm] && !w_acc[gm]) continue;
        if (s_wvalid[gm] && w_acc[gm] && cur[40]) wbq_h[gm]++;     // taken by the decode-error subordinate
        s_wvalid[gm] = 0;
        if (left == 0 && wdq_h[gm] != wdq_t[gm]) begin
          cur = wdq[QN * gm + wdq_h[gm] % QN]; wdq_h[gm]++;
          left = 32'(cur[39:32]) + 1; beat = 0;
        end
        if (left > 0 && $urandom_range(0, 99) >= gap) begin
          logic [31:0] dt; logic [3:0] st; logic [31:0] wa; int s, wi;
          dt = $urandom; st = $urandom;
          s_wdata[32 * gm +: 32] = dt; s_wstrb[4 * gm +: 4] = st; s_wlast[gm] = (left == 1);
          s_wvalid[gm] = 1;
          wbq[QN * gm + wbq_t[gm] % QN] = {st, left == 1, dt}; wbq_t[gm]++;
          // the reference memory: mapped bursts land word by word
          if (!cur[40]) begin
            wa = cur[31:0];
            s = dec(wa);
            wi = (32'(wa[11:2]) + beat) % 1024;
            for (int b = 0; b < 4; b++) if (st[b]) rmem[1024 * s + wi][8 * b +: 8] = dt[8 * b +: 8];
          end
          left--; beat++;
        end else if (left > 0) begin
          s_wvalid[gm] = 0;
        end
      end
    end
    // AR
    initial begin
      forever begin
        @(negedge clk);
        if (!rst_n) begin s_arvalid[gm] = 0; continue; end
        if (s_arvalid[gm] && !ar_acc[gm]) continue;
        s_arvalid[gm] = 0;
        if (active[gm] && n_rd[gm] > 0 && $urandom_range(0, 99) >= gap) begin
          logic [31:0] a; bit d; int len; logic [IDW-1:0] id; logic [2:0] sz; logic [1:0] bu;
          len = ($urandom_range(0, 99) < long_pct) ? $urandom_range(0, maxlen) : $urandom_range(0, maxlen < 7 ? maxlen : 7);
          if (maxlen == 255 && $urandom_range(0, 4) == 0) len = 255;
          {d, a} = pick(gm, len);
          id = $urandom; sz = $urandom; bu = $urandom;
          {s_arid[IDW * gm +: IDW], s_araddr[32 * gm +: 32], s_arlen[8 * gm +: 8], s_arsize[3 * gm +: 3], s_arburst[2 * gm +: 2]} =
            {id, a, 8'(len), sz, bu};
          s_arvalid[gm] = 1;
          arq[QN * gm + arq_t[gm] % QN] = {id, a, 8'(len), sz, bu}; arq_t[gm]++;
          rq[QN * gm + rq_t[gm] % QN] = {d, id, 8'(len)}; rq_t[gm]++;
          n_rd[gm]--;
          if (d) ndec++;
          nrd++;
        end
      end
    end
    // B and R sinks
    int rbeat;
    initial rbeat = 0;
    always @(negedge rst_n) rbeat = 0;
    always @(negedge clk) begin
      s_bready[gm] = ($urandom_range(0, 99) < rdy);
      s_rready[gm] = ($urandom_range(0, 99) < rdy);
    end
    always @(posedge clk) if (rst_n) begin
      // unmapped AW / AR never reach a subordinate: retire them at the manager
      if (s_awvalid[gm] && s_awready[gm] && dec(s_awaddr[32 * gm +: 32]) == NS) begin
        if (awq[QN * gm + awq_h[gm] % QN][44:13] !== s_awaddr[32 * gm +: 32]) fail($sformatf("mgr %0d: AW order", gm));
        awq_h[gm]++;
      end
      if (s_arvalid[gm] && s_arready[gm] && dec(s_araddr[32 * gm +: 32]) == NS) begin
        if (arq[QN * gm + arq_h[gm] % QN][44:13] !== s_araddr[32 * gm +: 32]) fail($sformatf("mgr %0d: AR order", gm));
        arq_h[gm]++;
      end
      if (s_bvalid[gm] && s_bready[gm]) begin
        if (bq_h[gm] == bq_t[gm]) fail($sformatf("mgr %0d: B with no write outstanding", gm));
        else begin
          logic [5:0] e;
          e = bq[QN * gm + bq_h[gm] % QN]; bq_h[gm]++;
          if ({s_bid[IDW * gm +: IDW], s_bresp[2 * gm +: 2]} !== e)
            fail($sformatf("mgr %0d: B id/resp %h/%0d, expected %h/%0d", gm, s_bid[IDW * gm +: IDW], s_bresp[2 * gm +: 2], e[5:2], e[1:0]));
        end
      end
    end
    // R: sampled at the edge, compared just after it (the subordinate side
    // records what it sent at the same edge)
    always @(posedge clk) if (rst_n && s_rvalid[gm] && s_rready[gm]) begin : rchk
      logic [38:0] got, exp;
      logic [12:0] e;
      got = {s_rid[IDW * gm +: IDW], s_rresp[2 * gm +: 2], s_rlast[gm], s_rdata[32 * gm +: 32]};
      #1;
      nbeats++;
      if (rq_h[gm] == rq_t[gm]) fail($sformatf("mgr %0d: R with no read outstanding", gm));
      else begin
        e = rq[QN * gm + rq_h[gm] % QN];
        if (e[12]) exp = {e[11:8], 2'b11, rbeat == 32'(e[7:0]), 32'h0};
        else if (rbq_h[gm] == rbq_t[gm]) begin exp = 'x; fail($sformatf("mgr %0d: R beat no subordinate sent", gm)); end
        else begin exp = rbq[QN * gm + rbq_h[gm] % QN]; rbq_h[gm]++; end
        if (got !== exp) fail($sformatf("mgr %0d: R beat %h, expected %h", gm, got, exp));
        if (!e[12] && got[32] !== (rbeat == 32'(e[7:0]))) fail($sformatf("mgr %0d: RLAST on beat %0d of %0d", gm, rbeat, e[7:0] + 1));
        if (got[32]) begin rq_h[gm]++; rbeat = 0; end else rbeat++;
      end
    end
  end

  // ---------------- subordinates ----------------
  for (genvar gs = 0; gs < NS; gs++) begin : g_sub
    always @(negedge clk) begin
      m_awready[gs] = ($urandom_range(0, 99) < srdy);
      m_wready[gs]  = ($urandom_range(0, 99) < srdy);
      m_arready[gs] = ($urandom_range(0, 99) < srdy);
    end
    int wbeat, bdel, rdel, rbt;
    bit r_taken;
    initial begin wbeat = 0; bdel = 0; rdel = 0; rbt = 0; r_taken = 0; end
    always @(negedge rst_n) begin wbeat = 0; bdel = 0; rdel = 0; rbt = 0; end
    // AW, W, AR acceptance and checks
    always @(posedge clk) if (rst_n) begin
      if (m_awvalid[gs] && m_awready[gs]) begin : aw
        int mg;
        logic [48:0] e;
        mg = m_awid[OW * gs + IDW];
        if (dec(m_awaddr[32 * gs +: 32]) != gs) fail($sformatf("sub %0d: AW %h belongs elsewhere", gs, m_awaddr[32 * gs +: 32]));
        if (awq_h[mg] == awq_t[mg]) fail($sformatf("sub %0d: AW from mgr %0d with none issued", gs, mg));
        else begin
          e = awq[QN * mg + awq_h[mg] % QN]; awq_h[mg]++;
          if ({m_awid[OW * gs +: IDW], m_awaddr[32 * gs +: 32], m_awlen[8 * gs +: 8], m_awsize[3 * gs +: 3], m_awburst[2 * gs +: 2]} !== e)
            fail($sformatf("sub %0d: AW payload differs from mgr %0d's", gs, mg));
        end
        sawq[QN * gs + sawq_t[gs] % QN] = {1'(mg), m_awid[OW * gs +: IDW], m_awaddr[32 * gs +: 32], m_awlen[8 * gs +: 8], 1'b0};
        sawq_t[gs]++;
      end
      if (m_wvalid[gs] && m_wready[gs]) begin : w
        logic [45:0] h;
        int mg, wi;
        logic [36:0] e;
        if (sawq_h[gs] == sawq_t[gs]) fail($sformatf("sub %0d: W before any AW", gs));
        else begin
          h = sawq[QN * gs + sawq_h[gs] % QN];
          mg = h[45];
          e = wbq[QN * mg + wbq_h[mg] % QN]; wbq_h[mg]++;
          if ({m_wstrb[4 * gs +: 4], m_wlast[gs], m_wdata[32 * gs +: 32]} !== e) fail($sformatf("sub %0d: W beat differs from mgr %0d's", gs, mg));
          if (m_wlast[gs] !== (wbeat == 32'(h[8:1]))) fail($sformatf("sub %0d: WLAST on beat %0d of %0d", gs, wbeat, h[8:1] + 1));
          wi = (32'(h[20:11]) + wbeat) % 1024;
          for (int b = 0; b < 4; b++) if (m_wstrb[4 * gs + b]) smem[1024 * gs + wi][8 * b +: 8] = m_wdata[32 * gs + 8 * b +: 8];
          if (m_wlast[gs]) begin
            sbq[QN * gs + sbq_t[gs] % QN] = {h[45:41], resp_of(h[40:9])}; sbq_t[gs]++;
            sawq_h[gs]++; wbeat = 0;
          end else wbeat++;
        end
      end
      if (m_arvalid[gs] && m_arready[gs]) begin : ar
        int mg;
        logic [48:0] e;
        mg = m_arid[OW * gs + IDW];
        if (dec(m_araddr[32 * gs +: 32]) != gs) fail($sformatf("sub %0d: AR %h belongs elsewhere", gs, m_araddr[32 * gs +: 32]));
        if (arq_h[mg] == arq_t[mg]) fail($sformatf("sub %0d: AR from mgr %0d with none issued", gs, mg));
        else begin
          e = arq[QN * mg + arq_h[mg] % QN]; arq_h[mg]++;
          if ({m_arid[OW * gs +: IDW], m_araddr[32 * gs +: 32], m_arlen[8 * gs +: 8], m_arsize[3 * gs +: 3], m_arburst[2 * gs +: 2]} !== e)
            fail($sformatf("sub %0d: AR payload differs from mgr %0d's", gs, mg));
        end
        sarq[QN * gs + sarq_t[gs] % QN] = {m_arid[OW * gs +: OW], m_araddr[32 * gs +: 32], m_arlen[8 * gs +: 8]};
        sarq_t[gs]++;
      end
      // B and R handshakes: record what the subordinate sent
      if (m_bvalid[gs] && m_bready[gs]) begin sbq_h[gs]++; bdel = $urandom_range(0, lat); end
      r_taken = m_rvalid[gs] && m_rready[gs];
      if (m_rvalid[gs] && m_rready[gs]) begin : r
        int mg;
        mg = m_rid[OW * gs + IDW];
        rbq[QN * mg + rbq_t[mg] % QN] = {m_rid[OW * gs +: IDW], m_rresp[2 * gs +: 2], m_rlast[gs], m_rdata[32 * gs +: 32]};
        rbq_t[mg]++;
        if (m_rlast[gs]) begin sarq_h[gs]++; rbt = 0; rdel = $urandom_range(0, lat); end else rbt++;
      end
    end
    // drive B and R (in order, after a random delay)
    always @(negedge clk) begin
      if (!rst_n) begin m_bvalid[gs] = 0; m_rvalid[gs] = 0; end
      else begin
        if (bdel > 0) begin bdel--; m_bvalid[gs] = 0; end
        else if (sbq_h[gs] != sbq_t[gs]) begin
          logic [6:0] b;
          b = sbq[QN * gs + sbq_h[gs] % QN];
          m_bid[OW * gs +: OW] = b[6:2]; m_bresp[2 * gs +: 2] = b[1:0]; m_bvalid[gs] = 1;
        end else m_bvalid[gs] = 0;
        if (rdel > 0) begin rdel--; m_rvalid[gs] = 0; end
        else if (m_rvalid[gs] && !r_taken) ;                  // a real subordinate holds the beat
        else if (sarq_h[gs] != sarq_t[gs]) begin
          logic [44:0] a;
          int wi;
          a = sarq[QN * gs + sarq_h[gs] % QN];
          wi = (32'(a[19:10]) + rbt) % 1024;
          m_rid[OW * gs +: OW] = a[44:40]; m_rdata[32 * gs +: 32] = smem[1024 * gs + wi];
          m_rresp[2 * gs +: 2] = resp_of(a[39:8]); m_rlast[gs] = (rbt == 32'(a[7:0])); m_rvalid[gs] = 1;
        end else m_rvalid[gs] = 0;
      end
    end
  end

  // ---------------- AXI stability on every channel the crossbar drives ----------------
  // a VALID that was not taken stays, with its payload, until READY
  logic [NS*(OW+45)-1:0] p_aw, p_ar;
  logic [NS*37-1:0]      p_w;
  logic [NM*6-1:0]       p_b;
  logic [NM*39-1:0]      p_r;
  logic [NS-1:0] h_aw = 0, h_ar = 0, h_w = 0;
  logic [NM-1:0] h_b = 0, h_r = 0;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin h_aw <= 0; h_ar <= 0; h_w <= 0; h_b <= 0; h_r <= 0; end
    else begin
      for (int s = 0; s < NS; s++) begin
        if (h_aw[s] && (!m_awvalid[s] || p_aw[(OW+45) * s +: OW+45] !== {m_awid[OW * s +: OW], m_awaddr[32 * s +: 32], m_awlen[8 * s +: 8], m_awsize[3 * s +: 3], m_awburst[2 * s +: 2]}))
          fail($sformatf("sub %0d: AW withdrawn or changed before AWREADY", s));
        if (h_ar[s] && (!m_arvalid[s] || p_ar[(OW+45) * s +: OW+45] !== {m_arid[OW * s +: OW], m_araddr[32 * s +: 32], m_arlen[8 * s +: 8], m_arsize[3 * s +: 3], m_arburst[2 * s +: 2]}))
          fail($sformatf("sub %0d: AR withdrawn or changed before ARREADY", s));
        if (h_w[s] && (!m_wvalid[s] || p_w[37 * s +: 37] !== {m_wstrb[4 * s +: 4], m_wlast[s], m_wdata[32 * s +: 32]}))
          fail($sformatf("sub %0d: W withdrawn or changed before WREADY", s));
        h_aw[s] <= m_awvalid[s] && !m_awready[s];
        h_ar[s] <= m_arvalid[s] && !m_arready[s];
        h_w[s]  <= m_wvalid[s] && !m_wready[s];
        p_aw[(OW+45) * s +: OW+45] <= {m_awid[OW * s +: OW], m_awaddr[32 * s +: 32], m_awlen[8 * s +: 8], m_awsize[3 * s +: 3], m_awburst[2 * s +: 2]};
        p_ar[(OW+45) * s +: OW+45] <= {m_arid[OW * s +: OW], m_araddr[32 * s +: 32], m_arlen[8 * s +: 8], m_arsize[3 * s +: 3], m_arburst[2 * s +: 2]};
        p_w[37 * s +: 37] <= {m_wstrb[4 * s +: 4], m_wlast[s], m_wdata[32 * s +: 32]};
      end
      for (int m = 0; m < NM; m++) begin
        if (h_b[m] && (!s_bvalid[m] || p_b[6 * m +: 6] !== {s_bid[IDW * m +: IDW], s_bresp[2 * m +: 2]}))
          fail($sformatf("mgr %0d: B withdrawn or changed before BREADY", m));
        if (h_r[m] && (!s_rvalid[m] || p_r[39 * m +: 39] !== {s_rid[IDW * m +: IDW], s_rresp[2 * m +: 2], s_rlast[m], s_rdata[32 * m +: 32]}))
          fail($sformatf("mgr %0d: R withdrawn or changed before RREADY", m));
        h_b[m] <= s_bvalid[m] && !s_bready[m];
        h_r[m] <= s_rvalid[m] && !s_rready[m];
        p_b[6 * m +: 6] <= {s_bid[IDW * m +: IDW], s_bresp[2 * m +: 2]};
        p_r[39 * m +: 39] <= {s_rid[IDW * m +: IDW], s_rresp[2 * m +: 2], s_rlast[m], s_rdata[32 * m +: 32]};
      end
    end
  end

  // ---------------- phases ----------------
  task automatic set_map(input logic [31:0] b0, input logic [31:0] k0, input logic [31:0] b1, input logic [31:0] k1,
                         input logic [1:0] en);
    map_base = {b1, b0}; map_mask = {k1, k0}; map_en = en;
  endtask
  task automatic run(input int w0, input int r0, input int w1, input int r1, input int tmo);
    int k;
    n_wr[0] = w0; n_rd[0] = r0; n_wr[1] = w1; n_rd[1] = r1;
    active[0] = (w0 + r0) > 0; active[1] = (w1 + r1) > 0;
    k = 0;
    while (k < tmo && (n_wr[0] + n_rd[0] + n_wr[1] + n_rd[1] > 0 || bq_h[0] != bq_t[0] || bq_h[1] != bq_t[1] ||
                       rq_h[0] != rq_t[0] || rq_h[1] != rq_t[1] || s_awvalid != 0 || s_arvalid != 0)) begin
      cycles(1); k++;
    end
    if (k >= tmo) fail("phase did not drain (deadlock or lost response)");
    active[0] = 0; active[1] = 0;
    cycles(5);
  endtask
  task automatic check_mem();
    for (int i = 0; i < NS * 1024; i++)
      if (smem[i] !== rmem[i]) begin
        fail($sformatf("subordinate %0d word %0d: %h, reference %h", i / 1024, i % 1024, smem[i], rmem[i]));
        i = NS * 1024;
      end
  endtask

  initial begin
    for (int m = 0; m < NM; m++) begin
      awq_h[m] = 0; awq_t[m] = 0; arq_h[m] = 0; arq_t[m] = 0; wbq_h[m] = 0; wbq_t[m] = 0;
      wdq_h[m] = 0; wdq_t[m] = 0; bq_h[m] = 0; bq_t[m] = 0; rq_h[m] = 0; rq_t[m] = 0;
      rbq_h[m] = 0; rbq_t[m] = 0; n_wr[m] = 0; n_rd[m] = 0; active[m] = 0;
    end
    for (int s = 0; s < NS; s++) begin
      sawq_h[s] = 0; sawq_t[s] = 0; sbq_h[s] = 0; sbq_t[s] = 0; sarq_h[s] = 0; sarq_t[s] = 0;
    end
    for (int i = 0; i < NS * 1024; i++) begin smem[i] = $urandom; rmem[i] = smem[i]; end
    cycles(3);
    rst_n = 1'b1;
    cycles(2);
    if (s_awready !== 0 || s_bvalid !== 0 || m_awvalid !== 0 || m_arvalid !== 0) fail("outputs after reset");
    // nothing mapped: every access is a decode error
    unm = 100;
    run(5, 5, 5, 5, 5000);
    // two regions, 0x1xxx_xxxx and 0x2xxx_xxxx
    set_map(32'h1000_0000, 32'hF000_0000, 32'h2000_0000, 32'hF000_0000, 2'b11);
    unm = 0; maxlen = 15;
    for (int p = 0; p < 4; p++) begin                 // each manager alone and both, each subordinate
      one_slave = (p < 2); only_s = p % 2;
      run(40, 40, 0, 0, 20000);
      run(0, 0, 40, 40, 20000);
      run(40, 40, 40, 40, 40000);
    end
    one_slave = 0;
    check_mem();
    // mixes with unmapped addresses and back-pressure
    for (int p = 0; p < 6; p++) begin
      unm = (p < 3) ? 15 : 40;
      rdy  = (p % 3 == 0) ? 100 : (p % 3 == 1) ? 20 : 70;
      srdy = (p % 3 == 0) ? 100 : (p % 3 == 1) ? 20 : 70;
      gap  = (p % 2) ? 0 : 50;
      lat  = (p % 3 == 1) ? 12 : 2;
      run(100, 100, 100, 100, 200000);
    end
    check_mem();
    // long bursts (also unmapped ones), AWs after their W data
    unm = 10; maxlen = 255; long_pct = 60; rdy = 80; srdy = 80; gap = 10; lat = 3;
    run(30, 30, 30, 30, 400000);
    unm = 60;
    run(20, 20, 20, 20, 400000);
    maxlen = 15; long_pct = 10; unm = 10; aw_late = 50;
    run(60, 20, 60, 20, 100000);
    aw_late = 0;
    check_mem();
    // overlapping regions (subordinate 0 wins) and a disabled region
    set_map(32'h1000_0000, 32'hF000_0000, 32'h1000_0000, 32'hFF00_0000, 2'b11);
    unm = 20;
    run(40, 40, 40, 40, 40000);
    set_map(32'h1000_0000, 32'hF000_0000, 32'h2000_0000, 32'hF000_0000, 2'b10);
    run(40, 40, 40, 40, 40000);
    set_map(32'h1000_0000, 32'hF000_0000, 32'h2000_0000, 32'hF000_0000, 2'b01);
    run(40, 40, 40, 40, 40000);
    check_mem();
    // random maps, one manager, any address in a region
    free_addr = 1;
    for (int p = 0; p < 12; p++) begin
      logic [31:0] k0, k1;
      k0 = $urandom | ((p < 8) ? 32'h8000_0000 : 32'h4000_0000); k1 = $urandom | ((p < 8) ? 32'h8000_0000 : 32'h4000_0000);
      set_map($urandom, k0, $urandom, k1, 2'($urandom) | 2'b01);
      unm = 20;
      if (p % 2) run(30, 30, 0, 0, 40000); else run(0, 0, 30, 30, 40000);
    end
    free_addr = 0;
    check_mem();
    // reset with traffic in flight
    set_map(32'h1000_0000, 32'hF000_0000, 32'h2000_0000, 32'hF000_0000, 2'b11);
    unm = 10; srdy = 30; lat = 8;
    n_wr[0] = 50; n_rd[0] = 50; n_wr[1] = 50; n_rd[1] = 50; active[0] = 1; active[1] = 1;
    cycles(150);
    @(negedge clk); rst_n = 1'b0;
    active[0] = 0; active[1] = 0;
    cycles(2);
    for (int m = 0; m < NM; m++) begin
      awq_h[m] = awq_t[m]; arq_h[m] = arq_t[m]; wbq_h[m] = wbq_t[m]; wdq_h[m] = wdq_t[m];
      bq_h[m] = bq_t[m]; rq_h[m] = rq_t[m]; rbq_h[m] = rbq_t[m];
    end
    for (int s = 0; s < NS; s++) begin sawq_h[s] = sawq_t[s]; sbq_h[s] = sbq_t[s]; sarq_h[s] = sarq_t[s]; end
    for (int i = 0; i < NS * 1024; i++) rmem[i] = smem[i];
    rst_n = 1'b1;
    cycles(3);
    if (m_awvalid !== 0 || m_arvalid !== 0 || s_bvalid !== 0 || s_rvalid !== 0) fail("outputs after a reset in flight");
    srdy = 70; lat = 3;
    run(50, 50, 50, 50, 100000);
    check_mem();
    $display("AXI4_Crossbar: %0d writes, %0d reads (%0d unmapped), %0d R beats", nwr, nrd, ndec, nbeats);
    if (nwr < 1500 || nrd < 1500 || ndec < 200) fail("too little traffic");
    if (errors == 0) $display("TEST PASSED: AXI4_Crossbar");
    else $display("TEST FAILED: %0d errors", errors);
    $finish;
  end
  initial begin
    #60ms;
    $display("TEST FAILED: watchdog TIMEOUT");
    $finish;
  end
endmodule
