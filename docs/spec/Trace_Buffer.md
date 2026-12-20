<!-- SPDX-License-Identifier: Apache-2.0 -->
# Trace_Buffer: design specification

A CoreSight-style embedded trace buffer (ETB): an ATB slave that captures trace beats into a
circular on-chip RAM of `DEPTH` words, stops a programmed number of words after a trigger, can
request a flush from the trace sources, and is read out through its register port. Each RAM word
keeps its beat's trace ID and byte count next to the data. The register set follows Arm's ETB in
spirit with a compact layout; it is not register compatible. Not implemented: the trace formatter
(frames with embedded IDs), lock / claim / integration registers, and a trace port output. Core `Trace_Buffer_top` (`rtl/Trace_Buffer_top.sv`), testbench `tb/Trace_Buffer_tb.sv`, checker `tb/cov/Trace_Buffer_sva.sv`.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset (the RAM is not reset) | low | async | - |
| `wen` | input | 1 | register write: the word at `waddr` takes `wdata` | high | `clk` | - |
| `waddr` | input | 4 | register index of a write (§3.1) | - | `clk` | - |
| `wdata` | input | 32 | write data | - | `clk` | - |
| `ren` | input | 1 | register read access; a read of RRD advances RRP (§3.4) | high | `clk` | - |
| `raddr` | input | 4 | register index of a read | - | `clk` | - |
| `rdata` | output | 32 | the word at `raddr`; combinational | - | comb | - |
| `atvalid` | input | 1 | ATB beat offered | high | `clk` | - |
| `atready` | output | 1 | tied to 1: every beat is taken | high | - | 1 |
| `atdata` | input | 32 | trace data | - | `clk` | - |
| `atid` | input | 7 | trace source ID | - | `clk` | - |
| `atbytes` | input | 2 | valid bytes - 1 | - | `clk` | - |
| `afvalid` | output | 1 | flush request to the trace sources, held until `afready` | high | `clk` | 0 |
| `afready` | input | 1 | the sources have flushed (ignored while `afvalid` is 0) | high | `clk` | - |
| `trig_in` | input | 1 | trigger, rising edge | high | `clk` | - |
| `acq_comp` | output | 1 | one-clock pulse: the acquisition completed | high | `clk` | 0 |
| `full_evt` | output | 1 | one-clock pulse: the write pointer wrapped for the first time in this acquisition | high | `clk` | 0 |

### Internal signals used by the verification

The bound checker `tb/cov/Trace_Buffer_sva.sv` connects these by name (`.*`) and reads `mem` through
the hierarchy; the APB test `tb/apb/Trace_Buffer_apb_func.svh` reads `en` and `acq`.

