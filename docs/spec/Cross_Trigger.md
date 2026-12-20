<!-- SPDX-License-Identifier: Apache-2.0 -->
# Cross_Trigger: design specification

A CoreSight-style cross-trigger interface (CTI): it connects `NTRIG` trigger inputs and outputs of
one debug domain (halt and restart requests, trace start / stop, PMU overflow) to `NCH` broadcast
channels shared with other cross-trigger interfaces through a channel matrix. INEN maps trigger
inputs to channels, OUTEN maps channels to trigger outputs, software raises channels (levels and
pulses), GATE masks what leaves on `ch_out`, and each output is a pulse or a handshake held until
INTACK. The register set follows Arm's CTI in spirit with a compact layout; it is not register
compatible and has no lock, claim, authentication, integration or asynchronous bridge logic (a
channel matrix is an OR of the `ch_out` of every interface per channel, outside the core). Core `Cross_Trigger_top` (`rtl/Cross_Trigger_top.sv`), testbench `tb/Cross_Trigger_tb.sv`, checker `tb/cov/Cross_Trigger_sva.sv`.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset | low | async | - |
| `wen` | input | 1 | register write: the word at `waddr` takes `wdata` | high | `clk` | - |
| `waddr` | input | 5 | register index of a write (§3.1) | - | `clk` | - |
| `wdata` | input | 32 | write data (bits used per register) | - | `clk` | - |
| `raddr` | input | 5 | register index of a read | - | `clk` | - |
| `rdata` | output | 8 | the word at `raddr`; combinational, no side effect | - | comb | - |
| `trig_in` | input | 8 | trigger inputs, levels sampled every clock | high | `clk` | - |
| `trig_out` | output | 8 | trigger outputs, registered (§3.3) | high | `clk` | 0 |
| `ch_in` | input | 4 | channel inputs from the matrix | high | `clk` | - |
| `ch_out` | output | 4 | channel outputs to the matrix: local events through GATE, registered | high | `clk` | 0 |
| `irq_trig` | output | 1 | a handshake trigger output is latched: OR of `trig_out & hsk`; combinational from flops | high | `clk` | 0 |

### Internal signals used by the verification

The bound checker `tb/cov/Cross_Trigger_sva.sv` connects these by name (`.*`); the TB reads none.

| Signal | Width | Meaning |
|---|---|---|
| `en` | 1 | CTRL[0] |
| `app` | `NCH` | software channel levels (APPSET / APPCLEAR) |
| `apulse` | `NCH` | software channel pulses: APPPULSE data of the previous clock |
| `gate` | `NCH` | GATE |
| `cin_q` | `NCH` | `ch_in` registered |
| `hsk` | `NTRIG` | HSK |
| `tin_q` | `NTRIG` | `trig_in` registered |
| `inen` | `NTRIG` × `NCH` | INEN[i] in bits [`NCH`·i +: `NCH`] |
| `outen` | `NTRIG` × `NCH` | OUTEN[j] in bits [`NCH`·j +: `NCH`] |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/Cross_Trigger.md`](../ip/Cross_Trigger.md) (source: `scripts/apb/specs/Cross_Trigger.json`); do not edit by hand.

`Cross_Trigger_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

