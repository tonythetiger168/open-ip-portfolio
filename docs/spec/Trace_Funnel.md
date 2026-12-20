<!-- SPDX-License-Identifier: Apache-2.0 -->
# Trace_Funnel: design specification

A CoreSight-style ATB trace funnel: it merges `NP` ATB slave ports (trace sources: processor
trace, instrumentation, bus monitors) into one ATB master port toward a trace buffer or trace port.
Per port an enable and a 3-bit priority; a hold time keeps a port on the master port for several
beats; master flush requests propagate to the enabled ports. The master port is a combinational
mux: no buffering, no added latency. Not implemented: ATB `syncreq`, `atwakeup`, the AMBA 4 ATB
`afvalid` per-ID semantics beyond a full flush, and the CoreSight management registers (lock,
claim, authentication, integration). Core `Trace_Funnel_top` (`rtl/Trace_Funnel_top.sv`), testbench `tb/Trace_Funnel_tb.sv`, checker `tb/cov/Trace_Funnel_sva.sv`.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset | low | async | - |
| `port_en` | input | 4 | bit i enables slave port i | high | `clk` | - |
| `port_pri` | input | 12 | 3-bit priority of port i in bits [3i+2:3i]; 0 highest | - | `clk` | - |
| `hold_time` | input | 4 | a granted port keeps the master port for up to `hold_time` + 1 beats while it has data | - | `clk` | - |
| `s_atvalid` | input | 4 | port i offers a beat | high | `clk` | - |
| `s_atready` | output | 4 | port i's beat is taken (one-hot); combinational | high | comb | 0 |
| `s_atdata` | input | 128 | port i's trace data in bits [`DW`·i +: `DW`] | - | `clk` | - |
| `s_atid` | input | 28 | port i's trace source ID in bits [7i +: 7] | - | `clk` | - |
| `s_atbytes` | input | 8 | port i's valid bytes - 1 in bits [2i +: 2] | - | `clk` | - |
| `s_afvalid` | output | 4 | flush request to port i; combinational from flops | high | `clk` | 0 |
| `s_afready` | input | 4 | port i has flushed | high | `clk` | - |
| `m_atvalid` | output | 1 | a beat is offered on the master port; combinational | high | comb | 0 |
| `m_atready` | input | 1 | the sink takes the beat | high | `clk` | - |
| `m_atdata` | output | 32 | granted port's `atdata`; combinational | - | comb | - |
| `m_atid` | output | 7 | granted port's `atid`; combinational | - | comb | - |
| `m_atbytes` | output | 2 | granted port's `atbytes`; combinational | - | comb | - |
| `m_afvalid` | input | 1 | flush request from the sink | high | `clk` | - |
| `m_afready` | output | 1 | flush complete, one clock; combinational | high | comb | 0 |
| `grant` | output | 2 | port on the master port (meaningful while `busy`); combinational | - | comb | 0 |
| `busy` | output | 1 | = `m_atvalid` | high | comb | 0 |
| `flushing` | output | 1 | a flush is in progress | high | `clk` | 0 |
| `flush_done` | output | 1 | = `m_afready` | high | comb | 0 |

### Internal signals used by the verification

The bound checker `tb/cov/Trace_Funnel_sva.sv` connects these by name (`.*`); the TB reads none.

| Signal | Width | Meaning |
|---|---|---|
| `stall` | 1 | the previous clock offered a beat on the master port that was not taken |
| `cnt` | 5 | beats taken in the current tenure (0..`hold_time` + 1) |
| `acked` | `NP` | ports that answered the current flush |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/Trace_Funnel.md`](../ip/Trace_Funnel.md) (source: `scripts/apb/specs/Trace_Funnel.json`); do not edit by hand.

`Trace_Funnel_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

