# GIC-style interrupt controller: 32 interrupt IDs (8 software-generated, 24 peripheral lines, level or edge), 4-bit priorities, per-ID target CPUs, NCPU CPU interfaces with priority mask, acknowledge, end of interrupt and preemption

Protocol IP `Interrupt_Controller`, version 1.0. Apache-2.0.

| Item | Value |
|---|---|
| Core | `Interrupt_Controller_top` (`rtl/Interrupt_Controller_top.sv`) |
| Register interface | APB4 slave `Interrupt_Controller_apb`, 32-bit data, 12-bit byte address, zero wait states |
| Clock, reset | PCLK (rising edge), PRESETN (active low, asynchronous) |
| ID register | 0x47430100 (code 0x4743, version 1.0) |
| Registers | 42 words, 0x000 to 0x0A4 |
| Interrupts | 1 sources into one level-high `irq` |
| Core register port | CORE (37 words) |
| Protocol pins | 2 pass-through |

## Overview

Interrupt_Controller_top v1.0: a GIC-style interrupt controller for small multi-core systems: one distributor and NCPU CPU interfaces behind a word-indexed register port.

- 32 interrupt IDs. IDs 0..7 are software-generated (SGI, raised by a
write to SGIR); IDs 8..31 are peripheral lines irq_in[23:0], synchronous
to clk, each configurable as level (CFG bit 0) or rising edge (1).
- Per ID: enable, pending, active, a 4-bit priority (byte field [7:4],
0 is the highest) and an NCPU-bit target mask. Pending is a latch (set
by an edge, an ISPEND write or SGIR; cleared by ICPEND or by an
acknowledge; an edge in the clock of its acknowledge is kept) ORed,
for a level ID, with the registered line.
- CPU c sees the highest-priority ID (lowest ID on a tie) that is
enabled, pending, not active and targets c. It is signalled on
irq_out[c] (registered) when the distributor and CPU interface c are
enabled, its priority is below the priority mask PMR and below the
running priority RPR (the highest priority active ID that c
acknowledged): an ID of higher priority preempts.
- A read of IAR acknowledges the signalled ID (it becomes active, owned
by c, its pending latch clears) and returns it; with nothing signalled
it returns 1023 (spurious) and changes nothing. An EOIR write of an ID
that is active and owned by c deactivates it; any other EOIR write sets
eoi_err for one clock and changes nothing.
- Register port: wen with waddr / wdata writes the word at waddr; rdata
is the word at raddr (combinational); ren marks a read access, used for
the IAR side effect. Indices (words):
0 CTRL     [0] distributor enable
1 TYPE     RO {NCPU[11:8], NIRQ[7:0]} with [15:12] = 4 priority bits
2 ISENABLE W1S / read enables        3 ICENABLE W1C / read enables
4 ISPEND   W1S / read pending         5 ICPEND   W1C / read pending
6 ACTIVE   RO                          7 CFG      1 edge, 0 level
(IDs 0..7 read 1, fixed)
8..15  PRIO   ID 4k+j in byte j of word 8+k, bits [7:4]
16..23 TARGET ID 4k+j in byte j of word 16+k, bits [NCPU-1:0]
24 SGIR    WO [2:0] SGI ID, [23:16] target list (replaces its TARGET)
32+8c+0 CCTRL [0] CPU interface enable   32+8c+1 PMR [7:4]
32+8c+2 IAR   RO, acknowledge             32+8c+3 EOIR WO [9:0] ID
32+8c+4 RPR   RO {prio,4'h0}, 0xFF idle   32+8c+5 HPPIR RO ID or 1023
Other indices read 0 and ignore writes.

Features:

- 32 interrupt IDs: 0..7 software-generated (SGIR), 8..31 the peripheral lines `irq_in[23:0]` (synchronous to PCLK), each level or rising-edge (CFG).
- Per ID: enable, pending, active, a 4-bit priority (0 highest) and a target CPU mask; NCPU (default 2) CPU interfaces, each with an enable and a priority mask.
- Each CPU is signalled (`irq_out[c]`) with its highest-priority pending ID (lowest ID on a tie) when it is below the priority mask and below the running priority: a higher-priority ID preempts.
- Acknowledge by reading C<c>_IAR (1023 when nothing is signalled), end of interrupt by writing the ID to C<c>_EOIR; a wrong EOI raises the EOI_ERR interrupt and changes nothing.
- A level ID still asserted at its EOI is pending again at once; an edge in the clock of its acknowledge is kept.

`irq_in` and `irq_out` pass through as wrapper pins: irq_out[c] goes to CPU c, irq_in are the peripheral interrupt lines (synchronize asynchronous sources first).
The register model follows the GICv2 programmers' model in spirit (distributor enable / set-enable / clear-enable / set-pending / clear-pending / active / config / priority / targets / SGI register; CPU interface control, priority mask, acknowledge, EOI, running priority, highest pending), with a compact word layout. It is not register compatible with any Arm GIC and has no security groups, binary point or banked per-CPU IDs.
Registers of the CPU interfaces past NCPU read 0; reserved words read 0 and ignore writes. Core registers take whole-word writes only (PSTRB != 4'hF: dropped with PSLVERR).

## Files

| File | Content |
|---|---|
| `rtl/Interrupt_Controller_top.sv` | protocol core |
| `rtl/Interrupt_Controller_apb.sv` | APB4 register wrapper (generated) |
| `tb/Interrupt_Controller_tb.sv` | core testbench |
| `tb/Interrupt_Controller_apb_tb.sv`, `tb/apb/Interrupt_Controller_apb_func.svh` | wrapper testbench (generated part + IP-specific part) |
| `tb/cov/Interrupt_Controller_sva.sv`, `tb/cov/Interrupt_Controller_apb_sva.sv` | coverage checkers (core, wrapper) |
| `scripts/apb/specs/Interrupt_Controller.json` | register spec the wrapper, TB, checker and this page are generated from |

How to run the tests and the coverage flow: see [Running and verifying](#running-and-verifying).

## Parameters

`Interrupt_Controller_apb` has the core's parameters and passes them to `Interrupt_Controller_top` unchanged.

| Parameter | Type | Default |
|---|---|---|
| `NCPU` | int | `2` |

## Wrapper pins

Pins of `Interrupt_Controller_apb`. Widths of the pass-through pins are at the default parameters.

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
| `irq_in` | input | 24 | protocol pin, core port `irq_in` |
| `irq_out` | output | 2 | protocol pin, core port `irq_out` |

## Core ports

| Port | Dir | Width | In the APB wrapper |
|---|---|---|---|
| `clk` | input | 1 | PCLK |
| `rst_n` | input | 1 | PRESETN |
| `wen` | input | 1 | write to a CORE word |
| `waddr` | input | 6 | CORE word index |
| `wdata` | input | 32 | CORE write data |
| `ren` | input | 1 | read of a CORE word |
| `raddr` | input | 6 | CORE word index |
| `rdata` | output | 32 | CORE read data |
| `irq_in` | input | 24 | pin (pass-through) |
| `irq_out` | output | 2 | pin (pass-through) |
| `eoi_err` | output | 1 | IRQ_STATUS.EOI_ERR |

## APB wrapper

`Interrupt_Controller_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

Pass-through pins: `irq_in`, `irq_out`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x47430100 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | CTRL | RW (core) | core | [0] distributor enable |
| 0x018 | TYPE | RO (core) | core | {[15:12] priority bits = 4, [11:8] NCPU, [7:0] interrupt IDs = 32} |
| 0x01C | ISENABLE | RW (core) | core | write 1s: enable those IDs; read: enables |
| 0x020 | ICENABLE | RW (core) | core | write 1s: disable those IDs; read: enables |
| 0x024 | ISPEND | RW (core) | core | write 1s: set those pending latches; read: pending (latch, or level line high) |
| 0x028 | ICPEND | RW (core) | core | write 1s: clear those pending latches; read: pending |
| 0x02C | ACTIVE | RO (core) | core | active IDs (acknowledged, no EOI yet) |
| 0x030 | CFG | RW (core) | core | per ID: 1 rising edge, 0 level; IDs 0..7 (SGIs) read 1 and cannot be changed |
| 0x034 | PRIO0 | RW (core) | core | priorities of IDs 0..3: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x038 | PRIO1 | RW (core) | core | priorities of IDs 4..7: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x03C | PRIO2 | RW (core) | core | priorities of IDs 8..11: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x040 | PRIO3 | RW (core) | core | priorities of IDs 12..15: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x044 | PRIO4 | RW (core) | core | priorities of IDs 16..19: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x048 | PRIO5 | RW (core) | core | priorities of IDs 20..23: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x04C | PRIO6 | RW (core) | core | priorities of IDs 24..27: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x050 | PRIO7 | RW (core) | core | priorities of IDs 28..31: byte j, bits [7:4] (0 highest); bits [3:0] read 0 |
| 0x054 | TARGET0 | RW (core) | core | target CPUs of IDs 0..3: byte j, bits [NCPU-1:0] |
| 0x058 | TARGET1 | RW (core) | core | target CPUs of IDs 4..7: byte j, bits [NCPU-1:0] |
| 0x05C | TARGET2 | RW (core) | core | target CPUs of IDs 8..11: byte j, bits [NCPU-1:0] |
| 0x060 | TARGET3 | RW (core) | core | target CPUs of IDs 12..15: byte j, bits [NCPU-1:0] |
| 0x064 | TARGET4 | RW (core) | core | target CPUs of IDs 16..19: byte j, bits [NCPU-1:0] |
| 0x068 | TARGET5 | RW (core) | core | target CPUs of IDs 20..23: byte j, bits [NCPU-1:0] |
| 0x06C | TARGET6 | RW (core) | core | target CPUs of IDs 24..27: byte j, bits [NCPU-1:0] |
| 0x070 | TARGET7 | RW (core) | core | target CPUs of IDs 28..31: byte j, bits [NCPU-1:0] |
| 0x074 | SGIR | WO (core) | core | write: SGI [2:0] becomes pending with target list [23:16] (replaces its TARGET byte) |
| 0x078 | C0_CTRL | RW (core) | core | CPU 0 interface: [0] enable |
| 0x07C | C0_PMR | RW (core) | core | CPU 0 priority mask [7:4]: only priorities below it are signalled |
| 0x080 | C0_IAR | RO (core) | core | CPU 0 acknowledge: read returns the signalled ID and makes it active (1023: none, no effect) |
| 0x084 | C0_EOIR | WO (core) | core | CPU 0 end of interrupt: write [9:0] an ID it acknowledged; anything else raises EOI_ERR |
| 0x088 | C0_RPR | RO (core) | core | CPU 0 running priority {prio, 4'h0} (0xFF: no active ID) |
| 0x08C | C0_HPPIR | RO (core) | core | CPU 0 highest pending ID that targets it, enabled and not active (1023: none); no side effect |
| 0x090 | C1_CTRL | RW (core) | core | CPU 1 interface: [0] enable |
| 0x094 | C1_PMR | RW (core) | core | CPU 1 priority mask [7:4]: only priorities below it are signalled |
| 0x098 | C1_IAR | RO (core) | core | CPU 1 acknowledge: read returns the signalled ID and makes it active (1023: none, no effect) |
| 0x09C | C1_EOIR | WO (core) | core | CPU 1 end of interrupt: write [9:0] an ID it acknowledged; anything else raises EOI_ERR |
| 0x0A0 | C1_RPR | RO (core) | core | CPU 1 running priority {prio, 4'h0} (0xFF: no active ID) |
| 0x0A4 | C1_HPPIR | RO (core) | core | CPU 1 highest pending ID that targets it, enabled and not active (1023: none); no side effect |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x0A8 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x4743 | IP code |
| ID | 15:8 | MAJOR | RO | 0x01 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| CTRL | 31:0 | core register | RW (core) | core | written at core register 0 and read from core register 0 |
| TYPE | 31:0 | core register | RO (core) | core | read from core register 1 |
| ISENABLE | 31:0 | core register | RW (core) | core | written at core register 2 and read from core register 2 |
| ICENABLE | 31:0 | core register | RW (core) | core | written at core register 3 and read from core register 3 |
| ISPEND | 31:0 | core register | RW (core) | core | written at core register 4 and read from core register 4 |
| ICPEND | 31:0 | core register | RW (core) | core | written at core register 5 and read from core register 5 |
| ACTIVE | 31:0 | core register | RO (core) | core | read from core register 6 |
| CFG | 31:0 | core register | RW (core) | core | written at core register 7 and read from core register 7 |
| PRIO0 | 31:0 | core register | RW (core) | core | written at core register 8 and read from core register 8 |
| PRIO1 | 31:0 | core register | RW (core) | core | written at core register 9 and read from core register 9 |
| PRIO2 | 31:0 | core register | RW (core) | core | written at core register 10 and read from core register 10 |
| PRIO3 | 31:0 | core register | RW (core) | core | written at core register 11 and read from core register 11 |
| PRIO4 | 31:0 | core register | RW (core) | core | written at core register 12 and read from core register 12 |
| PRIO5 | 31:0 | core register | RW (core) | core | written at core register 13 and read from core register 13 |
| PRIO6 | 31:0 | core register | RW (core) | core | written at core register 14 and read from core register 14 |
| PRIO7 | 31:0 | core register | RW (core) | core | written at core register 15 and read from core register 15 |
| TARGET0 | 31:0 | core register | RW (core) | core | written at core register 16 and read from core register 16 |
| TARGET1 | 31:0 | core register | RW (core) | core | written at core register 17 and read from core register 17 |
| TARGET2 | 31:0 | core register | RW (core) | core | written at core register 18 and read from core register 18 |
| TARGET3 | 31:0 | core register | RW (core) | core | written at core register 19 and read from core register 19 |
| TARGET4 | 31:0 | core register | RW (core) | core | written at core register 20 and read from core register 20 |
| TARGET5 | 31:0 | core register | RW (core) | core | written at core register 21 and read from core register 21 |
| TARGET6 | 31:0 | core register | RW (core) | core | written at core register 22 and read from core register 22 |
| TARGET7 | 31:0 | core register | RW (core) | core | written at core register 23 and read from core register 23 |
| SGIR | 31:0 | core register | WO (core) | core | written at core register 24 |
| C0_CTRL | 31:0 | core register | RW (core) | core | written at core register 32 and read from core register 32 |
| C0_PMR | 31:0 | core register | RW (core) | core | written at core register 33 and read from core register 33 |
| C0_IAR | 31:0 | core register | RO (core) | core | read from core register 34 |
| C0_EOIR | 31:0 | core register | WO (core) | core | written at core register 35 |
| C0_RPR | 31:0 | core register | RO (core) | core | read from core register 36 |
| C0_HPPIR | 31:0 | core register | RO (core) | core | read from core register 37 |
| C1_CTRL | 31:0 | core register | RW (core) | core | written at core register 40 and read from core register 40 |
| C1_PMR | 31:0 | core register | RW (core) | core | written at core register 41 and read from core register 41 |
| C1_IAR | 31:0 | core register | RO (core) | core | read from core register 42 |
| C1_EOIR | 31:0 | core register | WO (core) | core | written at core register 43 |
| C1_RPR | 31:0 | core register | RO (core) | core | read from core register 44 |
| C1_HPPIR | 31:0 | core register | RO (core) | core | read from core register 45 |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | EOI_ERR | an EOIR write of an ID that is not active, was acknowledged by the other CPU, or is out of range |

### Core register port

The CORE words reach the core's own register port. A write to one pulses `wen` for one clock with `waddr` (the core register) and `wdata` (PWDATA's low bits); it must cover the whole word (PSTRB = 4'hF): a partial write is dropped with PSLVERR. A read drives `raddr` (the core register) and pulses `ren` during the access phase and returns `rdata`.

## Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x47430100.
2. Write 0x1 to IRQ_STATUS (0x004) to clear any stale bits.
3. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x1 enables all).
4. Access the core's registers through the CORE words (0x014 onward), one word per core register; write whole words (PSTRB = 0xF), a partial write is dropped with PSLVERR.
5. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Set PRIO*, TARGET* and CFG for the IDs in use, then ISENABLE.
2. Set C<c>_PMR (0xF0 lets priorities 0..14 through) and C<c>_CTRL = 1 for each CPU, then CTRL = 1.
3. On irq_out[c]: read C<c>_IAR; 1023 means nothing to do (spurious); otherwise service the ID and write it to C<c>_EOIR.
4. Software interrupt: write SGIR with the SGI ID in [2:0] and the target CPUs in [23:16].

## Running and verifying

All commands run from the repository root. Icarus Verilog 12 and Yosys 0.33 are enough for steps 1 to 3; step 4 also needs Verilator 5.052 and pyslang (see [README, Setup](../../README.md#setup)).

| Step | Command | Pass when | Output |
|---|---|---|---|
| 1. Core test | `make -f Makefile.Interrupt_Controller sim` | a `TEST PASSED` line, no `ERROR` | console |
| 2. Core synthesis | `make -f Makefile.Interrupt_Controller syn` | Yosys ends without `ERROR`; `stat` prints the cell count | `work/Interrupt_Controller_top.json` |
| 3. APB wrapper test + synthesis | `make -f Makefile.Interrupt_Controller apb` | `TEST PASSED: Interrupt_Controller_apb`, then Yosys without `ERROR` | console, `work/Interrupt_Controller_apb.json` |
| 4. Coverage (core, wrapper) | `bash scripts/cov/run_cov.sh Interrupt_Controller`<br>`bash scripts/cov/run_cov.sh Interrupt_Controller_apb` | `RESULT: CLOSED` (all five metrics 100%) | `work/cov/Interrupt_Controller/score.json`, `work/cov/Interrupt_Controller_apb/score.json` |

Expected end of a step 4 run:

```
===== Interrupt_Controller =====
TEST: PASSED   SVA_FAILURES: 0
LINE ... TOGGLE ... FSM ... SVA ... FUNCTIONAL  (each n/n, 100.0%)
RESULT: CLOSED
```

**Core test** (`tb/Interrupt_Controller_tb.sv`): drives `Interrupt_Controller_top` through its own ports against a protocol peer or model and checks every result itself; any mismatch prints `ERROR`, and `TEST PASSED` is printed only when there were none.

**APB wrapper test** (`tb/Interrupt_Controller_apb_tb.sv`), in this order:

1. Reset values of every register, ID included.
2. Writes to read-only registers are ignored.
3. Each RW register: all ones, all zeros, then 16 random writes with every PSTRB byte-lane pattern, read back each time.
4. Unmapped and misaligned addresses, reads and writes: PSLVERR, read data 0, no side effect on other registers.
5. Back-to-back transfers with no idle cycle.
6. IP traffic through the registers only (`tb/apb/Interrupt_Controller_apb_func.svh`): the programming sequence above, every interrupt bit set, enabled and cleared (100% wrapper toggle coverage confirms each bit moved).
7. PRESETN asserted mid-run: `irq` and PRDATA go to 0, registers return to reset values.

**Checkers** (`tb/cov/Interrupt_Controller_sva.sv`, `tb/cov/Interrupt_Controller_apb_sva.sv`): SVA protocol and APB assertions plus covergroups, bound in by the coverage flow. An assertion failure prints `SVA_FAIL` and fails the run even when the test itself passed.

Whole portfolio: `bash scripts/ci_regression.sh` runs steps 1 to 3 for every IP (what CI runs), and `bash scripts/cov/run_all.sh 4` runs step 4 for every IP.

## Verification

Five-metric coverage with Verilator 5.052 (`scripts/cov/run_cov.sh`); see [COVERAGE_CLOSURE.md](../COVERAGE_CLOSURE.md) for the flow. Line and toggle count only the named RTL file.

| Scope | Test | Line | Toggle | FSM | SVA | Functional |
|---|---|---|---|---|---|---|
| core `rtl/Interrupt_Controller_top.sv` | pass | 70/70 | 1202/1202 | n/a | 17/17 | 50/50 |
| wrapper `rtl/Interrupt_Controller_apb.sv` | pass | 53/53 | 650/650 | n/a | 11/11 | 98/98 |

Core TB (tb/Interrupt_Controller_tb.sv): a reference model of the distributor and both CPU interfaces checks every register read, irq_out and eoi_err every clock; directed level / edge / SGI / tie / mask / preemption / nesting / invalid-EOI cases, every ID taken by each CPU at every priority, then 15000 random accesses on random lines.
Checker tb/cov/Interrupt_Controller_sva.sv: recomputes the highest pending ID, running priority and signal condition per CPU from the core state and checks irq_out, IAR / HPPIR / RPR reads, the IDs that become active or inactive, the pending latch update, eoi_err and the reset state; coverage of acknowledges per CPU, priority, source kind and preemption, the reasons for a spurious read and the kinds of EOI.
