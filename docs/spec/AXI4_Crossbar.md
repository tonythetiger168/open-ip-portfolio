<!-- SPDX-License-Identifier: Apache-2.0 -->
# AXI4_Crossbar: design specification

An AMBA AXI4 crossbar interconnect (an AXI interconnect in the style of a NIC / bus matrix) with
`NM` manager-side slave ports `s_*` and `NS` subordinate-side master ports `m_*`, one clock. Each
port is a flat vector: port m of a signal of width W is bits `[m*W +: W]`. Requests are routed by a
programmable address map (`map_base`, `map_mask`, `map_en`); addresses that hit no region go to a
built-in decode-error subordinate. AW and AR are arbitrated round-robin per subordinate, W follows
the AW order per subordinate, and B / R are routed back by the manager index that the crossbar adds
on top of the ID. A manager may have up to `MAXOUT` writes and `MAXOUT` reads outstanding, all to
one target per direction, so its responses stay in order without a reorder buffer. Not
implemented: QoS, region, cache, prot, lock and user signals, an exclusive monitor, register
slices and clock crossing. Core `AXI4_Crossbar_top` (`rtl/AXI4_Crossbar_top.sv`), testbench `tb/AXI4_Crossbar_tb.sv`, checker `tb/cov/AXI4_Crossbar_sva.sv`.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset | low | async | - |
| `map_base` | input | 64 | region base of subordinate s at `[32*s +: 32]`; only bits set in `map_mask` count (§3.1) | - | `clk` | - |
| `map_mask` | input | 64 | region compare mask of subordinate s: 1 = compared address bit | - | `clk` | - |
| `map_en` | input | 2 | bit s enables the region of subordinate s | high | `clk` | - |
| `s_awid` | input | 8 | AW ID of manager m (`IDW` bits per port) | - | `clk` | - |
| `s_awaddr` | input | 64 | AW address | - | `clk` | - |
| `s_awlen` | input | 16 | AW burst length - 1 | - | `clk` | - |
| `s_awsize` | input | 6 | AW beat size, passed through | - | `clk` | - |
| `s_awburst` | input | 4 | AW burst type, passed through | - | `clk` | - |
| `s_awvalid` | input | 2 | AW valid; hold it with the payload until `s_awready` | high | `clk` | - |
| `s_awready` | output | 2 | AW taken: by the granted subordinate (its `m_awready`) or by the decode-error subordinate (§3.2); combinational | high | comb | 0 |
| `s_wdata` | input | 64 | W data | - | `clk` | - |
| `s_wstrb` | input | 8 | W byte strobes | - | `clk` | - |
| `s_wlast` | input | 2 | last W beat of the burst | high | `clk` | - |
| `s_wvalid` | input | 2 | W valid; a burst may be offered before its AW (it waits) | high | `clk` | - |
| `s_wready` | output | 2 | W taken: the target's `m_wready` once this manager's burst heads the target's W order, or 1 while the decode-error subordinate drops the burst; combinational | high | comb | 0 |
| `s_bid` | output | 8 | B ID (the `IDW` low bits of `m_bid`) | - | comb | - |
| `s_bresp` | output | 4 | B response; 2'b11 (DECERR) from the decode-error subordinate | - | comb | - |
| `s_bvalid` | output | 2 | B valid: `m_bvalid` of the manager's write target when the ID's manager index is m, or the decode-error B | high | comb | 0 |
| `s_bready` | input | 2 | B ready | high | `clk` | - |
| `s_arid` | input | 8 | AR ID | - | `clk` | - |
| `s_araddr` | input | 64 | AR address | - | `clk` | - |
| `s_arlen` | input | 16 | AR burst length - 1 | - | `clk` | - |
| `s_arsize` | input | 6 | AR beat size, passed through | - | `clk` | - |
| `s_arburst` | input | 4 | AR burst type, passed through | - | `clk` | - |
| `s_arvalid` | input | 2 | AR valid; hold with the payload until `s_arready` | high | `clk` | - |
| `s_arready` | output | 2 | AR taken (like `s_awready`) | high | comb | 0 |
| `s_rid` | output | 8 | R ID | - | comb | - |
| `s_rdata` | output | 64 | R data; 0 from the decode-error subordinate | - | comb | - |
| `s_rresp` | output | 4 | R response; DECERR from the decode-error subordinate | - | comb | - |
| `s_rlast` | output | 2 | last R beat | high | comb | - |
| `s_rvalid` | output | 2 | R valid (like `s_bvalid`) | high | comb | 0 |
| `s_rready` | input | 2 | R ready | high | `clk` | - |
| `m_awid` | output | 10 | AW ID to subordinate s: {manager index (`MW` bits), `s_awid`} (`OW` = `IDW` + `MW` bits per port) | - | comb | - |
| `m_awaddr` | output | 64 | AW address of the granted manager | - | comb | - |
| `m_awlen` | output | 16 | AW length of the granted manager | - | comb | - |
| `m_awsize` | output | 6 | AW size of the granted manager | - | comb | - |
| `m_awburst` | output | 4 | AW burst of the granted manager | - | comb | - |
| `m_awvalid` | output | 2 | AW valid: a manager is granted; held with the payload until `m_awready` (§3.2) | high | comb | 0 |
| `m_awready` | input | 2 | AW ready from subordinate s | high | `clk` | - |
| `m_wdata` | output | 64 | W data of the manager at the head of the W order | - | comb | - |
| `m_wstrb` | output | 8 | W strobes, as above | - | comb | - |
| `m_wlast` | output | 2 | W last, as above | high | comb | - |
| `m_wvalid` | output | 2 | W valid: the W order is not empty and its head manager offers W | high | comb | 0 |
| `m_wready` | input | 2 | W ready from subordinate s | high | `clk` | - |
| `m_bid` | input | 10 | B ID; its top `MW` bits name the manager | - | `clk` | - |
| `m_bresp` | input | 4 | B response, passed through | - | `clk` | - |
| `m_bvalid` | input | 2 | B valid from subordinate s | high | `clk` | - |
| `m_bready` | output | 2 | B ready: `s_bready` of the manager named in `m_bid`, if that manager's write target is s | high | comb | 0 |
| `m_arid` | output | 10 | AR ID: {manager index, `s_arid`} | - | comb | - |
| `m_araddr` | output | 64 | AR address of the granted manager | - | comb | - |
| `m_arlen` | output | 16 | AR length of the granted manager | - | comb | - |
| `m_arsize` | output | 6 | AR size of the granted manager | - | comb | - |
| `m_arburst` | output | 4 | AR burst of the granted manager | - | comb | - |
| `m_arvalid` | output | 2 | AR valid (like `m_awvalid`) | high | comb | 0 |
| `m_arready` | input | 2 | AR ready from subordinate s | high | `clk` | - |
| `m_rid` | input | 10 | R ID; top `MW` bits name the manager | - | `clk` | - |
| `m_rdata` | input | 64 | R data, passed through | - | `clk` | - |
| `m_rresp` | input | 4 | R response, passed through | - | `clk` | - |
| `m_rlast` | input | 2 | R last, passed through | high | `clk` | - |
| `m_rvalid` | input | 2 | R valid from subordinate s | high | `clk` | - |
| `m_rready` | output | 2 | R ready (like `m_bready`) | high | comb | 0 |
| `dec_err` | output | 1 | one-clock pulse, the clock after an unmapped AW or AR was accepted | high | `clk` | 0 |