Pass-through pins: `trig_in`, `trig_out`, `ch_in`, `ch_out`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x43540100 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | CTRL | RW (core) | core | [0] enable: 0 holds trig_out and ch_out at 0 (latched outputs clear) |
| 0x018 | INTACK | WO (core) | core | write 1s: release those latched (handshake) trigger outputs |
| 0x01C | APPSET | RW (core) | core | write 1s: raise those channels (software level); read: software levels |
| 0x020 | APPCLEAR | RW (core) | core | write 1s: drop those software channel levels; read: software levels |
| 0x024 | APPPULSE | WO (core) | core | write 1s: a one-clock event on those channels |
| 0x028 | TRIGINSTATUS | RO (core) | core | trigger inputs, registered |
| 0x02C | TRIGOUTSTATUS | RO (core) | core | trigger outputs |
| 0x030 | CHINSTATUS | RO (core) | core | channel inputs from the matrix, registered |
| 0x034 | CHOUTSTATUS | RO (core) | core | channel outputs to the matrix |
| 0x038 | GATE | RW (core) | core | [NCH-1:0] 1 lets local events out on ch_out (reset all 1) |
| 0x03C | HSK | RW (core) | core | [NTRIG-1:0] 1: trigger output latched until INTACK; 0: follows its channels |
| 0x040 | DEVID_TRIG | RO (core) | core | NTRIG (trigger inputs and outputs) |
| 0x044 | DEVID_CH | RO (core) | core | NCH (channels) |
| 0x048 | INEN0 | RW (core) | core | [NCH-1:0] channels driven by trigger input 0 |
| 0x04C | INEN1 | RW (core) | core | [NCH-1:0] channels driven by trigger input 1 |
| 0x050 | INEN2 | RW (core) | core | [NCH-1:0] channels driven by trigger input 2 |
| 0x054 | INEN3 | RW (core) | core | [NCH-1:0] channels driven by trigger input 3 |
| 0x058 | INEN4 | RW (core) | core | [NCH-1:0] channels driven by trigger input 4 |
| 0x05C | INEN5 | RW (core) | core | [NCH-1:0] channels driven by trigger input 5 |
| 0x060 | INEN6 | RW (core) | core | [NCH-1:0] channels driven by trigger input 6 |
| 0x064 | INEN7 | RW (core) | core | [NCH-1:0] channels driven by trigger input 7 |
| 0x068 | OUTEN0 | RW (core) | core | [NCH-1:0] channels that fire trigger output 0 |
| 0x06C | OUTEN1 | RW (core) | core | [NCH-1:0] channels that fire trigger output 1 |
| 0x070 | OUTEN2 | RW (core) | core | [NCH-1:0] channels that fire trigger output 2 |
| 0x074 | OUTEN3 | RW (core) | core | [NCH-1:0] channels that fire trigger output 3 |
| 0x078 | OUTEN4 | RW (core) | core | [NCH-1:0] channels that fire trigger output 4 |
| 0x07C | OUTEN5 | RW (core) | core | [NCH-1:0] channels that fire trigger output 5 |
| 0x080 | OUTEN6 | RW (core) | core | [NCH-1:0] channels that fire trigger output 6 |
| 0x084 | OUTEN7 | RW (core) | core | [NCH-1:0] channels that fire trigger output 7 |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x088 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x4354 | IP code |
| ID | 15:8 | MAJOR | RO | 0x01 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| CTRL | 31:0 | core register | RW (core) | core | written at core register 0 and read from core register 0 |
| INTACK | 31:0 | core register | WO (core) | core | written at core register 1 |
| APPSET | 31:0 | core register | RW (core) | core | written at core register 2 and read from core register 2 |
| APPCLEAR | 31:0 | core register | RW (core) | core | written at core register 3 and read from core register 3 |
| APPPULSE | 31:0 | core register | WO (core) | core | written at core register 4 |
| TRIGINSTATUS | 7:0 | core register | RO (core) | core | read from core register 5 |
| TRIGOUTSTATUS | 7:0 | core register | RO (core) | core | read from core register 6 |
| CHINSTATUS | 7:0 | core register | RO (core) | core | read from core register 7 |
| CHOUTSTATUS | 7:0 | core register | RO (core) | core | read from core register 8 |
| GATE | 31:0 | core register | RW (core) | core | written at core register 9 and read from core register 9 |
| HSK | 31:0 | core register | RW (core) | core | written at core register 10 and read from core register 10 |
| DEVID_TRIG | 7:0 | core register | RO (core) | core | read from core register 11 |
| DEVID_CH | 7:0 | core register | RO (core) | core | read from core register 12 |
| INEN0 | 31:0 | core register | RW (core) | core | written at core register 16 and read from core register 16 |
| INEN1 | 31:0 | core register | RW (core) | core | written at core register 17 and read from core register 17 |
| INEN2 | 31:0 | core register | RW (core) | core | written at core register 18 and read from core register 18 |
| INEN3 | 31:0 | core register | RW (core) | core | written at core register 19 and read from core register 19 |
| INEN4 | 31:0 | core register | RW (core) | core | written at core register 20 and read from core register 20 |
| INEN5 | 31:0 | core register | RW (core) | core | written at core register 21 and read from core register 21 |
| INEN6 | 31:0 | core register | RW (core) | core | written at core register 22 and read from core register 22 |
| INEN7 | 31:0 | core register | RW (core) | core | written at core register 23 and read from core register 23 |
| OUTEN0 | 31:0 | core register | RW (core) | core | written at core register 24 and read from core register 24 |
| OUTEN1 | 31:0 | core register | RW (core) | core | written at core register 25 and read from core register 25 |
| OUTEN2 | 31:0 | core register | RW (core) | core | written at core register 26 and read from core register 26 |
| OUTEN3 | 31:0 | core register | RW (core) | core | written at core register 27 and read from core register 27 |
| OUTEN4 | 31:0 | core register | RW (core) | core | written at core register 28 and read from core register 28 |
| OUTEN5 | 31:0 | core register | RW (core) | core | written at core register 29 and read from core register 29 |
| OUTEN6 | 31:0 | core register | RW (core) | core | written at core register 30 and read from core register 30 |
| OUTEN7 | 31:0 | core register | RW (core) | core | written at core register 31 and read from core register 31 |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | TRIG | a handshake trigger output is latched (until INTACK) |

