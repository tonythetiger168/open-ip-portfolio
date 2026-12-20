# CoreSight-style cross-trigger interface: 8 trigger inputs and outputs, 4 broadcast channels, software channel events, channel gate and handshake outputs

Protocol IP `Cross_Trigger`, version 1.0. Apache-2.0.

| Item | Value |
|---|---|
| Core | `Cross_Trigger_top` (`rtl/Cross_Trigger_top.sv`) |
| Register interface | APB4 slave `Cross_Trigger_apb`, 32-bit data, 12-bit byte address, zero wait states |
| Clock, reset | PCLK (rising edge), PRESETN (active low, asynchronous) |
| ID register | 0x43540100 (code 0x4354, version 1.0) |
| Registers | 34 words, 0x000 to 0x084 |
| Interrupts | 1 sources into one level-high `irq` |
| Core register port | CORE (29 words) |
| Protocol pins | 4 pass-through |

## Overview

Cross_Trigger_top v1.0: a CoreSight-style cross-trigger interface (CTI). It connects NTRIG trigger inputs and NTRIG trigger outputs of one debug domain (processor halt / restart, trace start / stop, PMU overflow, ...) to NCH broadcast channels shared with other cross-trigger interfaces through a channel matrix (ch_in / ch_out).

- Trigger and channel inputs are synchronous to clk and registered once
(tin_q, cin_q). A trigger input i drives the channels set in INEN[i].
Software drives channels too: APPSET / APPCLEAR keep a channel level,
APPPULSE raises it for one clock.
- Local events (from trigger inputs and software) go out on ch_out,
masked by GATE (registered). The channels seen inside are the local
events ORed with cin_q.
- Trigger output j is the OR of the channels set in OUTEN[j], registered.
With HSK[j] = 1 (handshake) it is latched until software writes 1 to
INTACK[j] (a set in the clock of the acknowledge wins). irq_trig is high
while any handshake output is latched.
- CTRL[0] = 0 disables the interface: trig_out and ch_out are held at 0
(latched outputs clear); the registers keep their values.
- Register port (whole words): wen with waddr / wdata writes; rdata is
the word at raddr (8 bits, combinational, no read side effects).
Indices:
0 CTRL       [0] enable                 1 INTACK   W1 clears latched outputs
2 APPSET     W1S / read app levels       3 APPCLEAR W1C / read app levels
4 APPPULSE   W1 one-clock channel event  5 TRIGINSTATUS  RO tin_q
6 TRIGOUTSTATUS RO trig_out              7 CHINSTATUS   RO cin_q
8 CHOUTSTATUS   RO ch_out                9 GATE     [NCH-1:0], reset all 1
10 HSK       [NTRIG-1:0]                 11 NTRIG RO, 12 NCH RO
16+i INEN[i] [NCH-1:0]                   24+j OUTEN[j] [NCH-1:0]
Other indices read 0 and ignore writes.

Features:

- NTRIG (8) trigger inputs and outputs of one debug domain (halt, restart, trace start / stop, PMU overflow, ...) and NCH (4) broadcast channels to a channel matrix (`ch_in` / `ch_out`).
- INEN maps each trigger input to channels, OUTEN maps channels to each trigger output; software raises channels with APPSET / APPCLEAR (levels) and APPPULSE (one clock).
- GATE masks which local events leave on `ch_out`; channel inputs from the matrix fire trigger outputs too.
- Per trigger output, HSK selects pulse (follows the channels) or handshake (latched until INTACK; the IRQ TRIG is set while one is latched).