| Signal | Width | Meaning |
|---|---|---|
| `mem` | 41 × `DEPTH` | the RAM: {atbytes, atid, atdata} per word |
| `en` | 1 | CTRL[0] |
| `full` | 1 | STS.FULL |
| `trigd` | 1 | STS.TRIGGERED |
| `acq` | 1 | STS.ACQCOMP |
| `stop_trg` | 1 | FFCR[0] |
| `flush_trg` | 1 | FFCR[1] |
| `rwp` | AW | write pointer, AW = clog2(`DEPTH`) |
| `rrp` | AW | read pointer |
| `trg` | AW + 1 | TRG |
| `rid` | 9 | RID |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/Trace_Buffer.md`](../ip/Trace_Buffer.md) (source: `scripts/apb/specs/Trace_Buffer.json`); do not edit by hand.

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

### Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x54420100.
2. Write 0x3 to IRQ_STATUS (0x004) to clear any stale bits.
3. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x3 enables all).
4. Access the core's registers through the CORE words (0x014 onward), one word per core register; write whole words (PSTRB = 0xF), a partial write is dropped with PSLVERR.
5. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Write RWP (usually 0), TRG and FFCR (STOP = 1, FLUSH as needed), then CTRL = 1.
2. Wait for ACQ_COMP (or poll STS.ACQCOMP), or write CTRL = 0 to stop by hand.
3. If STS.FULL: write RRP = RWP and read DEPTH words; else write RRP = 0 and read RWP words. Read RID after each RRD for the trace ID.
<!-- /AUTO:registers -->

## 3. Timing

Conventions: every flop is clocked on the rising edge of `clk` and reset asynchronously by `rst_n`
low (the RAM is not reset). A register access is the clock in which `wen` / `ren` is high; its
effect is visible from the next clock.

### 3.1 Register port

Indices: 0 CTRL, 1 STS (RO {FLUSHING = `afvalid`, ACQCOMP, TRIGGERED, FULL}), 2 RRD (RO), 3 RID
(RO), 4 RRP, 5 RWP, 6 TRG (AW + 1 bits), 7 FFCR ({FLUSH, STOP}; bit 2 is a write-1 command and
reads 0), 8 DEPTH (RO). Others read 0 and ignore writes.

### 3.2 Capture

- Capturing = CTRL[0] AND NOT ACQCOMP. A beat (`atvalid`, always taken) while capturing writes
  RAM[`rwp`] = {atbytes, atid, atdata} and `rwp <= rwp + 1` (wrapping); the beat at `rwp` =
  `DEPTH` - 1 sets FULL, and `full_evt` pulses in the next clock if FULL was clear.
- Beats outside a capture are dropped.
- A CTRL write with bit 0 = 1 while CTRL[0] = 0 clears FULL, TRIGGERED and ACQCOMP (a new
  acquisition); `rwp` is kept. A write to RWP sets `rwp` and clears FULL (it wins over a beat in
  the same clock).

### 3.3 Trigger and completion

- Trigger event: capturing, TRIGGERED = 0, `trig_in` = 1 and `trig_in` was 0 in the previous clock
  (a level held over the enable is not an edge). It sets TRIGGERED and loads a counter with TRG.
- Each beat captured after the trigger clock decrements the counter (down to 0).
- With FFCR.STOP = 1 the acquisition completes on the trigger itself when TRG = 0, else on the beat
  that takes the counter from 1 to 0 (the TRG-th word after the trigger): ACQCOMP sets, capture
  stops, `acq_comp` pulses in the next clock. With STOP = 0 the trigger is only recorded.
- Further triggers are ignored until a new acquisition.

### 3.4 Read-out

`rdata` at RRD is RAM[`rrp`][31:0]. A read of RRD (`ren`) sets `rrp <= rrp + 1` (wrapping) and RID
to RAM[`rrp`][40:32]. A write to RRP wins over the advance.

### 3.5 Flush

`afvalid` rises in the clock after a trigger event with FFCR.FLUSH = 1 or an FFCR write with bit 2
set, and falls in the clock after `afvalid` and `afready` are both 1 (a new request in that clock is
dropped). `afready` without `afvalid` is ignored.

### 3.6 Reset

While `rst_n` is low every register is 0 (pointers, flags, TRG, FFCR, RID); `afvalid`, `acq_comp`,
`full_evt` 0. The RAM keeps its contents.

## 4. Parameters

| Parameter | Default | Legal range | Effect |
|---|---|---|---|
| `DEPTH` | 64 | a power of 2, 4..1024 (verified at 64) | RAM words; pointer widths |

## 5. Errors and corner cases

| Case | Behaviour |
|---|---|
| beat while disabled or after ACQCOMP | dropped (`atready` stays 1) |
| trigger while disabled, after ACQCOMP, or a second trigger | ignored |
| `trig_in` already high when capture starts | no trigger until it falls and rises |
| TRG > `DEPTH` with STOP | the buffer wraps; the last `DEPTH` words are kept |
| STOP = 0 | the trigger is recorded, capture continues until CTRL = 0 |
| RWP written while capturing | capture continues from the new address; FULL clears |
| RRD of a word never written | undefined data (the RAM is not reset) |
| flush request while a flush is pending | no effect |
| `afready` without `afvalid` | ignored |

## 6. TB check map

Messages are printed by `tb/Trace_Buffer_tb.sv` as `ERROR @<time>: <message>`; a reference model
(RAM, pointers, flags, trigger counter, flush) is compared every clock with the word at `raddr`,
`afvalid`, `acq_comp` and `full_evt`. Assertions `a_*` are in the bound checker
`tb/cov/Trace_Buffer_sva.sv`.

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "atready low" | `atready` is always 1 | §3.2 |
| "afvalid" | `afvalid` equals the model | §3.5 |
| "acq_comp" | `acq_comp` equals the model | §3.3 |
| "full_evt" | `full_evt` equals the model | §3.2 |
| "read [" | the word at `raddr` equals the model every clock | §3.1 |
| "acquisition did not complete" | STOP completes the acquisition TRG words after the trigger | §3.3 |
| "RRP did not wrap back after DEPTH reads" | RRD reads advance RRP and wrap | §3.4 |
| "a trigger level held over the enable triggered" | only a rising edge triggers | §3.3 |
| "no flush on the trigger" | FFCR.FLUSH starts a flush on the trigger | §3.5 |
| "flush never answered" | `afready` ends the flush | §3.5 |
| "no flush by hand" | FFCR bit 2 starts a flush | §3.5 |
| "re-enable did not clear FULL / TRIGGERED / ACQCOMP" | a new acquisition clears the flags | §3.2 |
| "random mix too thin" | the random mix completed, wrapped and read out enough times | §6 |
| a_atready | `atready` is 1 | §3.2 |
| a_trigger_state | TRIGGERED / ACQCOMP match the checker's trigger state | §3.3 |
| a_acq_comp | `acq_comp` pulses after completion | §3.3 |
| a_ram_write | a captured beat lands in RAM[`rwp`] | §3.2 |
| a_rwp_step | `rwp` advances per captured beat | §3.2 |
| a_rwp_hold | `rwp` holds otherwise | §3.2 |
| a_rwp_write | RWP write sets `rwp` and clears FULL | §3.2 |
| a_full_set | the beat at the last address sets FULL | §3.2 |
| a_full_evt | `full_evt` pulses on the first wrap | §3.2 |
| a_rrd_data | RRD reads RAM[`rrp`] | §3.4 |
| a_rrd_step | an RRD read advances `rrp` and loads RID | §3.4 |
| a_rrp_hold | `rrp` holds otherwise | §3.4 |
| a_flush_end | `afvalid` falls after the handshake | §3.5 |
| a_flush_start | a flush request raises `afvalid` | §3.5 |
| a_flush_hold | `afvalid` holds until `afready` | §3.5 |
| a_flush_idle | no `afvalid` without a request | §3.5 |
| a_sts_read | STS layout | §3.1 |
| a_reset | reset state | §3.6 |