### Core register port

The CORE words reach the core's own register port. A write to one pulses `wen` for one clock with `waddr` (the core register) and `wdata` (PWDATA's low bits); it must cover the whole word (PSTRB = 4'hF): a partial write is dropped with PSLVERR. A read drives `raddr` (the core register) during the access phase and returns `rdata`.

### Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x43540100.
2. Write 0x1 to IRQ_STATUS (0x004) to clear any stale bits.
3. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x1 enables all).
4. Access the core's registers through the CORE words (0x014 onward), one word per core register; write whole words (PSTRB = 0xF), a partial write is dropped with PSLVERR.
5. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Program INEN / OUTEN for the triggers in use and HSK for outputs that need a handshake (for example a CPU halt request).
2. Set CTRL = 1. Connect ch_in / ch_out of every cross-trigger interface through a channel matrix (an OR of all ch_out per channel).
3. On TRIG (or polling TRIGOUTSTATUS): handle the trigger, then write its bit to INTACK.
4. Software trigger: APPPULSE (one event) or APPSET / APPCLEAR (a held level) on a channel.
<!-- /AUTO:registers -->

## 3. Timing

Conventions: every flop is clocked on the rising edge of `clk` and reset asynchronously by `rst_n`
low. A write is the clock in which `wen` is high; its effect is visible from the next clock.

### 3.1 Register port

Indices: 0 CTRL ([0] enable), 1 INTACK (W1), 2 APPSET (write 1s set, read the levels), 3 APPCLEAR
(write 1s clear, read the levels), 4 APPPULSE (W1), 5 TRIGINSTATUS (`tin_q`), 6 TRIGOUTSTATUS
(`trig_out`), 7 CHINSTATUS (`cin_q`), 8 CHOUTSTATUS (`ch_out`), 9 GATE (reset all ones), 10 HSK,
11 NTRIG (RO), 12 NCH (RO), 16 + i INEN[i], 24 + j OUTEN[j] (i, j < `NTRIG`). Other indices, and
the write-only words, read 0; writes to read-only and reserved indices are ignored. `rdata` is 8
bits wide and combinational.

### 3.2 Channels

- Every clock: `tin_q <= trig_in`, `cin_q <= ch_in`, `apulse <=` APPPULSE write data (0 without a
  write): a software pulse lasts exactly one clock.
- Local event on channel c: `app[c]` OR `apulse[c]` OR any `tin_q[i]` with INEN[i][c].
- `ch_out <= en ? (local & gate) : 0`.
- Channel c inside the interface: local event OR `cin_q[c]` (matrix inputs are not sent back out).

So a trigger input reaches `ch_out` two clocks after it appears on `trig_in`.

### 3.3 Trigger outputs

- Raw output j: OR over the channels set in OUTEN[j].
- `trig_out <= en ? ((trig_out & hsk & ~ack) | raw) : 0`, where `ack` is the INTACK write data in
  that clock. With HSK[j] = 0 the output follows the channels (one clock later); with HSK[j] = 1 it
  stays set until an INTACK write with bit j while the raw output is 0 (a raw output in the clock of
  the INTACK keeps it set).