`trig_in`, `trig_out`, `ch_in` and `ch_out` pass through as wrapper pins; all are synchronous to PCLK (synchronize asynchronous sources first).
The register set follows the CoreSight CTI programmers' model in spirit (CTICONTROL, CTIINTACK, CTIAPPSET / CLEAR / PULSE, CTIINEN / CTIOUTEN, CTIGATE, status registers) with a compact layout; it is not register compatible with Arm's CTI and has no lock, claim, authentication or integration registers.
Core registers take whole-word writes only (PSTRB != 4'hF: dropped with PSLVERR).

## Files

| File | Content |
|---|---|
| `rtl/Cross_Trigger_top.sv` | protocol core |
| `rtl/Cross_Trigger_apb.sv` | APB4 register wrapper (generated) |
| `tb/Cross_Trigger_tb.sv` | core testbench |
| `tb/Cross_Trigger_apb_tb.sv`, `tb/apb/Cross_Trigger_apb_func.svh` | wrapper testbench (generated part + IP-specific part) |
| `tb/cov/Cross_Trigger_sva.sv`, `tb/cov/Cross_Trigger_apb_sva.sv` | coverage checkers (core, wrapper) |
| `scripts/apb/specs/Cross_Trigger.json` | register spec the wrapper, TB, checker and this page are generated from |

How to run the tests and the coverage flow: see [Running and verifying](#running-and-verifying).

## Parameters

`Cross_Trigger_apb` has the core's parameters and passes them to `Cross_Trigger_top` unchanged.

| Parameter | Type | Default |
|---|---|---|
| `NTRIG` | int | `8` |
| `NCH` | int | `4` |

## Wrapper pins

Pins of `Cross_Trigger_apb`. Widths of the pass-through pins are at the default parameters.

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
| `trig_in` | input | 8 | protocol pin, core port `trig_in` |
| `trig_out` | output | 8 | protocol pin, core port `trig_out` |
| `ch_in` | input | 4 | protocol pin, core port `ch_in` |
| `ch_out` | output | 4 | protocol pin, core port `ch_out` |

## Core ports

| Port | Dir | Width | In the APB wrapper |
|---|---|---|---|
| `clk` | input | 1 | PCLK |
| `rst_n` | input | 1 | PRESETN |
| `wen` | input | 1 | write to a CORE word |
| `waddr` | input | 5 | CORE word index |
| `wdata` | input | 32 | CORE write data |
| `raddr` | input | 5 | CORE word index |
| `rdata` | output | 8 | CORE read data |
| `trig_in` | input | 8 | pin (pass-through) |
| `trig_out` | output | 8 | pin (pass-through) |
| `ch_in` | input | 4 | pin (pass-through) |
| `ch_out` | output | 4 | pin (pass-through) |
| `irq_trig` | output | 1 | IRQ_STATUS.TRIG |

## APB wrapper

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

## Programming sequence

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

## Running and verifying

All commands run from the repository root. Icarus Verilog 12 and Yosys 0.33 are enough for steps 1 to 3; step 4 also needs Verilator 5.052 and pyslang (see [README, Setup](../../README.md#setup)).

| Step | Command | Pass when | Output |
|---|---|---|---|
| 1. Core test | `make -f Makefile.Cross_Trigger sim` | a `TEST PASSED` line, no `ERROR` | console |
| 2. Core synthesis | `make -f Makefile.Cross_Trigger syn` | Yosys ends without `ERROR`; `stat` prints the cell count | `work/Cross_Trigger_top.json` |
| 3. APB wrapper test + synthesis | `make -f Makefile.Cross_Trigger apb` | `TEST PASSED: Cross_Trigger_apb`, then Yosys without `ERROR` | console, `work/Cross_Trigger_apb.json` |
| 4. Coverage (core, wrapper) | `bash scripts/cov/run_cov.sh Cross_Trigger`<br>`bash scripts/cov/run_cov.sh Cross_Trigger_apb` | `RESULT: CLOSED` (all five metrics 100%) | `work/cov/Cross_Trigger/score.json`, `work/cov/Cross_Trigger_apb/score.json` |

Expected end of a step 4 run:

```
===== Cross_Trigger =====
TEST: PASSED   SVA_FAILURES: 0
LINE ... TOGGLE ... FSM ... SVA ... FUNCTIONAL  (each n/n, 100.0%)
RESULT: CLOSED
```

**Core test** (`tb/Cross_Trigger_tb.sv`): drives `Cross_Trigger_top` through its own ports against a protocol peer or model and checks every result itself; any mismatch prints `ERROR`, and `TEST PASSED` is printed only when there were none.

**APB wrapper test** (`tb/Cross_Trigger_apb_tb.sv`), in this order:

1. Reset values of every register, ID included.
2. Writes to read-only registers are ignored.
3. Each RW register: all ones, all zeros, then 16 random writes with every PSTRB byte-lane pattern, read back each time.
4. Unmapped and misaligned addresses, reads and writes: PSLVERR, read data 0, no side effect on other registers.
5. Back-to-back transfers with no idle cycle.
6. IP traffic through the registers only (`tb/apb/Cross_Trigger_apb_func.svh`): the programming sequence above, every interrupt bit set, enabled and cleared (100% wrapper toggle coverage confirms each bit moved).
7. PRESETN asserted mid-run: `irq` and PRDATA go to 0, registers return to reset values.

**Checkers** (`tb/cov/Cross_Trigger_sva.sv`, `tb/cov/Cross_Trigger_apb_sva.sv`): SVA protocol and APB assertions plus covergroups, bound in by the coverage flow. An assertion failure prints `SVA_FAIL` and fails the run even when the test itself passed.

Whole portfolio: `bash scripts/ci_regression.sh` runs steps 1 to 3 for every IP (what CI runs), and `bash scripts/cov/run_all.sh 4` runs step 4 for every IP.

## Verification

Five-metric coverage with Verilator 5.052 (`scripts/cov/run_cov.sh`); see [COVERAGE_CLOSURE.md](../COVERAGE_CLOSURE.md) for the flow. Line and toggle count only the named RTL file.

| Scope | Test | Line | Toggle | FSM | SVA | Functional |
|---|---|---|---|---|---|---|
| core `rtl/Cross_Trigger_top.sv` | pass | 40/40 | 384/384 | n/a | 12/12 | 49/49 |
| wrapper `rtl/Cross_Trigger_apb.sv` | pass | 46/46 | 580/580 | n/a | 10/10 | 82/82 |

Core TB (tb/Cross_Trigger_tb.sv): a reference model checks every register read and trig_out / ch_out / irq_trig every clock; each trigger input through each channel to each output, gating, matrix inputs, software levels and pulses, handshake and INTACK (also against a held channel), disable while latched, reset; then 16000 random operations.
Checker tb/cov/Cross_Trigger_sva.sv: rebuilds the channel events and trigger outputs from the registers and checks ch_out, trig_out, irq_trig, the input registers, register writes and status reads; coverage of every channel source, gating, every trigger output in both modes and the kinds of INTACK.
