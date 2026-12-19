# CoreSight-style ATB trace funnel: 4 ATB slave ports merged into one ATB master port, per-port enable and priority, hold time and flush propagation

Protocol IP `Trace_Funnel`, version 1.0. Apache-2.0.

| Item | Value |
|---|---|
| Core | `Trace_Funnel_top` (`rtl/Trace_Funnel_top.sv`) |
| Register interface | APB4 slave `Trace_Funnel_apb`, 32-bit data, 12-bit byte address, zero wait states |
| Clock, reset | PCLK (rising edge), PRESETN (active low, asynchronous) |
| ID register | 0x54460100 (code 0x5446, version 1.0) |
| Registers | 8 words, 0x000 to 0x01C |
| Interrupts | 1 sources into one level-high `irq` |
| Protocol pins | 14 pass-through |

## Overview

Trace_Funnel_top v1.0: a CoreSight-style ATB trace funnel. It merges NP ATB (AMBA trace bus) slave ports into one ATB master port, with per-port enable and priority, a hold time, and flush propagation.

- ATB beat: atvalid / atready handshake with atdata, atid (trace source
ID) and atbytes (valid bytes - 1). A port's beat is offered only while
the port is enabled (port_en).
- Arbitration: among the requesting enabled ports the lowest port_pri
(3 bits per port, 0 highest) wins, then the lowest port number. The
granted port keeps the master port for up to hold_time + 1 beats while
it has data; then the funnel arbitrates again. A beat offered on the
master port and not yet accepted is never withdrawn: the grant (and
the payload) hold until m_atready, even if the port is disabled
meanwhile. The master port is a combinational mux of the granted port.
- Flush: when the master raises m_afvalid the funnel raises s_afvalid on
every enabled port, drops it on each port as that port answers
s_afready, and answers m_afready (one clock) once every enabled port
has answered; flush_done pulses with it. Ports keep sending trace
while they flush.
- grant / busy show the port that holds the master port and whether a
beat is offered on it; flushing is high during a flush.

Features:

- Four ATB slave ports (32-bit `atdata`, 7-bit `atid`, `atbytes`) merged into one ATB master port; a combinational mux, no buffering.
- Per-port enable and 3-bit priority (0 highest, lowest port number on a tie); the granted port keeps the master port for up to HOLD_TIME + 1 beats while it has data.
- A beat offered on the master port and not yet accepted is never withdrawn: grant and payload hold until `m_atready`, even if its port is disabled meanwhile.
- Flush: `m_afvalid` raises `s_afvalid` on every enabled port; `m_afready` answers once all of them have answered; the FLUSH_DONE interrupt marks completion.

Every ATB pin of the slave ports (`s_*`, port i in bits [i*W +: W]) and of the master port (`m_*`) passes through unchanged; they run on PCLK.
This is an ATB funnel in the style of Arm's CoreSight funnel (enable per port, priority, hold time, flush). It is not register compatible: no lock, claim, authentication or integration registers, and no ATB syncreq / atwakeup.

## Files

| File | Content |
|---|---|
| `rtl/Trace_Funnel_top.sv` | protocol core |
| `rtl/Trace_Funnel_apb.sv` | APB4 register wrapper (generated) |
| `tb/Trace_Funnel_tb.sv` | core testbench |
| `tb/Trace_Funnel_apb_tb.sv`, `tb/apb/Trace_Funnel_apb_func.svh` | wrapper testbench (generated part + IP-specific part) |
| `tb/cov/Trace_Funnel_sva.sv`, `tb/cov/Trace_Funnel_apb_sva.sv` | coverage checkers (core, wrapper) |
| `scripts/apb/specs/Trace_Funnel.json` | register spec the wrapper, TB, checker and this page are generated from |