- A trigger input reaches `trig_out` two clocks after it appears on `trig_in`; a matrix input too.
- `irq_trig = |(trig_out & hsk)`.

### 3.4 Disable and reset

With CTRL[0] = 0 `trig_out` and `ch_out` are 0 from the next clock (latched outputs are dropped);
registers keep their values. While `rst_n` is low every register is 0 except GATE (all ones).

## 4. Parameters

| Parameter | Default | Legal range | Effect |
|---|---|---|---|
| `NTRIG` | 8 | 1..8 (verified at 8) | trigger inputs and outputs; INEN / OUTEN words |
| `NCH` | 4 | 1..8 (verified at 4) | channels |

## 5. Errors and corner cases

| Case | Behaviour |
|---|---|
| INTACK of a pulse (HSK = 0) output | no effect |
| INTACK while the output's channels are still active | the output stays set |
| HSK cleared while an output is latched | the output follows its channels from the next clock |
| CTRL = 0 with latched outputs | they clear; nothing comes out until CTRL = 1 |
| trigger input with INEN = 0 | no channel event (TRIGINSTATUS still shows it) |
| GATE = 0 on a channel | local events still fire local trigger outputs, but not `ch_out` |
| APPSET and APPCLEAR of the same channel | separate writes: the later one wins |
| writes to read-only or reserved indices | ignored |

## 6. TB check map

Messages are printed by `tb/Cross_Trigger_tb.sv` as `ERROR @<time>: <message>`; a reference model
runs on the same writes and pins, and every clock `trig_out`, `ch_out`, `irq_trig` and the word at
`raddr` are compared with it. Assertions `a_*` are in the bound checker `tb/cov/Cross_Trigger_sva.sv`.

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "trig_out" | `trig_out` equals the model every clock | §3.3 |
| "ch_out" | `ch_out` equals the model every clock | §3.2 |
| "irq_trig differs from the model" | `irq_trig` = OR of latched handshake outputs | §3.3 |
| "read [" | the word at `raddr` equals the model every clock | §3.1 |
| "outputs while disabled" | CTRL = 0 holds the outputs at 0 | §3.4 |
| "trigger" | each input through each channel to the expected output and `ch_out` | §3.2, §3.3 |
| "pulse output did not fall" | a pulse output follows its channel down | §3.3 |
| "GATE does not mask ch_out" | GATE masks `ch_out` | §3.2 |
| "channel input from the matrix" | `ch_in` fires outputs and is not echoed on `ch_out` | §3.2 |
| "APPSET level" | a software level drives its channel | §3.2 |
| "APPCLEAR" | APPCLEAR drops it | §3.2 |
| "APPPULSE: no channel event" | APPPULSE gives a channel event | §3.2 |
| "APPPULSE longer than one clock" | the event lasts one clock | §3.2 |
| "handshake output not latched" | HSK = 1 latches the output and raises `irq_trig` | §3.3 |
| "INTACK of other outputs cleared it" | INTACK acts per bit | §3.3 |
| "INTACK did not clear" | INTACK clears a latched output | §3.3 |
| "INTACK won over a held channel" | an active channel keeps a latched output set | §3.3 |
| "disable did not clear latched outputs" | CTRL = 0 drops latched outputs | §3.4 |
| "random mix too thin" | the random mix fired outputs and latched handshakes enough times | §6 |
| a_ch_out | `ch_out` = previous `en` ? local events & GATE : 0 | §3.2 |
| a_trig_out | `trig_out` update rule | §3.3 |
| a_irq_trig | `irq_trig` = OR of `trig_out & hsk` | §3.3 |
| a_inputs_registered | `tin_q` / `cin_q` are the inputs one clock later | §3.2 |
| a_apulse | `apulse` is the APPPULSE data for one clock | §3.2 |
| a_appset | APPSET ORs into the levels | §3.1 |
| a_appclear | APPCLEAR clears levels | §3.1 |
| a_app_hold | levels change only by those writes | §3.1 |
| a_cfg_write | INEN / OUTEN writes | §3.1 |
| a_status_read | status words read the inputs / outputs | §3.1 |
| a_unused_reads_zero | write-only and reserved words read 0 | §3.1 |
| a_reset | reset state | §3.4 |
