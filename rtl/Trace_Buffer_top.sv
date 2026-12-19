// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Trace_Buffer_top v1.0: a CoreSight-style embedded trace buffer (ETB). It
// captures ATB trace beats into a circular on-chip RAM, stops a programmed
// number of words after a trigger, and is read out through its register
// port.
// ----------------------------------------------------------------------------
//  - ATB slave: every beat is accepted (atready = 1), so the trace system
//    never stalls on the buffer. While capturing (CTRL[0] = 1 and the
//    acquisition not complete) a beat is written to RAM[RWP] as
//    {atbytes, atid, atdata} and RWP advances, wrapping at DEPTH; a wrap
//    sets FULL (the oldest data is being overwritten). Beats outside a
//    capture are dropped.
//  - Trigger: the first rising edge of trig_in (registered) during a
//    capture sets TRIGGERED and loads the trigger counter with TRG. With
//    FFCR.STOP = 1 each word captured after the trigger counts it down and
//    the acquisition completes when it reaches 0 (at once for TRG = 0):
//    ACQCOMP sets, capture stops, acq_comp pulses. With FFCR.FLUSH = 1 the
//    trigger also starts a flush.
//  - Flush: afvalid is raised to the trace sources (a funnel) until
//    afready; FFCR bit 2 written with 1 starts one by hand. STS.FLUSHING.
//  - CTRL[0] rising starts a new acquisition: FULL, TRIGGERED and ACQCOMP
//    clear (RWP is kept: write it first to start at a given address).
//  - Read-out: RRD returns the data of RAM[RRP] and a read of it (ren)
//    advances RRP (wrapping) and latches that word's {atbytes, atid} into
//    RID. RRP / RWP are writable; a write to RWP clears FULL.
//  - Register port (whole words): wen with waddr / wdata writes; rdata is
//    the word at raddr (combinational); ren marks a read access. Indices:
//      0 CTRL [0] capture enable          1 STS RO {FLUSHING, ACQCOMP, TRIGGERED, FULL}
//      2 RRD  RO, read advances RRP       3 RID RO {atbytes[8:7], atid[6:0]} of the last RRD
//      4 RRP  read pointer                5 RWP write pointer
//      6 TRG  words after the trigger     7 FFCR {[2] W1 flush now, [1] FLUSH, [0] STOP}
//      8 DEPTH RO
//    Other indices read 0 and ignore writes.
// ============================================================================
module Trace_Buffer_top #(
  parameter int DEPTH = 64,          // RAM words, a power of 2, 4..1024
  localparam int AW = $clog2(DEPTH)
) (
  input  logic        clk,
  input  logic        rst_n,
  // register port
  input  logic        wen,
  input  logic [3:0]  waddr,
  input  logic [31:0] wdata,
  input  logic        ren,
  input  logic [3:0]  raddr,
  output logic [31:0] rdata,
  // ATB slave
  input  logic        atvalid,
  output logic        atready,
  input  logic [31:0] atdata,
  input  logic [6:0]  atid,
  input  logic [1:0]  atbytes,
  output logic        afvalid,
  input  logic        afready,
  // trigger and status
  input  logic        trig_in,
  output logic        acq_comp,
  output logic        full_evt
);
  logic [40:0]   mem [0:DEPTH-1];
  logic          en, full, trigd, acq, stop_trg, flush_trg, trig_q;
  logic [AW-1:0] rwp, rrp;
  logic [AW:0]   trg, tcnt;
  logic [8:0]    rid;

  logic cap, beat, trig_ev, wr_rwp, wr_ctrl, flush_go;
  assign atready = 1'b1;
  assign cap     = en && !acq;
  assign beat    = cap && atvalid;
  assign trig_ev = cap && !trigd && trig_in && !trig_q;
  assign wr_rwp  = wen && waddr == 4'd5;
  assign wr_ctrl = wen && waddr == 4'd0;
  assign flush_go = (trig_ev && flush_trg) || (wen && waddr == 4'd7 && wdata[2]);

  // the word that completes the acquisition: the trigger with TRG = 0, or
  // the last counted word after it
  logic done_now;
  assign done_now = stop_trg && ((trig_ev && trg == '0) || (trigd && beat && tcnt == (AW+1)'(1)));

  always_ff @(posedge clk) begin
    if (beat) mem[rwp] <= {atbytes, atid, atdata};
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      en <= 1'b0; full <= 1'b0; trigd <= 1'b0; acq <= 1'b0; stop_trg <= 1'b0; flush_trg <= 1'b0;
      trig_q <= 1'b0; rwp <= '0; rrp <= '0; trg <= '0; tcnt <= '0; rid <= '0;
      afvalid <= 1'b0; acq_comp <= 1'b0; full_evt <= 1'b0;
    end else begin
      trig_q   <= trig_in;
      acq_comp <= done_now;
      full_evt <= beat && &rwp && !full;
      if (beat) rwp <= rwp + 1'b1;
      if (beat && &rwp) full <= 1'b1;
      if (trig_ev) begin
        trigd <= 1'b1;
        tcnt  <= trg;
      end else if (trigd && beat && tcnt != '0) begin
        tcnt <= tcnt - 1'b1;
      end
      if (done_now) acq <= 1'b1;
      // flush handshake to the trace sources
      if (afvalid && afready) afvalid <= 1'b0;
      else if (flush_go)      afvalid <= 1'b1;
      // read-out
      if (ren && raddr == 4'd2) begin
        rrp <= rrp + 1'b1;
        rid <= mem[rrp][40:32];
      end
      // register writes
      if (wr_ctrl) begin
        en <= wdata[0];
        if (wdata[0] && !en) begin
          full <= 1'b0; trigd <= 1'b0; acq <= 1'b0;
        end
      end
      if (wen && waddr == 4'd4) rrp <= wdata[AW-1:0];
      if (wr_rwp) begin
        rwp  <= wdata[AW-1:0];
        full <= 1'b0;
      end
      if (wen && waddr == 4'd6) trg <= wdata[AW:0];
      if (wen && waddr == 4'd7) begin
        stop_trg  <= wdata[0];
        flush_trg <= wdata[1];
      end
    end
  end

  always_comb begin
    case (raddr)
      4'd0: rdata = {31'h0, en};
      4'd1: rdata = {28'h0, afvalid, acq, trigd, full};
      4'd2: rdata = mem[rrp][31:0];
      4'd3: rdata = {23'h0, rid};
      4'd4: rdata = 32'(rrp);
      4'd5: rdata = 32'(rwp);
      4'd6: rdata = 32'(trg);
      4'd7: rdata = {30'h0, flush_trg, stop_trg};
      4'd8: rdata = 32'(DEPTH);
      default: rdata = 32'h0;
    endcase
  end
endmodule