Pass-through pins: `s_atvalid`, `s_atready`, `s_atdata`, `s_atid`, `s_atbytes`, `s_afvalid`, `s_afready`, `m_atvalid`, `m_atready`, `m_atdata`, `m_atid`, `m_atbytes`, `m_afvalid`, `m_afready`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x54460100 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | CTRL | RW | 0x00000030 | Port enables and hold time |
| 0x018 | PRIORITY | RW | 0x00000000 | Port priorities |
| 0x01C | STATUS | RO | core | Arbiter and flush state |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x020 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x5446 | IP code |
| ID | 15:8 | MAJOR | RO | 0x01 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| CTRL | 3:0 | `port_en` | RW | 0x0 | 1 enables slave port i (bit i) |
| CTRL | 7:4 | `hold_time` | RW | 0x3 | a granted port keeps the master port for up to hold_time + 1 beats while it has data |
| PRIORITY | 11:0 | `port_pri` | RW | 0x0 | 3 bits per port (port i in bits [3i+2:3i]); 0 is the highest; ties go to the lower port |
| STATUS | 1:0 | `grant` | RO | core | port that holds the master port |
| STATUS | 2 | `busy` | RO | core | a beat is offered on the master port |
| STATUS | 3 | `flushing` | RO | core | a flush is in progress |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | FLUSH_DONE | a flush completed (m_afready) |

### Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x54460100.
2. Write 0x1 to IRQ_STATUS (0x004) to clear any stale bits.
3. Configure the core: write CTRL (0x014), PRIORITY (0x018). Reset values are in the register map; PSTRB selects the bytes written.
4. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x1 enables all).
5. Read STATUS (0x01C) for the core's live `grant`, `busy`, `flushing`; it needs no clearing.
6. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Write PRIORITY (lowest value first) and CTRL with the ports to enable and the hold time.
2. To drain trace before reading a trace buffer: have the sink raise m_afvalid; FLUSH_DONE (or STATUS.flushing = 0) marks completion.
3. Disable a port only when its source is idle, or accept that a beat already offered still goes out.
<!-- /AUTO:registers -->

## 3. Timing

Conventions: every flop is clocked on the rising edge of `clk` and reset asynchronously by `rst_n`
low. The master port and `s_atready` are combinational from the slave ports and the state.

### 3.1 Arbitration

- Requests: `req = s_atvalid & port_en`. Best: the requesting port with the lowest `port_pri`,
  then the lowest number.
- Keep: `req[cur]` and 1 ≤ `cnt` ≤ `hold_time` (the current port has data and has sent at least one
  and at most `hold_time` beats of its tenure).
- Grant: `cur` if `stall` or keep, else the best port. `m_atvalid` = `stall` OR (a request exists and
  the granted port requests). The master payload is the granted port's; `s_atready` is one-hot on
  the granted port when `m_atvalid` and `m_atready`.
- Every clock with `m_atvalid`: `cur <= grant`; `cnt` restarts at `m_atready` (0 or 1) when the grant
  came from arbitration, else counts the taken beat. Without `m_atvalid`, `cnt <= 0` (a gap ends
  the tenure). `stall <= m_atvalid & ~m_atready`.

So a tenure has at most `hold_time` + 1 beats before the funnel arbitrates again (the same port may
win again). A stalled beat keeps the grant and payload, even if its port is disabled or a better
port starts requesting.

### 3.2 Flush

- Idle: `flushing <= m_afvalid`.
- While `flushing`: `s_afvalid = port_en & ~acked`; a port's `s_afready` sets its `acked` bit.
  `m_afready` = all enabled ports acked or answering in this clock (at once if none is enabled);
  then `flushing` and `acked` clear. The sink must drop `m_afvalid` after `m_afready` or a new flush
  starts.
- Trace keeps flowing during a flush (a source drains its data, then answers).

### 3.3 Reset

While `rst_n` is low: no grant, `cnt` 0, no stall, no flush.

## 4. Parameters

