// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Interrupt_Controller_top v1.0: a GIC-style interrupt controller for small
// multi-core systems: one distributor and NCPU CPU interfaces behind a
// word-indexed register port.
// ----------------------------------------------------------------------------
//  - 32 interrupt IDs. IDs 0..7 are software-generated (SGI, raised by a
//    write to SGIR); IDs 8..31 are peripheral lines irq_in[23:0], synchronous
//    to clk, each configurable as level (CFG bit 0) or rising edge (1).
//  - Per ID: enable, pending, active, a 4-bit priority (byte field [7:4],
//    0 is the highest) and an NCPU-bit target mask. Pending is a latch (set
//    by an edge, an ISPEND write or SGIR; cleared by ICPEND or by an
//    acknowledge; an edge in the clock of its acknowledge is kept) ORed,
//    for a level ID, with the registered line.
//  - CPU c sees the highest-priority ID (lowest ID on a tie) that is
//    enabled, pending, not active and targets c. It is signalled on
//    irq_out[c] (registered) when the distributor and CPU interface c are
//    enabled, its priority is below the priority mask PMR and below the
//    running priority RPR (the highest priority active ID that c
//    acknowledged): an ID of higher priority preempts.
//  - A read of IAR acknowledges the signalled ID (it becomes active, owned
//    by c, its pending latch clears) and returns it; with nothing signalled
//    it returns 1023 (spurious) and changes nothing. An EOIR write of an ID
//    that is active and owned by c deactivates it; any other EOIR write sets
//    eoi_err for one clock and changes nothing.
//  - Register port: wen with waddr / wdata writes the word at waddr; rdata
//    is the word at raddr (combinational); ren marks a read access, used for
//    the IAR side effect. Indices (words):
//      0 CTRL     [0] distributor enable
//      1 TYPE     RO {NCPU[11:8], NIRQ[7:0]} with [15:12] = 4 priority bits
//      2 ISENABLE W1S / read enables        3 ICENABLE W1C / read enables
//      4 ISPEND   W1S / read pending         5 ICPEND   W1C / read pending
//      6 ACTIVE   RO                          7 CFG      1 edge, 0 level
//                                                (IDs 0..7 read 1, fixed)
//      8..15  PRIO   ID 4k+j in byte j of word 8+k, bits [7:4]
//      16..23 TARGET ID 4k+j in byte j of word 16+k, bits [NCPU-1:0]
//      24 SGIR    WO [2:0] SGI ID, [23:16] target list (replaces its TARGET)
//      32+8c+0 CCTRL [0] CPU interface enable   32+8c+1 PMR [7:4]
//      32+8c+2 IAR   RO, acknowledge             32+8c+3 EOIR WO [9:0] ID
//      32+8c+4 RPR   RO {prio,4'h0}, 0xFF idle   32+8c+5 HPPIR RO ID or 1023
//    Other indices read 0 and ignore writes.
// ============================================================================
module Interrupt_Controller_top #(
  parameter int NCPU = 2              // CPU interfaces, 1..4
) (
  input  logic            clk,
  input  logic            rst_n,
  // register port
  input  logic            wen,
  input  logic [5:0]      waddr,
  input  logic [31:0]     wdata,
  input  logic            ren,
  input  logic [5:0]      raddr,
  output logic [31:0]     rdata,
  // interrupt lines and CPU interrupt requests
  input  logic [23:0]     irq_in,
  output logic [NCPU-1:0] irq_out,
  output logic            eoi_err
);
  localparam int NIRQ = 32;
  localparam logic [9:0] SPUR = 10'd1023;

  // ---------------- state (flat vectors: field i at [W*i +: W]) ----------------
  localparam int OW = (NCPU > 1) ? $clog2(NCPU) : 1;
  logic               dist_en;
  logic [31:0]        enable, pend, active;
  logic [23:0]        cfg_spi;
  logic [NIRQ*4-1:0]  prio;
  logic [NIRQ*NCPU-1:0] target;
  logic [NIRQ*OW-1:0] owner;
  logic [NCPU-1:0]    cpu_en;
  logic [NCPU*4-1:0]  pmr;
  logic [23:0]        line_q, line_d;

  // ---------------- combinational view ----------------
  logic [31:0] pend_eff;
  assign pend_eff = pend | {line_q & ~cfg_spi, 8'h00};

  logic [NCPU-1:0]   hp_v, sig;
  logic [NCPU*5-1:0] hp_id;
  logic [NCPU*4-1:0] hp_pr;
  logic [NCPU*5-1:0] rp;                 // per CPU, 16: idle
  always_comb begin
    for (int c = 0; c < NCPU; c++) begin
      hp_v[c] = 1'b0; hp_id[5 * c +: 5] = 5'd0; hp_pr[4 * c +: 4] = 4'hF; rp[5 * c +: 5] = 5'd16;
      for (int i = 0; i < NIRQ; i++) begin
        if (enable[i] && pend_eff[i] && !active[i] && target[NCPU * i + c] &&
            (!hp_v[c] || prio[4 * i +: 4] < hp_pr[4 * c +: 4])) begin
          hp_v[c] = 1'b1; hp_id[5 * c +: 5] = 5'(i); hp_pr[4 * c +: 4] = prio[4 * i +: 4];
        end
        if (active[i] && owner[OW * i +: OW] == OW'(c) && {1'b0, prio[4 * i +: 4]} < rp[5 * c +: 5])
          rp[5 * c +: 5] = {1'b0, prio[4 * i +: 4]};
      end
      sig[c] = dist_en && cpu_en[c] && hp_v[c] && hp_pr[4 * c +: 4] < pmr[4 * c +: 4] &&
               {1'b0, hp_pr[4 * c +: 4]} < rp[5 * c +: 5];
    end
  end

  // ---------------- register decode ----------------
  // distributor words: index[5] = 0; CPU c words: index = 32 + 8c + offset
  logic       w_cpu_ok, r_cpu_ok;
  logic [1:0] w_cpu, r_cpu;
  logic [2:0] w_off, r_off;
  assign w_cpu    = waddr[4:3];
  assign w_off    = waddr[2:0];
  assign w_cpu_ok = waddr[5] && (32'(w_cpu) < NCPU);
  assign r_cpu    = raddr[4:3];
  assign r_off    = raddr[2:0];
  assign r_cpu_ok = raddr[5] && (32'(r_cpu) < NCPU);
  logic wd;                              // distributor write
  assign wd = wen && !waddr[5];

  // acknowledge: a read of IAR of CPU c while c has a signalled ID
  logic          ack;
  logic [4:0]    ack_id;
  logic [OW-1:0] ack_cpu;
  always_comb begin
    ack = 1'b0; ack_id = 5'd0; ack_cpu = '0;
    for (int c = 0; c < NCPU; c++)
      if (ren && r_cpu_ok && 32'(r_cpu) == c && r_off == 3'd2 && sig[c]) begin
        ack = 1'b1; ack_id = hp_id[5 * c +: 5]; ack_cpu = OW'(c);
      end
  end

  // end of interrupt
  logic       eoi_w, eoi_ok;
  logic [4:0] eoi_id;
  assign eoi_w  = wen && w_cpu_ok && w_off == 3'd3;
  assign eoi_id = wdata[4:0];
  assign eoi_ok = eoi_w && wdata[9:5] == 5'd0 && active[eoi_id] &&
                  32'(owner[OW * eoi_id +: OW]) == 32'(w_cpu);

  // ---------------- sequential ----------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      dist_en <= 1'b0; enable <= '0; pend <= '0; active <= '0; cfg_spi <= '0;
      prio <= '0; target <= '0; owner <= '0; cpu_en <= '0; pmr <= '0;
      line_q <= '0; line_d <= '0; irq_out <= '0; eoi_err <= 1'b0;
    end else begin
      line_d  <= line_q;
      line_q  <= irq_in;
      irq_out <= sig;
      eoi_err <= eoi_w && !eoi_ok;
      // pending latch: acknowledge and ICPEND clear, then edges, ISPEND and
      // SGIR set (an edge in the clock of its acknowledge is kept)
      pend <= (pend & ~((wd && waddr[4:0] == 5'd5) ? wdata : 32'h0)
                    & ~(ack ? (32'h1 << ack_id) : 32'h0))
              | {line_q & ~line_d & cfg_spi, 8'h00}
              | ((wd && waddr[4:0] == 5'd4) ? wdata : 32'h0)
              | ((wd && waddr[4:0] == 5'd24) ? (32'h1 << wdata[2:0]) : 32'h0);
      if (ack) begin
        active[ack_id] <= 1'b1;
        owner[OW * ack_id +: OW] <= ack_cpu;
      end
      if (eoi_ok) active[eoi_id] <= 1'b0;
      if (wd) begin
        case (waddr[4:0])
          5'd0:  dist_en <= wdata[0];
          5'd2:  enable  <= enable | wdata;
          5'd3:  enable  <= enable & ~wdata;
          5'd7:  cfg_spi <= wdata[31:8];
          5'd24: target[NCPU * wdata[2:0] +: NCPU] <= wdata[16 +: NCPU];
          default: begin
            if (waddr[4:3] == 2'b01)
              for (int j = 0; j < 4; j++) prio[4 * (4 * waddr[2:0] + j) +: 4] <= wdata[8 * j + 4 +: 4];
            if (waddr[4:3] == 2'b10)
              for (int j = 0; j < 4; j++) target[NCPU * (4 * waddr[2:0] + j) +: NCPU] <= wdata[8 * j +: NCPU];
          end
        endcase
      end
      if (wen && w_cpu_ok) begin
        if (w_off == 3'd0) cpu_en[w_cpu[OW-1:0]] <= wdata[0];
        if (w_off == 3'd1) pmr[4 * w_cpu[OW-1:0] +: 4] <= wdata[7:4];
      end
    end
  end

  // ---------------- read mux ----------------
  always_comb begin
    rdata = 32'h0;
    if (!raddr[5]) begin
      case (raddr[4:0])
        5'd0: rdata = {31'h0, dist_en};
        5'd1: rdata = {16'h0, 4'd4, 4'(NCPU), 8'(NIRQ)};
        5'd2, 5'd3: rdata = enable;
        5'd4, 5'd5: rdata = pend_eff;
        5'd6: rdata = active;
        5'd7: rdata = {cfg_spi, 8'hFF};
        default: begin
          if (raddr[4:3] == 2'b01)
            for (int j = 0; j < 4; j++) rdata[8 * j +: 8] = {prio[4 * (4 * raddr[2:0] + j) +: 4], 4'h0};
          if (raddr[4:3] == 2'b10)
            for (int j = 0; j < 4; j++) rdata[8 * j +: NCPU] = target[NCPU * (4 * raddr[2:0] + j) +: NCPU];
        end
      endcase
    end else if (r_cpu_ok) begin
      for (int c = 0; c < NCPU; c++)
        if (32'(r_cpu) == c) begin
          case (r_off)
            3'd0: rdata = {31'h0, cpu_en[c]};
            3'd1: rdata = {24'h0, pmr[4 * c +: 4], 4'h0};
            3'd2: rdata = sig[c] ? {27'h0, hp_id[5 * c +: 5]} : {22'h0, SPUR};
            3'd4: rdata = rp[5 * c + 4] ? 32'hFF : {24'h0, rp[5 * c +: 4], 4'h0};
            3'd5: rdata = hp_v[c] ? {27'h0, hp_id[5 * c +: 5]} : {22'h0, SPUR};
            default: rdata = 32'h0;
          endcase
        end
    end
  end
endmodule
