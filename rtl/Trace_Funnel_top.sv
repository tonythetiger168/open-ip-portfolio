// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Trace_Funnel_top v1.0: a CoreSight-style ATB trace funnel. It merges NP
// ATB (AMBA trace bus) slave ports into one ATB master port, with per-port
// enable and priority, a hold time, and flush propagation.
// ----------------------------------------------------------------------------
//  - ATB beat: atvalid / atready handshake with atdata, atid (trace source
//    ID) and atbytes (valid bytes - 1). A port's beat is offered only while
//    the port is enabled (port_en).
//  - Arbitration: among the requesting enabled ports the lowest port_pri
//    (3 bits per port, 0 highest) wins, then the lowest port number. The
//    granted port keeps the master port for up to hold_time + 1 beats while
//    it has data; then the funnel arbitrates again. A beat offered on the
//    master port and not yet accepted is never withdrawn: the grant (and
//    the payload) hold until m_atready, even if the port is disabled
//    meanwhile. The master port is a combinational mux of the granted port.
//  - Flush: when the master raises m_afvalid the funnel raises s_afvalid on
//    every enabled port, drops it on each port as that port answers
//    s_afready, and answers m_afready (one clock) once every enabled port
//    has answered; flush_done pulses with it. Ports keep sending trace
//    while they flush.
//  - grant / busy show the port that holds the master port and whether a
//    beat is offered on it; flushing is high during a flush.
// ============================================================================
module Trace_Funnel_top #(
  parameter int NP = 4,              // slave ports, 2, 4 or 8
  parameter int DW = 32,             // ATB data width
  localparam int IW = $clog2(NP)     // port index width
) (
  input  logic             clk,
  input  logic             rst_n,
  // configuration
  input  logic [NP-1:0]    port_en,
  input  logic [NP*3-1:0]  port_pri,
  input  logic [3:0]       hold_time,
  // ATB slave ports (port i in bits [i*W +: W])
  input  logic [NP-1:0]    s_atvalid,
  output logic [NP-1:0]    s_atready,
  input  logic [NP*DW-1:0] s_atdata,
  input  logic [NP*7-1:0]  s_atid,
  input  logic [NP*2-1:0]  s_atbytes,
  output logic [NP-1:0]    s_afvalid,
  input  logic [NP-1:0]    s_afready,
  // ATB master port
  output logic             m_atvalid,
  input  logic             m_atready,
  output logic [DW-1:0]    m_atdata,
  output logic [6:0]       m_atid,
  output logic [1:0]       m_atbytes,
  input  logic             m_afvalid,
  output logic             m_afready,
  // status
  output logic [IW-1:0]    grant,
  output logic             busy,
  output logic             flushing,
  output logic             flush_done
);
  logic [IW-1:0] cur;
  logic        stall;              // a beat was offered and not accepted
  logic [4:0]  cnt;                // beats taken from cur since it was granted
  logic [NP-1:0] acked;

  // ---------------- arbitration ----------------
  logic [NP-1:0] req;
  logic          best_v, keep;
  logic [IW-1:0] best, g;
  logic [2:0]    best_pri;
  assign req = s_atvalid & port_en;
  always_comb begin
    best_v = 1'b0; best = '0; best_pri = 3'd7;
    for (int i = 0; i < NP; i++)
      if (req[i] && (!best_v || port_pri[3 * i +: 3] < best_pri)) begin
        best_v = 1'b1; best = IW'(i); best_pri = port_pri[3 * i +: 3];
      end
    keep = req[cur] && cnt <= {1'b0, hold_time} && cnt != 5'd0;
    if (stall || keep) g = cur;
    else               g = best;
  end
  assign m_atvalid = stall || (best_v && req[g]);
  assign m_atdata  = s_atdata[DW * g +: DW];
  assign m_atid    = s_atid[7 * g +: 7];
  assign m_atbytes = s_atbytes[2 * g +: 2];
  always_comb begin
    s_atready = '0;
    s_atready[g] = m_atvalid && m_atready;
  end
  assign grant = g;
  assign busy  = m_atvalid;

  // ---------------- flush ----------------
  logic [NP-1:0] got;
  assign s_afvalid = flushing ? (port_en & ~acked) : '0;
  assign got       = acked | (s_afvalid & s_afready) | ~port_en;
  assign m_afready = flushing && &got;
  assign flush_done = m_afready;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cur <= '0; stall <= 1'b0; cnt <= 5'd0; flushing <= 1'b0; acked <= '0;
    end else begin
      stall <= m_atvalid && !m_atready;
      if (m_atvalid) begin
        cur <= g;
        // a new tenure counts from its first beat; at most hold_time + 1
        if (!keep && !stall) cnt <= {4'd0, m_atready};
        else if (m_atready)  cnt <= cnt + 5'd1;
      end else begin
        cnt <= 5'd0;
      end
      if (!flushing) begin
        flushing <= m_afvalid;
        acked    <= '0;
      end else if (m_afready) begin
        flushing <= 1'b0;
        acked    <= '0;
      end else begin
        acked    <= acked | (s_afvalid & s_afready);
      end
    end
  end
endmodule
