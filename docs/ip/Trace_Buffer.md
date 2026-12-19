# CoreSight-style embedded trace buffer: ATB slave capturing into a 64-word circular RAM, trigger counter, acquisition complete, flush, and register read-out

Protocol IP `Trace_Buffer`, version 1.0. Apache-2.0.

| Item | Value |
|---|---|
| Core | `Trace_Buffer_top` (`rtl/Trace_Buffer_top.sv`) |
| Register interface | APB4 slave `Trace_Buffer_apb`, 32-bit data, 12-bit byte address, zero wait states |
| Clock, reset | PCLK (rising edge), PRESETN (active low, asynchronous) |
| ID register | 0x54420100 (code 0x5442, version 1.0) |
| Registers | 14 words, 0x000 to 0x034 |
| Interrupts | 2 sources into one level-high `irq` |
| Core register port | CORE (9 words) |
| Protocol pins | 8 pass-through |

## Overview

Trace_Buffer_top v1.0: a CoreSight-style embedded trace buffer (ETB). It captures ATB trace beats into a circular on-chip RAM, stops a programmed number of words after a trigger, and is read out through its register port.

- ATB slave: every beat is accepted (atready = 1), so the trace system
never stalls on the buffer. While capturing (CTRL[0] = 1 and the
acquisition not complete) a beat is written to RAM[RWP] as
{atbytes, atid, atdata} and RWP advances, wrapping at DEPTH; a wrap
sets FULL (the oldest data is being overwritten). Beats outside a
capture are dropped.
- Trigger: the first rising edge of trig_in (registered) during a
capture sets TRIGGERED and loads the trigger counter with TRG. With
FFCR.STOP = 1 each word captured after the trigger counts it down and
the acquisition completes when it reaches 0 (at once for TRG = 0):
ACQCOMP sets, capture stops, acq_comp pulses. With FFCR.FLUSH = 1 the
trigger also starts a flush.
- Flush: afvalid is raised to the trace sources (a funnel) until
afready; FFCR bit 2 written with 1 starts one by hand. STS.FLUSHING.
- CTRL[0] rising starts a new acquisition: FULL, TRIGGERED and ACQCOMP
clear (RWP is kept: write it first to start at a given address).
- Read-out: RRD returns the data of RAM[RRP] and a read of it (ren)
advances RRP (wrapping) and latches that word's {atbytes, atid} into
RID. RRP / RWP are writable; a write to RWP clears FULL.
- Register port (whole words): wen with waddr / wdata writes; rdata is
the word at raddr (combinational); ren marks a read access. Indices:
0 CTRL [0] capture enable          1 STS RO {FLUSHING, ACQCOMP, TRIGGERED, FULL}
2 RRD  RO, read advances RRP       3 RID RO {atbytes[8:7], atid[6:0]} of the last RRD
4 RRP  read pointer                5 RWP write pointer
6 TRG  words after the trigger     7 FFCR {[2] W1 flush now, [1] FLUSH, [0] STOP}
8 DEPTH RO
Other indices read 0 and ignore writes.

Features:

- ATB slave that never stalls: while capturing, every beat is written to RAM[RWP] as {atbytes, atid, atdata} and RWP wraps at DEPTH (FULL marks the first wrap).
- Trigger (`trig_in`, rising edge, for example from a cross-trigger interface): TRIGGERED, and with FFCR.STOP the capture stops TRG words later (ACQCOMP, interrupt ACQ_COMP).
- Flush toward the trace sources (`afvalid` / `afready`) on the trigger (FFCR.FLUSH) or by hand.
- Read-out: set RRP (for a wrapped buffer: RRP = RWP for the oldest word), then read RRD DEPTH times; RID gives each word's trace ID and byte count.

`atvalid`, `atready`, `atdata`, `atid`, `atbytes`, `afvalid`, `afready` (the ATB slave) and `trig_in` pass through as wrapper pins; all run on PCLK.
The register set follows Arm's CoreSight ETB in spirit (RDP, STS, RRD, RRP, RWP, TRG, CTL, FFCR) with a compact layout; it is not register compatible and has no formatter (each RAM word keeps its own ID instead), lock, claim or integration registers.
The RAM is not reset: RRD of a word never written reads undefined data.

## Files

| File | Content |
|---|---|
| `rtl/Trace_Buffer_top.sv` | protocol core |
| `rtl/Trace_Buffer_apb.sv` | APB4 register wrapper (generated) |
| `tb/Trace_Buffer_tb.sv` | core testbench |
| `tb/Trace_Buffer_apb_tb.sv`, `tb/apb/Trace_Buffer_apb_func.svh` | wrapper testbench (generated part + IP-specific part) |
| `tb/cov/Trace_Buffer_sva.sv`, `tb/cov/Trace_Buffer_apb_sva.sv` | coverage checkers (core, wrapper) |
| `scripts/apb/specs/Trace_Buffer.json` | register spec the wrapper, TB, checker and this page are generated from |

