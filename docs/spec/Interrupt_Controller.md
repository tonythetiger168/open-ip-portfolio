<!-- SPDX-License-Identifier: Apache-2.0 -->
# Interrupt_Controller: design specification

A GIC-style interrupt controller: one distributor and `NCPU` CPU interfaces behind a word-indexed
register port. 32 interrupt IDs: 0..7 software-generated (SGIs), 8..31 the peripheral lines
`irq_in[23:0]`, level or rising edge. Per ID an enable, a pending latch, an active bit, a 4-bit
priority and a target CPU mask; per CPU an enable, a priority mask, acknowledge (IAR), end of
interrupt (EOIR), the running priority and preemption. The register model follows the GICv2
programmers' model in spirit with a compact layout; it is not register compatible with any Arm GIC.
Not implemented: security groups, binary point, banked per-CPU SGI / PPI IDs, the SGI source CPU
field, affinity routing and message-based interrupts. Core `Interrupt_Controller_top` (`rtl/Interrupt_Controller_top.sv`), testbench `tb/Interrupt_Controller_tb.sv`, checker `tb/cov/Interrupt_Controller_sva.sv`.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset | low | async | - |
| `wen` | input | 1 | register write: the word at `waddr` takes `wdata` | high | `clk` | - |
| `waddr` | input | 6 | register index of a write (§2, §3.1) | - | `clk` | - |
| `wdata` | input | 32 | write data | - | `clk` | - |
| `ren` | input | 1 | register read access; a read of IAR with `ren` = 1 acknowledges (§3.4) | high | `clk` | - |
| `raddr` | input | 6 | register index of a read | - | `clk` | - |
| `rdata` | output | 32 | the word at `raddr`; combinational | - | comb | - |
| `irq_in` | input | 24 | peripheral interrupt lines, ID = 8 + bit; synchronous to `clk` | high / rising edge | `clk` | - |
| `irq_out` | output | 2 | interrupt request to CPU c (bit c), registered (§3.3) | high | `clk` | 0 |
| `eoi_err` | output | 1 | one-clock pulse: the previous clock wrote an invalid EOIR (§3.5) | high | `clk` | 0 |

### Internal signals used by the verification

The bound checker `tb/cov/Interrupt_Controller_sva.sv` connects these by name (`.*`) and reads
`owner` through the hierarchy; the TB reads none.

