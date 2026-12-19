// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// Cross_Trigger_top v1.0: a CoreSight-style cross-trigger interface (CTI).
// It connects NTRIG trigger inputs and NTRIG trigger outputs of one debug
// domain (processor halt / restart, trace start / stop, PMU overflow, ...)
// to NCH broadcast channels shared with other cross-trigger interfaces
// through a channel matrix (ch_in / ch_out).
// ----------------------------------------------------------------------------
//  - Trigger and channel inputs are synchronous to clk and registered once
//    (tin_q, cin_q). A trigger input i drives the channels set in INEN[i].
//    Software drives channels too: APPSET / APPCLEAR keep a channel level,
//    APPPULSE raises it for one clock.
//  - Local events (from trigger inputs and software) go out on ch_out,
//    masked by GATE (registered). The channels seen inside are the local
//    events ORed with cin_q.
//  - Trigger output j is the OR of the channels set in OUTEN[j], registered.
//    With HSK[j] = 1 (handshake) it is latched until software writes 1 to
//    INTACK[j] (a set in the clock of the acknowledge wins). irq_trig is high
//    while any handshake output is latched.
//  - CTRL[0] = 0 disables the interface: trig_out and ch_out are held at 0
//    (latched outputs clear); the registers keep their values.
//  - Register port (whole words): wen with waddr / wdata writes; rdata is
//    the word at raddr (8 bits, combinational, no read side effects).
//    Indices:
//      0 CTRL       [0] enable                 1 INTACK   W1 clears latched outputs
//      2 APPSET     W1S / read app levels       3 APPCLEAR W1C / read app levels
//      4 APPPULSE   W1 one-clock channel event  5 TRIGINSTATUS  RO tin_q
//      6 TRIGOUTSTATUS RO trig_out              7 CHINSTATUS   RO cin_q
//      8 CHOUTSTATUS   RO ch_out                9 GATE     [NCH-1:0], reset all 1
//      10 HSK       [NTRIG-1:0]                 11 NTRIG RO, 12 NCH RO
//      16+i INEN[i] [NCH-1:0]                   24+j OUTEN[j] [NCH-1:0]
//    Other indices read 0 and ignore writes.
// ============================================================================
module Cross_Trigger_top #(
  parameter int NTRIG = 8,           // trigger inputs and outputs, 1..8
  parameter int NCH   = 4            // channels, 1..8
) (
  input  logic             clk,
  input  logic             rst_n,
  // register port
  input  logic             wen,
  input  logic [4:0]       waddr,
  input  logic [31:0]      wdata,
  input  logic [4:0]       raddr,
  output logic [7:0]       rdata,
  // trigger interface of the debug domain
  input  logic [NTRIG-1:0] trig_in,
  output logic [NTRIG-1:0] trig_out,
  // channel interface to the matrix
  input  logic [NCH-1:0]   ch_in,
  output logic [NCH-1:0]   ch_out,
  output logic             irq_trig
);
  logic                   en;
  logic [NCH-1:0]         app, apulse, gate;
  logic [NTRIG-1:0]       hsk, tin_q;
  logic [NCH-1:0]         cin_q;
  logic [NTRIG*NCH-1:0]   inen, outen;

  // ---------------- channel events ----------------
  logic [NCH-1:0]   local_ev, chan;
  logic [NTRIG-1:0] traw;
  always_comb begin
    local_ev = app | apulse;
    for (int i = 0; i < NTRIG; i++)
      if (tin_q[i]) local_ev = local_ev | inen[NCH * i +: NCH];
    chan = local_ev | cin_q;
    for (int j = 0; j < NTRIG; j++) traw[j] = |(chan & outen[NCH * j +: NCH]);
  end

  logic w_ack;
  assign w_ack = wen && waddr == 5'd1;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      en <= 1'b0; app <= '0; apulse <= '0; gate <= '1; hsk <= '0;
      tin_q <= '0; cin_q <= '0; inen <= '0; outen <= '0;
      trig_out <= '0; ch_out <= '0;
    end else begin
      tin_q  <= trig_in;
      cin_q  <= ch_in;
      apulse <= (wen && waddr == 5'd4) ? wdata[NCH-1:0] : '0;
      if (en) begin
        ch_out   <= local_ev & gate;
        trig_out <= (trig_out & hsk & ~(w_ack ? wdata[NTRIG-1:0] : '0)) | traw;
      end else begin
        ch_out   <= '0;
        trig_out <= '0;
      end
      if (wen) begin
        case (waddr)
          5'd0:  en   <= wdata[0];
          5'd2:  app  <= app | wdata[NCH-1:0];
          5'd3:  app  <= app & ~wdata[NCH-1:0];
          5'd9:  gate <= wdata[NCH-1:0];
          5'd10: hsk  <= wdata[NTRIG-1:0];
          default: begin
            if (waddr[4:3] == 2'b10 && 32'(waddr[2:0]) < NTRIG) inen[NCH * waddr[2:0] +: NCH]  <= wdata[NCH-1:0];
            if (waddr[4:3] == 2'b11 && 32'(waddr[2:0]) < NTRIG) outen[NCH * waddr[2:0] +: NCH] <= wdata[NCH-1:0];
          end
        endcase
      end
    end
  end
  assign irq_trig = |(trig_out & hsk);

  // ---------------- read mux ----------------
  always_comb begin
    rdata = 8'h0;
    case (raddr)
      5'd0:       rdata = {7'h0, en};
      5'd2, 5'd3: rdata = 8'(app);
      5'd5:       rdata = 8'(tin_q);
      5'd6:       rdata = 8'(trig_out);
      5'd7:       rdata = 8'(cin_q);
      5'd8:       rdata = 8'(ch_out);
      5'd9:       rdata = 8'(gate);
      5'd10:      rdata = 8'(hsk);
      5'd11:      rdata = 8'(NTRIG);
      5'd12:      rdata = 8'(NCH);
      default: begin
        if (raddr[4:3] == 2'b10 && 32'(raddr[2:0]) < NTRIG) rdata = 8'(inen[NCH * raddr[2:0] +: NCH]);
        if (raddr[4:3] == 2'b11 && 32'(raddr[2:0]) < NTRIG) rdata = 8'(outen[NCH * raddr[2:0] +: NCH]);
      end
    endcase
  end
endmodule