How to run the tests and the coverage flow: see [Running and verifying](#running-and-verifying).

## Parameters

`Trace_Buffer_apb` has the core's parameters and passes them to `Trace_Buffer_top` unchanged.

| Parameter | Type | Default |
|---|---|---|
| `DEPTH` | int | `64` |
| `AW` | int | `$clog2(DEPTH)` |

## Wrapper pins

Pins of `Trace_Buffer_apb`. Widths of the pass-through pins are at the default parameters.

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
| `PSLVERR` | output | 1 | error: unmapped or misaligned address, or partial write to a core register word |
| `irq` | output | 1 | interrupt, level high: \|(IRQ_STATUS & IRQ_ENABLE) |
| `atvalid` | input | 1 | protocol pin, core port `atvalid` |
| `atready` | output | 1 | protocol pin, core port `atready` |
| `atdata` | input | 32 | protocol pin, core port `atdata` |
| `atid` | input | 7 | protocol pin, core port `atid` |
| `atbytes` | input | 2 | protocol pin, core port `atbytes` |
| `afvalid` | output | 1 | protocol pin, core port `afvalid` |
| `afready` | input | 1 | protocol pin, core port `afready` |
| `trig_in` | input | 1 | protocol pin, core port `trig_in` |

## Core ports

| Port | Dir | Width | In the APB wrapper |
|---|---|---|---|
| `clk` | input | 1 | PCLK |
| `rst_n` | input | 1 | PRESETN |
| `wen` | input | 1 | write to a CORE word |
| `waddr` | input | 4 | CORE word index |
| `wdata` | input | 32 | CORE write data |
| `ren` | input | 1 | read of a CORE word |
| `raddr` | input | 4 | CORE word index |
| `rdata` | output | 32 | CORE read data |
| `atvalid` | input | 1 | pin (pass-through) |
| `atready` | output | 1 | pin (pass-through) |
| `atdata` | input | 32 | pin (pass-through) |
| `atid` | input | 7 | pin (pass-through) |
| `atbytes` | input | 2 | pin (pass-through) |
| `afvalid` | output | 1 | pin (pass-through) |
| `afready` | input | 1 | pin (pass-through) |
| `trig_in` | input | 1 | pin (pass-through) |
| `acq_comp` | output | 1 | IRQ_STATUS.ACQ_COMP |
| `full_evt` | output | 1 | IRQ_STATUS.FULL |

## APB wrapper

`Trace_Buffer_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

Pass-through pins: `atvalid`, `atready`, `atdata`, `atid`, `atbytes`, `afvalid`, `afready`, `trig_in`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x54420100 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | CTRL | RW (core) | core | [0] capture enable; a rising edge starts a new acquisition (clears FULL, TRIGGERED, ACQCOMP) |
| 0x018 | STS | RO (core) | core | {[3] FLUSHING, [2] ACQCOMP, [1] TRIGGERED, [0] FULL} |
| 0x01C | RRD | RO (core) | core | trace data at RRP; each read advances RRP (wrapping) and loads RID |
| 0x020 | RID | RO (core) | core | {[8:7] atbytes, [6:0] atid} of the word last read from RRD |
| 0x024 | RRP | RW (core) | core | RAM read pointer (word address) |
| 0x028 | RWP | RW (core) | core | RAM write pointer; a write clears FULL |
| 0x02C | TRG | RW (core) | core | words captured after the trigger before the acquisition completes (with FFCR.STOP) |
| 0x030 | FFCR | RW (core) | core | [0] STOP: stop TRG words after the trigger; [1] FLUSH: flush on the trigger; [2] write 1: flush now (reads 0) |
| 0x034 | DEPTH | RO (core) | core | RAM size in words |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x038 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x5442 | IP code |
| ID | 15:8 | MAJOR | RO | 0x01 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 1:0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 1:0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| CTRL | 31:0 | core register | RW (core) | core | written at core register 0 and read from core register 0 |
| STS | 31:0 | core register | RO (core) | core | read from core register 1 |
| RRD | 31:0 | core register | RO (core) | core | read from core register 2 |
| RID | 31:0 | core register | RO (core) | core | read from core register 3 |
| RRP | 31:0 | core register | RW (core) | core | written at core register 4 and read from core register 4 |
| RWP | 31:0 | core register | RW (core) | core | written at core register 5 and read from core register 5 |
| TRG | 31:0 | core register | RW (core) | core | written at core register 6 and read from core register 6 |
| FFCR | 31:0 | core register | RW (core) | core | written at core register 7 and read from core register 7 |
| DEPTH | 31:0 | core register | RO (core) | core | read from core register 8 |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | ACQ_COMP | the acquisition completed (TRG words after the trigger, FFCR.STOP) |
| 1 | FULL | the write pointer wrapped: the oldest trace is being overwritten |

### Core register port

The CORE words reach the core's own register port. A write to one pulses `wen` for one clock with `waddr` (the core register) and `wdata` (PWDATA's low bits); it must cover the whole word (PSTRB = 4'hF): a partial write is dropped with PSLVERR. A read drives `raddr` (the core register) and pulses `ren` during the access phase and returns `rdata`.

## Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x54420100.
2. Write 0x3 to IRQ_STATUS (0x004) to clear any stale bits.
3. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x3 enables all).
4. Access the core's registers through the CORE words (0x014 onward), one word per core register; write whole words (PSTRB = 0xF), a partial write is dropped with PSLVERR.
5. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Write RWP (usually 0), TRG and FFCR (STOP = 1, FLUSH as needed), then CTRL = 1.
2. Wait for ACQ_COMP (or poll STS.ACQCOMP), or write CTRL = 0 to stop by hand.
3. If STS.FULL: write RRP = RWP and read DEPTH words; else write RRP = 0 and read RWP words. Read RID after each RRD for the trace ID.

## Running and verifying

All commands run from the repository root. Icarus Verilog 12 and Yosys 0.33 are enough for steps 1 to 3; step 4 also needs Verilator 5.052 and pyslang (see [README, Setup](../../README.md#setup)).

| Step | Command | Pass when | Output |
|---|---|---|---|
| 1. Core test | `make -f Makefile.Trace_Buffer sim` | a `TEST PASSED` line, no `ERROR` | console |
| 2. Core synthesis | `make -f Makefile.Trace_Buffer syn` | Yosys ends without `ERROR`; `stat` prints the cell count | `work/Trace_Buffer_top.json` |
| 3. APB wrapper test + synthesis | `make -f Makefile.Trace_Buffer apb` | `TEST PASSED: Trace_Buffer_apb`, then Yosys without `ERROR` | console, `work/Trace_Buffer_apb.json` |
| 4. Coverage (core, wrapper) | `bash scripts/cov/run_cov.sh Trace_Buffer`<br>`bash scripts/cov/run_cov.sh Trace_Buffer_apb` | `RESULT: CLOSED` (all five metrics 100%) | `work/cov/Trace_Buffer/score.json`, `work/cov/Trace_Buffer_apb/score.json` |

Expected end of a step 4 run:

```
===== Trace_Buffer =====
TEST: PASSED   SVA_FAILURES: 0
LINE ... TOGGLE ... FSM ... SVA ... FUNCTIONAL  (each n/n, 100.0%)
RESULT: CLOSED
```

**Core test** (`tb/Trace_Buffer_tb.sv`): drives `Trace_Buffer_top` through its own ports against a protocol peer or model and checks every result itself; any mismatch prints `ERROR`, and `TEST PASSED` is printed only when there were none.

**APB wrapper test** (`tb/Trace_Buffer_apb_tb.sv`), in this order:

1. Reset values of every register, ID included.
2. Writes to read-only registers are ignored.
3. Each RW register: all ones, all zeros, then 16 random writes with every PSTRB byte-lane pattern, read back each time.
4. Unmapped and misaligned addresses, reads and writes: PSLVERR, read data 0, no side effect on other registers.
5. Back-to-back transfers with no idle cycle.
6. IP traffic through the registers only (`tb/apb/Trace_Buffer_apb_func.svh`): the programming sequence above, every interrupt bit set, enabled and cleared (100% wrapper toggle coverage confirms each bit moved).
7. PRESETN asserted mid-run: `irq` and PRDATA go to 0, registers return to reset values.

**Checkers** (`tb/cov/Trace_Buffer_sva.sv`, `tb/cov/Trace_Buffer_apb_sva.sv`): SVA protocol and APB assertions plus covergroups, bound in by the coverage flow. An assertion failure prints `SVA_FAIL` and fails the run even when the test itself passed.

Whole portfolio: `bash scripts/ci_regression.sh` runs steps 1 to 3 for every IP (what CI runs), and `bash scripts/cov/run_all.sh 4` runs step 4 for every IP.

## Verification

Five-metric coverage with Verilator 5.052 (`scripts/cov/run_cov.sh`); see [COVERAGE_CLOSURE.md](../COVERAGE_CLOSURE.md) for the flow. Line and toggle count only the named RTL file.

| Scope | Test | Line | Toggle | FSM | SVA | Functional |
|---|---|---|---|---|---|---|
| core `rtl/Trace_Buffer_top.sv` | pass | 43/43 | 346/346 (+1 excl.) | n/a | 18/18 | 25/25 |
| wrapper `rtl/Trace_Buffer_apb.sv` | pass | 28/28 | 642/642 (+1 excl.) | n/a | 11/11 | 46/46 |

Core TB (tb/Trace_Buffer_tb.sv): a reference model (RAM, pointers, flags, trigger counter, flush) checks every register read and afvalid / acq_comp / full_evt every clock; wrap and full read-out, TRG of 0, 1, 5, DEPTH and DEPTH + 20 (also after a wrap), ignored triggers (held level, second trigger, disabled), flush on trigger and by hand, re-enable, reset, then a random mix.
Checker tb/cov/Trace_Buffer_sva.sv: its own trigger state checks TRIGGERED / ACQCOMP / acq_comp; checks every RAM write, RWP, FULL, RRD / RRP / RID and the flush handshake; coverage of TRG classes at completion, wraps, ignored triggers, dropped beats and flush cases.