| Signal | Width | Meaning |
|---|---|---|
| `dist_en` | 1 | distributor enable (CTRL[0]) |
| `enable` | 32 | per-ID enable |
| `pend` | 32 | per-ID pending latch (without the level lines) |
| `active` | 32 | per-ID active bit |
| `cfg_spi` | 24 | CFG bits 31:8: 1 rising edge, 0 level, for IDs 8..31 |
| `line_q` | 24 | `irq_in` registered once |
| `line_d` | 24 | `line_q` registered once (edge detection) |
| `prio` | 128 | priority of ID i in bits [4i+3:4i] |
| `target` | 32 × `NCPU` | target mask of ID i in bits [`NCPU`·i +: `NCPU`] |
| `owner` | 32 × OW | CPU that acknowledged ID i, OW = max(1, clog2(`NCPU`)) bits per ID |
| `cpu_en` | `NCPU` | CPU interface enables |
| `pmr` | 4 × `NCPU` | priority mask of CPU c in bits [4c+3:4c] |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/Interrupt_Controller.md`](../ip/Interrupt_Controller.md) (source: `scripts/apb/specs/Interrupt_Controller.json`); do not edit by hand.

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

### Programming sequence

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
<!-- /AUTO:registers -->

## 3. Timing

Conventions: every flop is clocked on the rising edge of `clk` and reset asynchronously by `rst_n`
low. A write or read access is the clock in which `wen` / `ren` is high; its effect is visible
from the next clock.

### 3.1 Register port

Indices (`waddr`, `raddr`), whole 32-bit words: 0 CTRL, 1 TYPE (RO: 0x4220 with `NCPU` = 2,
{[15:12] 4 priority bits, [11:8] `NCPU`, [7:0] 32 IDs}), 2 ISENABLE / 3 ICENABLE (write 1s set /
clear enables; both read the enables), 4 ISPEND / 5 ICPEND (write 1s set / clear pending latches;
both read the pending state), 6 ACTIVE (RO), 7 CFG (bits 31:8 RW, bits 7:0 read 1), 8..15 PRIO
(ID 4k+j in byte j of word 8+k, bits [7:4]; bits [3:0] read 0), 16..23 TARGET (ID 4k+j in byte j
of word 16+k, bits [`NCPU`-1:0]), 24 SGIR (WO). CPU c (c < `NCPU`) at 32 + 8c + offset: 0 CCTRL
([0] enable), 1 PMR ([7:4]), 2 IAR (RO), 3 EOIR (WO), 4 RPR (RO), 5 HPPIR (RO). Every other
index reads 0 and ignores writes, including CPU interfaces past `NCPU`. `rdata` is combinational
on `raddr` and the state; only IAR has a read side effect (when `ren` is high).

### 3.2 Pending state

- `line_q <= irq_in`, `line_d <= line_q` every clock.
- Pending of ID i: `pend[i]` OR (i ≥ 8, level and `line_q[i-8]`). This is what ISPEND / ICPEND read.
- `pend` next value: (`pend` AND NOT (ICPEND write data) AND NOT (the acknowledged ID)) OR
  (rising edges `line_q & ~line_d` of edge-configured lines) OR (ISPEND write data) OR (the SGIR
  ID). An edge in the clock of its own acknowledge is therefore kept (pending and active).
- An SGIR write sets the SGI pending and replaces its TARGET byte with SGIR[16 +: `NCPU`].
- ICPEND cannot clear a level line that is still high: the line keeps the ID pending.

### 3.3 Selection and signalling (combinational, per CPU c)

- Candidates: IDs that are enabled, pending, not active and have `target` bit c set.
- The highest-priority candidate (lowest `prio`; on a tie the lowest ID) is HPPIR's value.
- Running priority RPR: the lowest `prio` among active IDs owned by c; 16 (reads 0xFF) when none.
- Signal c = `dist_en` AND CCTRL[0] AND a candidate exists AND its priority < PMR AND its
  priority < the running priority. `irq_out[c]` is this signal registered (one clock later).
- Priority 15 is never signalled (PMR's largest value is 0xF0).

### 3.4 Acknowledge (IAR)

A read of CPU c's IAR (`ren` = 1) returns the selected ID if signal c is true, else 1023. If it
returns an ID: at the next edge that ID becomes active with owner c and its pending latch clears
(a level line still high keeps it pending). `irq_out[c]` follows from the next clock. A 1023 read
changes nothing.

### 3.5 End of interrupt (EOIR)

A write to CPU c's EOIR is valid when `wdata[9:5]` = 0, ID `wdata[4:0]` is active and its owner
is c: the ID becomes inactive at the next edge (a level ID whose line is still high is pending
again at once). Otherwise nothing changes and `eoi_err` is high in the next clock. `wdata[31:10]`
is ignored.

### 3.6 Reset

While `rst_n` is low every register is 0: distributor and CPU interfaces disabled, no ID enabled,
pending or active, all priorities 0, targets 0, PMR 0, CFG level; `irq_out` and `eoi_err` 0.

## 4. Parameters

| Parameter | Default | Legal range | Effect |
|---|---|---|---|
| `NCPU` | 2 | 1..4 (verified at 2) | CPU interfaces; `irq_out` width, TARGET bits, CPU register blocks |

## 5. Errors and corner cases

| Case | Behaviour |
|---|---|
| EOIR of an ID that is not active, owned by the other CPU or ≥ 32 | ignored, `eoi_err` pulse |
| IAR read with nothing signalled (none pending, masked, disabled, or not above the running priority) | 1023, no effect |
| two IDs of equal priority | the lower ID is taken first; the other waits for the EOI (no preemption at equal priority) |
| ID targeted at both CPUs | signalled to both; the first acknowledge takes it, the other CPU's request drops |
| level line high at its EOI | pending again at once, signalled again |
| edge in the clock of its acknowledge | kept: the ID is active and pending |
| ICPEND on a level ID with the line high | the latch clears, the ID stays pending |
| disabling an active ID | stays active until its EOI |
| priority or target change while pending / active | applies at once (selection is combinational) |
| writes to TYPE, ACTIVE, IAR, RPR, HPPIR, reserved indices | ignored |
| reset with active IDs | all state cleared |

## 6. TB check map

Messages are printed by `tb/Interrupt_Controller_tb.sv` as `ERROR @<time>: <message>`; a reference
model of the distributor and both CPU interfaces runs on the same accesses and lines, and every
read, `irq_out` and `eoi_err` are compared with it. Assertions `a_*` are in the bound checker
`tb/cov/Interrupt_Controller_sva.sv`, which recomputes the selection from the core state.

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "irq_out" | `irq_out` equals the model every clock | §3.3 |
| "eoi_err" | `eoi_err` equals the model every clock | §3.5 |
| "read [" | every register read equals the model | §3.1 |
| "level line: no irq_out[0]" | a level line raises `irq_out` of its target | §3.2, §3.3 |
| "irq_out with the only ID active" | an active ID is not signalled again | §3.3 |
| "level line held high: not re-signalled after EOI" | a level line high at the EOI re-pends | §3.5 |
| "level line low: still signalled" | a level ID is not pending once the line falls | §3.2 |
| "edge: no irq_out[1]" | a one-clock pulse on an edge line pends the ID | §3.2 |
| "signalled above the priority mask" | PMR masks priorities not below it | §3.3 |
| "SGI to both CPUs: not on both" | an SGI with both targets is signalled to both | §3.3 |
| "SGI taken by CPU 1 still on CPU 0" | after one CPU acknowledges, the other's request drops | §3.4 |
| "SGI 6 not signalled" | SGIR sets pending and the target | §3.2 |
| "signalled with the distributor disabled" | CTRL = 0 blocks every CPU | §3.3 |
| "signalled with CPU interface 0 disabled" | CCTRL = 0 blocks that CPU | §3.3 |
| "random mix too thin" | the random mix acknowledged, read 1023 and saw EOI errors enough times | §6 |
| a_irq_out | `irq_out` = the checker's signal condition one clock earlier | §3.3 |
| a_iar_value | IAR returns the checker's selected ID or 1023 | §3.4 |
| a_hppir_value | HPPIR returns the highest-priority candidate or 1023 | §3.3 |
| a_rpr_value | RPR returns the running priority or 0xFF | §3.3 |
| a_active_set | only the acknowledged ID becomes active | §3.4 |
| a_active_clr | only a valid EOI deactivates, and exactly its ID | §3.5 |
| a_ack_owner | the acknowledging CPU becomes the owner | §3.4 |
| a_eoi_err | `eoi_err` exactly after an invalid EOIR | §3.5 |
| a_pend_next | the pending latch update rule | §3.2 |
| a_isenable | ISENABLE ORs into the enables | §3.1 |
| a_icenable | ICENABLE clears enables | §3.1 |
| a_enable_hold | enables change only by those writes | §3.1 |
| a_sgir_target | SGIR replaces the SGI's target | §3.2 |
| a_line_pipe | `line_q` / `line_d` pipeline | §3.2 |
| a_level_pending | ISPEND / ICPEND read the latch OR the level lines | §3.2 |
| a_irq_needs_enables | no request while the distributor or the CPU interface was disabled | §3.3 |
| a_reset | reset state | §3.6 |