### Internal signals used by the verification

The bound checker `tb/cov/AXI4_Crossbar_sva.sv` reads `dw_b` through the hierarchy (`AXI4_Crossbar_top.dw_b`).

| Signal | Width | Meaning |
|---|---|---|
| `dw_b` | `NM` | per manager: the decode-error subordinate has a DECERR B pending (set after the dropped burst's WLAST beat, cleared when `s_bready`) |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/AXI4_Crossbar.md`](../ip/AXI4_Crossbar.md) (source: `scripts/apb/specs/AXI4_Crossbar.json`); do not edit by hand.

`AXI4_Crossbar_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

Pass-through pins: `s_awid`, `s_awaddr`, `s_awlen`, `s_awsize`, `s_awburst`, `s_awvalid`, `s_awready`, `s_wdata`, `s_wstrb`, `s_wlast`, `s_wvalid`, `s_wready`, `s_bid`, `s_bresp`, `s_bvalid`, `s_bready`, `s_arid`, `s_araddr`, `s_arlen`, `s_arsize`, `s_arburst`, `s_arvalid`, `s_arready`, `s_rid`, `s_rdata`, `s_rresp`, `s_rlast`, `s_rvalid`, `s_rready`, `m_awid`, `m_awaddr`, `m_awlen`, `m_awsize`, `m_awburst`, `m_awvalid`, `m_awready`, `m_wdata`, `m_wstrb`, `m_wlast`, `m_wvalid`, `m_wready`, `m_bid`, `m_bresp`, `m_bvalid`, `m_bready`, `m_arid`, `m_araddr`, `m_arlen`, `m_arsize`, `m_arburst`, `m_arvalid`, `m_arready`, `m_rid`, `m_rdata`, `m_rresp`, `m_rlast`, `m_rvalid`, `m_rready`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x58430100 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | MAP_BASE0 | RW | 0x00000000 | Region base address per subordinate (MAP_BASE0: m port 0, MAP_BASE1: m port 1) |
| 0x018 | MAP_BASE1 | RW | 0x80000000 | Region base address per subordinate (MAP_BASE0: m port 0, MAP_BASE1: m port 1) |
| 0x01C | MAP_MASK0 | RW | 0x80000000 | Region address mask per subordinate: the address bits compared with MAP_BASE |
| 0x020 | MAP_MASK1 | RW | 0x80000000 | Region address mask per subordinate: the address bits compared with MAP_BASE |
| 0x024 | MAP_EN | RW | 0x00000003 | Region enables |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x028 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x5843 | IP code |
| ID | 15:8 | MAJOR | RO | 0x01 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| MAP_BASE0 | 31:0 | `map_base[31:0]` | RW | 0x0 | base address; bits outside MAP_MASK are ignored |
| MAP_BASE1 | 31:0 | `map_base[63:32]` | RW | 0x80000000 | base address; bits outside MAP_MASK are ignored |
| MAP_MASK0 | 31:0 | `map_mask[31:0]` | RW | 0x80000000 | 1 = compared bit |
| MAP_MASK1 | 31:0 | `map_mask[63:32]` | RW | 0x80000000 | 1 = compared bit |
| MAP_EN | 1:0 | `map_en` | RW | 0x3 | bit s enables the region of m port s |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | DECERR | an AW or AR to an unmapped address was accepted (answered with DECERR) |

### Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x58430100.
2. Write 0x1 to IRQ_STATUS (0x004) to clear any stale bits.
3. Configure the core: write MAP_BASE0 (0x014), MAP_BASE1 (0x018), MAP_MASK0 (0x01C), MAP_MASK1 (0x020), MAP_EN (0x024). Reset values are in the register map; PSTRB selects the bytes written.
4. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x1 enables all).
5. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Write MAP_BASE0/1, MAP_MASK0/1 and MAP_EN while no transfer is in flight.
2. Set IRQ_ENABLE.DECERR to get an interrupt for accesses that hit no region.
<!-- /AUTO:registers -->

## 3. Timing

### 3.1 Address decode

`target(a)` = the lowest s with `map_en[s]` and `((a ^ map_base[s]) & map_mask[s]) == 0`, else the
decode-error subordinate. Overlapping regions resolve to the lower index; a disabled region never
matches. The map is read combinationally at the request, so change it only while no request is
pending.

### 3.2 AW and AR

- Manager m's AW is eligible when `s_awvalid`, its target is a subordinate, fewer than `MAXOUT`
  writes are outstanding, and either none is outstanding or all go to the same target. Otherwise
  AWREADY stays 0 (the one-target rule): the AW waits until the earlier writes have their B.
- Per subordinate, a round-robin arbiter grants one eligible manager, starting after the last
  manager whose AW was accepted. `m_awvalid` and the payload are combinational from the granted
  manager's port, and `s_awready` is the subordinate's `m_awready`: zero added latency.
- While a granted AW is not accepted, the grant is locked for the next clock, so VALID and the
  payload stay stable as AXI requires.
- An accepted AW pushes the manager onto the subordinate's W order FIFO. AR is the same without W.
- Unmapped AW: accepted when the manager has nothing outstanding and the decode-error subordinate
  is idle; it then takes the W burst (`s_wready` = 1) until WLAST and returns one B with
  `bresp` = DECERR and the AW's ID. Unmapped AR: accepted when no read is outstanding; it returns
  `arlen` + 1 beats with `rdata` 0, `rresp` DECERR and RLAST on the last, the first one the clock
  after the AR. `dec_err` pulses the clock after either is accepted.

### 3.3 W, B and R

- Subordinate s takes W only from the manager at the head of its W order FIFO, the whole burst
  (no interleaving); `m_wvalid` = `s_wvalid` of that manager and `s_wready` = `m_wready`. WLAST
  pops the FIFO. W offered before its AW is accepted waits (`s_wready` 0).
- B and R are routed by the manager index in the top `MW` bits of `m_bid` / `m_rid`, and only
  from the manager's current target; the ID's low `IDW` bits are returned. All combinational.
- Outstanding counts change on AW / AR handshakes and on B / last-R handshakes.

### 3.4 Reset

`rst_n` low clears all counts, grants, the W order FIFOs and the decode-error subordinate, so all
VALID and READY outputs are 0 (READY outputs that follow a subordinate's READY combinationally
are 0 because no grant exists).

## 4. Parameters

| Parameter | Default | Legal range | Effect |
|---|---|---|---|
| `NM` | 2 | 2..4 | manager (s) ports |
| `NS` | 2 | 1..4 | subordinate (m) ports |
| `IDW` | 4 | 1..16 | ID width on the s side; the m side has `IDW` + `MW` (`MW` = clog2(`NM`)) |
| `MAXOUT` | 4 | 1..7 | outstanding writes and reads per manager; also sizes the W order FIFO |

## 5. Errors and corner cases

| Case | Behaviour |
|---|---|
| Unmapped address | Decode-error subordinate: DECERR B, or `arlen` + 1 DECERR beats of 0; `dec_err` pulse |
| Overlapping regions | the lowest index wins |
| AW / AR to a second target while earlier ones are outstanding | waits (no READY) until the earlier responses are back |
| `MAXOUT` reached | AW / AR waits |
| W before its AW | waits until the AW is accepted |
| B / R whose ID names a manager whose current target is another subordinate | not taken (`m_bready` / `m_rready` 0): a subordinate must return the ID it received |
| Map change with requests in flight | responses still return (routing uses the stored target), but the one-target rule compares against the new decode; change the map only when idle |
| Subordinate EXOKAY / SLVERR | passed through unchanged |

## 6. TB check map

`tb/AXI4_Crossbar_tb.sv` runs two managers (independent AW, W and AR processes, up to 4 bursts
outstanding, random gaps and READY, W sometimes before AW) against two memory subordinates with
random latency and every RESP value, under fixed, overlapping, disabled and random maps, bursts
up to 256 beats, many unmapped accesses and a reset in flight. Per manager scoreboards check B
and R in order; the subordinate side checks routing, payload and W data; every crossbar-driven
channel is checked for VALID / payload stability while stalled, and the memories against a
reference at the end of each phase.

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "mgr" | a manager saw AW / AR accepted out of issue order, a B or R with nothing outstanding, a wrong B ID / RESP, R data, RLAST, or a B / R withdrawn or changed before READY | §3.2, §3.3 |
| "sub" | a subordinate saw an AW / AR that decodes elsewhere or was never issued, a changed payload, W before any AW, wrong W data / WLAST, or an AW / AR / W withdrawn before READY | §3.1-§3.3 |
| "phase did not drain (deadlock or lost response)" | every phase finishes: no deadlock, no lost response | §3.2 |
| "subordinate" | memory contents equal the reference model after each phase | §3.3 |
| "outputs after reset" | all VALID / READY outputs 0 in reset | §3.4 |
| "outputs after a reset in flight" | a reset during traffic clears all VALID outputs | §3.4 |
| "too little traffic" | the run did enough writes, reads and unmapped accesses | §6 |
| a_aw_route | `m_awvalid[s]` only for an AW that decodes to s, with the manager's payload and ID extension | §3.1, §3.2 |
| a_ar_route | same for AR | §3.1, §3.2 |
| a_aw_hold | a stalled `m_awvalid` stays high with a stable payload | §3.2 |
| a_ar_hold | same for AR | §3.2 |
| a_w_order | `m_wvalid` only from the head of the checker's own AW order, with that manager's beat | §3.3 |
| a_w_ready | the head manager's W is taken when the subordinate is ready | §3.3 |
| a_one_target | a manager's outstanding writes (reads) all go to one target | §3.2 |
| a_max_out | at most `MAXOUT` writes and reads outstanding per manager | §3.2 |
| a_b_route | a B to manager m comes from its target with its ID and RESP | §3.3 |
| a_r_route | same for R beats | §3.3 |
| a_no_b_idle | no B without an outstanding write | §3.3 |
| a_no_r_idle | no R without an outstanding read | §3.3 |
| a_dec_b | a decode-error B carries DECERR | §3.2 |
| a_dec_r | a decode-error R beat carries DECERR and data 0 | §3.2 |
| a_dec_ar_len | an unmapped AR is answered the next clock | §3.2 |
| a_dec_wready | the decode-error subordinate takes the dropped W burst | §3.2 |
| a_aw_target_wait | an AW to another target than the outstanding ones is not accepted | §3.2 |
| a_ar_target_wait | same for AR | §3.2 |
| a_dec_rlast | decode-error RLAST on beat `arlen` | §3.2 |
| a_dec_err | `dec_err` pulses the clock after an unmapped AW or AR is accepted | §3.2 |
| a_reset | reset state of the VALID outputs | §3.4 |