| Parameter | Default | Legal range | Effect |
|---|---|---|---|
| `NP` | 4 | 2..8 (verified at 4) | slave ports |
| `DW` | 32 | 8 or more (verified at 32) | ATB data width |

## 5. Errors and corner cases

| Case | Behaviour |
|---|---|
| port disabled while its beat is stalled | the beat stays until taken; the port gets no more grants |
| source drops `atvalid` before `atready` (ATB violation) | the stalled beat stays offered with whatever the port drives |
| equal priorities | the lowest port wins each arbitration; with `hold_time` 0 ports with equal priority do not rotate |
| `hold_time` change during a tenure | applies at once |
| flush with no port enabled | `m_afready` in the first flush clock |
| port answers `s_afready` without `s_afvalid` | ignored |
| port disabled during a flush | counted as answered |

## 6. TB check map

Messages are printed by `tb/Trace_Funnel_tb.sv` as `ERROR @<time>: <message>`; a reference model of
the arbiter and flush is compared every clock, and a scoreboard of every source's offered beats
checks the master stream. Assertions `a_*` are in the bound checker `tb/cov/Trace_Funnel_sva.sv`.

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "m_atvalid" | `m_atvalid` equals the model | §3.1 |
| "grant" | `grant` equals the model while a beat is offered | §3.1 |
| "s_afvalid" | `s_afvalid` equals the model | §3.2 |
| "m_afready" | `m_afready` equals the model | §3.2 |
| "flushing differs from the model" | `flushing` equals the model | §3.2 |
| "flush_done is not m_afready" | `flush_done` = `m_afready` | §3.2 |
| "busy is not m_atvalid" | `busy` = `m_atvalid` | §3.1 |
| "s_atready" | `s_atready` one-hot on the granted port at a handshake | §3.1 |
| "master payload is not the granted port's" | master payload mux | §3.1 |
| "master beat withdrawn or changed while not ready" | a stalled beat stays unchanged | §3.1 |
| "beat from a port with nothing outstanding" | no beat appears without a source beat | §3.1 |
| "port" | every source's beats arrive in order; none lost | §3.1 |
| "flush did not complete" | a flush completes once the enabled ports answer | §3.2 |
| "sources did not drain" | every offered beat is eventually taken | §3.1 |
| "outputs after reset" | reset state | §3.3 |
| "stalled beat withdrawn when its port was disabled" | a stalled beat survives disabling its port | §3.1, §5 |
| "disabled port still offered after its stalled beat" | a disabled port gets no new grant | §3.1 |
| "state after reset" | reset during a stall and a flush | §3.3 |
| "too little traffic" | the test moved enough beats and flushes | §6 |
| a_model_matches | `stall` and `cnt` match the checker's tenure model | §3.1 |
| a_arb_best | at an arbitration point the grant is the best requester | §3.1 |
| a_arb_any | a request at an arbitration point is served | §3.1 |
| a_keep_same | inside a tenure the grant stays | §3.1 |
| a_hold_limit | a tenure never exceeds `hold_time` + 1 beats | §3.1 |
| a_stall_hold | a stalled beat keeps grant and payload | §3.1 |
| a_idle | no beat without a request or a stall | §3.1 |
| a_payload_mux | master payload is the granted port's | §3.1 |
| a_ready_onehot | `s_atready` one-hot at a handshake | §3.1 |
| a_status | `busy` / `flush_done` | §3.1, §3.2 |
| a_flush_start | `m_afvalid` starts a flush | §3.2 |
| a_flush_valid | `s_afvalid` = enabled ports not yet answered | §3.2 |
| a_flush_done | `m_afready` only when every enabled port answered | §3.2 |
| a_flush_wait | no `m_afready` while an enabled port has not answered | §3.2 |
| a_flush_end | a flush ends after `m_afready` | §3.2 |
| a_flush_answered | answers are remembered | §3.2 |
| a_reset | reset state | §3.3 |