How to run the tests and the coverage flow: see [Running and verifying](#running-and-verifying).

## Parameters

`Trace_Funnel_apb` has the core's parameters and passes them to `Trace_Funnel_top` unchanged.

| Parameter | Type | Default |
|---|---|---|
| `NP` | int | `4` |
| `DW` | int | `32` |
| `IW` | int | `$clog2(NP)` |

## Wrapper pins

Pins of `Trace_Funnel_apb`. Widths of the pass-through pins are at the default parameters.

| Pin | Dir | Width | Description |
|---|---|---|---|
| `PCLK` | input | 1 | APB clock; also the core clock |
| `PRESETN` | input | 1 | APB reset, active low; also the core reset |
| `PSEL` | input | 1 | slave select |
| `PENABLE` | input | 1 | access phase |
| `PWRITE` | input | 1 | 1 = write, 0 = read |
| `PADDR` | input | 12 | byte address; bits [1:0] must be 0 |
| `PWDATA` | input | 32 | write data |
| `PSTRB` | input | 4 | write byte strobes |
| `PRDATA` | output | 32 | read data |
| `PREADY` | output | 1 | always high in the access phase (no wait states) |
| `PSLVERR` | output | 1 | error: unmapped or misaligned address |
| `irq` | output | 1 | interrupt, level high: \|(IRQ_STATUS & IRQ_ENABLE) |
| `s_atvalid` | input | 4 | protocol pin, core port `s_atvalid` |
| `s_atready` | output | 4 | protocol pin, core port `s_atready` |
| `s_atdata` | input | 128 | protocol pin, core port `s_atdata` |
| `s_atid` | input | 28 | protocol pin, core port `s_atid` |
| `s_atbytes` | input | 8 | protocol pin, core port `s_atbytes` |
| `s_afvalid` | output | 4 | protocol pin, core port `s_afvalid` |
| `s_afready` | input | 4 | protocol pin, core port `s_afready` |
| `m_atvalid` | output | 1 | protocol pin, core port `m_atvalid` |
| `m_atready` | input | 1 | protocol pin, core port `m_atready` |
| `m_atdata` | output | 32 | protocol pin, core port `m_atdata` |
| `m_atid` | output | 7 | protocol pin, core port `m_atid` |
| `m_atbytes` | output | 2 | protocol pin, core port `m_atbytes` |
| `m_afvalid` | input | 1 | protocol pin, core port `m_afvalid` |
| `m_afready` | output | 1 | protocol pin, core port `m_afready` |

## Core ports

| Port | Dir | Width | In the APB wrapper |
|---|---|---|---|
| `clk` | input | 1 | PCLK |
| `rst_n` | input | 1 | PRESETN |
| `port_en` | input | 4 | CTRL[3:0] |
| `port_pri` | input | 12 | PRIORITY[11:0] |
| `hold_time` | input | 4 | CTRL[7:4] |
| `s_atvalid` | input | 4 | pin (pass-through) |
| `s_atready` | output | 4 | pin (pass-through) |
| `s_atdata` | input | 128 | pin (pass-through) |
| `s_atid` | input | 28 | pin (pass-through) |
| `s_atbytes` | input | 8 | pin (pass-through) |
| `s_afvalid` | output | 4 | pin (pass-through) |
| `s_afready` | input | 4 | pin (pass-through) |
| `m_atvalid` | output | 1 | pin (pass-through) |
| `m_atready` | input | 1 | pin (pass-through) |
| `m_atdata` | output | 32 | pin (pass-through) |
| `m_atid` | output | 7 | pin (pass-through) |
| `m_atbytes` | output | 2 | pin (pass-through) |
| `m_afvalid` | input | 1 | pin (pass-through) |
| `m_afready` | output | 1 | pin (pass-through) |
| `grant` | output | 2 | STATUS[1:0] |
| `busy` | output | 1 | STATUS[2:2] |
| `flushing` | output | 1 | STATUS[3:3] |
| `flush_done` | output | 1 | IRQ_STATUS.FLUSH_DONE |

## APB wrapper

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

## Programming sequence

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

## Running and verifying

All commands run from the repository root. Icarus Verilog 12 and Yosys 0.33 are enough for steps 1 to 3; step 4 also needs Verilator 5.052 and pyslang (see [README, Setup](../../README.md#setup)).

| Step | Command | Pass when | Output |
|---|---|---|---|
| 1. Core test | `make -f Makefile.Trace_Funnel sim` | a `TEST PASSED` line, no `ERROR` | console |
| 2. Core synthesis | `make -f Makefile.Trace_Funnel syn` | Yosys ends without `ERROR`; `stat` prints the cell count | `work/Trace_Funnel_top.json` |
| 3. APB wrapper test + synthesis | `make -f Makefile.Trace_Funnel apb` | `TEST PASSED: Trace_Funnel_apb`, then Yosys without `ERROR` | console, `work/Trace_Funnel_apb.json` |
| 4. Coverage (core, wrapper) | `bash scripts/cov/run_cov.sh Trace_Funnel`<br>`bash scripts/cov/run_cov.sh Trace_Funnel_apb` | `RESULT: CLOSED` (all five metrics 100%) | `work/cov/Trace_Funnel/score.json`, `work/cov/Trace_Funnel_apb/score.json` |

Expected end of a step 4 run:

```
===== Trace_Funnel =====
TEST: PASSED   SVA_FAILURES: 0
LINE ... TOGGLE ... FSM ... SVA ... FUNCTIONAL  (each n/n, 100.0%)
RESULT: CLOSED
```

**Core test** (`tb/Trace_Funnel_tb.sv`): drives `Trace_Funnel_top` through its own ports against a protocol peer or model and checks every result itself; any mismatch prints `ERROR`, and `TEST PASSED` is printed only when there were none.

**APB wrapper test** (`tb/Trace_Funnel_apb_tb.sv`), in this order:

1. Reset values of every register, ID included.
2. Writes to read-only registers are ignored.
3. Each RW register: all ones, all zeros, then 16 random writes with every PSTRB byte-lane pattern, read back each time.
4. Unmapped and misaligned addresses, reads and writes: PSLVERR, read data 0, no side effect on other registers.
5. Back-to-back transfers with no idle cycle.
6. IP traffic through the registers only (`tb/apb/Trace_Funnel_apb_func.svh`): the programming sequence above, every interrupt bit set, enabled and cleared (100% wrapper toggle coverage confirms each bit moved).
7. PRESETN asserted mid-run: `irq` and PRDATA go to 0, registers return to reset values.

**Checkers** (`tb/cov/Trace_Funnel_sva.sv`, `tb/cov/Trace_Funnel_apb_sva.sv`): SVA protocol and APB assertions plus covergroups, bound in by the coverage flow. An assertion failure prints `SVA_FAIL` and fails the run even when the test itself passed.

Whole portfolio: `bash scripts/ci_regression.sh` runs steps 1 to 3 for every IP (what CI runs), and `bash scripts/cov/run_all.sh 4` runs step 4 for every IP.

## Verification

Five-metric coverage with Verilator 5.052 (`scripts/cov/run_cov.sh`); see [COVERAGE_CLOSURE.md](../COVERAGE_CLOSURE.md) for the flow. Line and toggle count only the named RTL file.

| Scope | Test | Line | Toggle | FSM | SVA | Functional |
|---|---|---|---|---|---|---|
| core `rtl/Trace_Funnel_top.sv` | pass | 20/20 | 562/562 | n/a | 17/17 | 45/45 |
| wrapper `rtl/Trace_Funnel_apb.sv` | pass | 26/26 | 936/936 | n/a | 10/10 | 29/29 |

Core TB (tb/Trace_Funnel_tb.sv): four random ATB sources and a sink with random back-pressure; a reference model of the arbiter and flush predicts grant, m_atvalid, s_atready, s_afvalid and m_afready every clock, and a scoreboard checks every source's stream arrives in order; every priority order at hold times 0 and 15, disabled ports, disable while stalled, flushes answered in any order, reset, then 40 random configurations.
Checker tb/cov/Trace_Funnel_sva.sv: its own tenure counter decides the arbitration points; checks best-port grants, the hold limit, stall hold, the payload mux, one-hot s_atready and the flush handshake; coverage of why each port holds the master port, hold-limit tenure ends per hold time, stall lengths and flush cases.
