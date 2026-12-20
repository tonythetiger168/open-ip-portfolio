# AXI4 crossbar interconnect: 2 managers x 2 subordinates, programmable address map, round-robin arbitration and a built-in decode-error subordinate

Protocol IP `AXI4_Crossbar`, version 1.0. Apache-2.0.

| Item | Value |
|---|---|
| Core | `AXI4_Crossbar_top` (`rtl/AXI4_Crossbar_top.sv`) |
| Register interface | APB4 slave `AXI4_Crossbar_apb`, 32-bit data, 12-bit byte address, zero wait states |
| Clock, reset | PCLK (rising edge), PRESETN (active low, asynchronous) |
| ID register | 0x58430100 (code 0x5843, version 1.0) |
| Registers | 10 words, 0x000 to 0x024 |
| Interrupts | 1 sources into one level-high `irq` |
| Protocol pins | 58 pass-through |

## Overview

AXI4_Crossbar_top v1.0: an NM x NS AXI4 crossbar interconnect with a programmable address map, round-robin arbitration and a built-in decode-error subordinate.

- Subordinate ports s_* (one per manager, port m in bits [m*W +: W]) and
manager ports m_* (one per subordinate, port s in bits [s*W +: W]), one
clock. 32-bit address and data, IDW-bit IDs on the s side; on the m side
the ID is {manager index, ID} (IDW + MW bits), which routes B and R back.
- Address map: an address goes to the lowest subordinate s with
map_en[s] and ((addr ^ map_base[s]) & map_mask[s]) == 0; with no match
to the decode-error subordinate.
- Ordering: a manager may have up to MAXOUT writes (and MAXOUT reads)
outstanding, all to one subordinate at a time: an AW (AR) to another
subordinate waits until the earlier ones have their responses. So
responses of one manager come back in order without reordering logic.
- Per subordinate and channel (AW, AR) a round-robin arbiter: the
granted manager keeps the channel while its AW (AR) is not accepted
(VALID and payload are held as AXI requires). W follows AW: each
subordinate keeps the order of the AWs it accepted in a FIFO and takes
W bursts in that order (no interleaving). W beats may arrive before
their AW: they wait until it is accepted.
- Decode error: an unmapped AW is accepted when the manager has nothing
outstanding; its W burst is taken and dropped and one B with DECERR
returned. An unmapped AR returns arlen + 1 beats with RRESP DECERR,
RDATA 0 and RLAST on the last. dec_err pulses when either is accepted.
- AXI4 subset: no QoS, region, cache, prot, lock or user signals.

Features:

- Two AXI4 subordinate ports (s_*, one per manager) and two AXI4 manager ports (m_*, one per subordinate), 32-bit address and data, 4-bit IDs widened to {manager, ID} on the m side to route B and R back.
- Address map in registers: an address goes to the lowest subordinate s with MAP_EN[s] and ((addr ^ MAP_BASE s) & MAP_MASK s) == 0; with no match to the built-in decode-error subordinate (B / R with DECERR, interrupt DECERR).
- Per subordinate and channel a round-robin arbiter that keeps the grant while the AW / AR is stalled; W bursts follow the AW order per subordinate, and W may arrive before its AW.
- Up to MAXOUT (4) writes and 4 reads outstanding per manager, all to one subordinate at a time, so each manager gets its responses in order without a reorder buffer.

All s_* and m_* AXI4 channels pass through as wrapper pins and run on PCLK.
Reset map: addresses 0x0000_0000-0x7FFF_FFFF go to m port 0 and 0x8000_0000-0xFFFF_FFFF to m port 1.
Change the map only while the crossbar is idle: an outstanding burst is routed by the map at its AW / AR, but a later AW / AR of the same manager to another subordinate waits for the first one's responses.
AXI4 subset: no QoS, region, cache, prot, lock or user signals; no exclusive-access monitor (EXOKAY from a subordinate is passed through).

## Files

| File | Content |
|---|---|
| `rtl/AXI4_Crossbar_top.sv` | protocol core |
| `rtl/AXI4_Crossbar_apb.sv` | APB4 register wrapper (generated) |
| `tb/AXI4_Crossbar_tb.sv` | core testbench |
| `tb/AXI4_Crossbar_apb_tb.sv`, `tb/apb/AXI4_Crossbar_apb_func.svh` | wrapper testbench (generated part + IP-specific part) |
| `tb/cov/AXI4_Crossbar_sva.sv`, `tb/cov/AXI4_Crossbar_apb_sva.sv` | coverage checkers (core, wrapper) |
| `scripts/apb/specs/AXI4_Crossbar.json` | register spec the wrapper, TB, checker and this page are generated from |

How to run the tests and the coverage flow: see [Running and verifying](#running-and-verifying).

## Parameters

`AXI4_Crossbar_apb` has the core's parameters and passes them to `AXI4_Crossbar_top` unchanged.

| Parameter | Type | Default |
|---|---|---|
| `NM` | int | `2` |
| `NS` | int | `2` |
| `IDW` | int | `4` |
| `MAXOUT` | int | `4` |
| `MW` | int | `(NM > 1) ? $clog2(NM) : 1` |
| `SW` | int | `$clog2(NS + 1)` |
| `OW` | int | `IDW + MW` |

## Wrapper pins

Pins of `AXI4_Crossbar_apb`. Widths of the pass-through pins are at the default parameters.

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
| `s_awid` | input | 8 | protocol pin, core port `s_awid` |
| `s_awaddr` | input | 64 | protocol pin, core port `s_awaddr` |
| `s_awlen` | input | 16 | protocol pin, core port `s_awlen` |
| `s_awsize` | input | 6 | protocol pin, core port `s_awsize` |
| `s_awburst` | input | 4 | protocol pin, core port `s_awburst` |
| `s_awvalid` | input | 2 | protocol pin, core port `s_awvalid` |
| `s_awready` | output | 2 | protocol pin, core port `s_awready` |
| `s_wdata` | input | 64 | protocol pin, core port `s_wdata` |
| `s_wstrb` | input | 8 | protocol pin, core port `s_wstrb` |
| `s_wlast` | input | 2 | protocol pin, core port `s_wlast` |
| `s_wvalid` | input | 2 | protocol pin, core port `s_wvalid` |
| `s_wready` | output | 2 | protocol pin, core port `s_wready` |
| `s_bid` | output | 8 | protocol pin, core port `s_bid` |
| `s_bresp` | output | 4 | protocol pin, core port `s_bresp` |
| `s_bvalid` | output | 2 | protocol pin, core port `s_bvalid` |
| `s_bready` | input | 2 | protocol pin, core port `s_bready` |
| `s_arid` | input | 8 | protocol pin, core port `s_arid` |
| `s_araddr` | input | 64 | protocol pin, core port `s_araddr` |
| `s_arlen` | input | 16 | protocol pin, core port `s_arlen` |
| `s_arsize` | input | 6 | protocol pin, core port `s_arsize` |
| `s_arburst` | input | 4 | protocol pin, core port `s_arburst` |
| `s_arvalid` | input | 2 | protocol pin, core port `s_arvalid` |
| `s_arready` | output | 2 | protocol pin, core port `s_arready` |
| `s_rid` | output | 8 | protocol pin, core port `s_rid` |
| `s_rdata` | output | 64 | protocol pin, core port `s_rdata` |
| `s_rresp` | output | 4 | protocol pin, core port `s_rresp` |
| `s_rlast` | output | 2 | protocol pin, core port `s_rlast` |
| `s_rvalid` | output | 2 | protocol pin, core port `s_rvalid` |
| `s_rready` | input | 2 | protocol pin, core port `s_rready` |
| `m_awid` | output | 10 | protocol pin, core port `m_awid` |
| `m_awaddr` | output | 64 | protocol pin, core port `m_awaddr` |
| `m_awlen` | output | 16 | protocol pin, core port `m_awlen` |
| `m_awsize` | output | 6 | protocol pin, core port `m_awsize` |
| `m_awburst` | output | 4 | protocol pin, core port `m_awburst` |
| `m_awvalid` | output | 2 | protocol pin, core port `m_awvalid` |
| `m_awready` | input | 2 | protocol pin, core port `m_awready` |
| `m_wdata` | output | 64 | protocol pin, core port `m_wdata` |
| `m_wstrb` | output | 8 | protocol pin, core port `m_wstrb` |
| `m_wlast` | output | 2 | protocol pin, core port `m_wlast` |
| `m_wvalid` | output | 2 | protocol pin, core port `m_wvalid` |
| `m_wready` | input | 2 | protocol pin, core port `m_wready` |
| `m_bid` | input | 10 | protocol pin, core port `m_bid` |
| `m_bresp` | input | 4 | protocol pin, core port `m_bresp` |
| `m_bvalid` | input | 2 | protocol pin, core port `m_bvalid` |
| `m_bready` | output | 2 | protocol pin, core port `m_bready` |
| `m_arid` | output | 10 | protocol pin, core port `m_arid` |
| `m_araddr` | output | 64 | protocol pin, core port `m_araddr` |
| `m_arlen` | output | 16 | protocol pin, core port `m_arlen` |
| `m_arsize` | output | 6 | protocol pin, core port `m_arsize` |
| `m_arburst` | output | 4 | protocol pin, core port `m_arburst` |
| `m_arvalid` | output | 2 | protocol pin, core port `m_arvalid` |
| `m_arready` | input | 2 | protocol pin, core port `m_arready` |
| `m_rid` | input | 10 | protocol pin, core port `m_rid` |
| `m_rdata` | input | 64 | protocol pin, core port `m_rdata` |
| `m_rresp` | input | 4 | protocol pin, core port `m_rresp` |
| `m_rlast` | input | 2 | protocol pin, core port `m_rlast` |
| `m_rvalid` | input | 2 | protocol pin, core port `m_rvalid` |
| `m_rready` | output | 2 | protocol pin, core port `m_rready` |

## Core ports

| Port | Dir | Width | In the APB wrapper |
|---|---|---|---|
| `clk` | input | 1 | PCLK |
| `rst_n` | input | 1 | PRESETN |
| `map_base` | input | 64 | MAP_BASE0[31:0], MAP_BASE1[31:0] |
| `map_mask` | input | 64 | MAP_MASK0[31:0], MAP_MASK1[31:0] |
| `map_en` | input | 2 | MAP_EN[1:0] |
| `s_awid` | input | 8 | pin (pass-through) |
| `s_awaddr` | input | 64 | pin (pass-through) |
| `s_awlen` | input | 16 | pin (pass-through) |
| `s_awsize` | input | 6 | pin (pass-through) |
| `s_awburst` | input | 4 | pin (pass-through) |
| `s_awvalid` | input | 2 | pin (pass-through) |
| `s_awready` | output | 2 | pin (pass-through) |
| `s_wdata` | input | 64 | pin (pass-through) |
| `s_wstrb` | input | 8 | pin (pass-through) |
| `s_wlast` | input | 2 | pin (pass-through) |
| `s_wvalid` | input | 2 | pin (pass-through) |
| `s_wready` | output | 2 | pin (pass-through) |
| `s_bid` | output | 8 | pin (pass-through) |
| `s_bresp` | output | 4 | pin (pass-through) |
| `s_bvalid` | output | 2 | pin (pass-through) |
| `s_bready` | input | 2 | pin (pass-through) |
| `s_arid` | input | 8 | pin (pass-through) |
| `s_araddr` | input | 64 | pin (pass-through) |
| `s_arlen` | input | 16 | pin (pass-through) |
| `s_arsize` | input | 6 | pin (pass-through) |
| `s_arburst` | input | 4 | pin (pass-through) |
| `s_arvalid` | input | 2 | pin (pass-through) |
| `s_arready` | output | 2 | pin (pass-through) |
| `s_rid` | output | 8 | pin (pass-through) |
| `s_rdata` | output | 64 | pin (pass-through) |
| `s_rresp` | output | 4 | pin (pass-through) |
| `s_rlast` | output | 2 | pin (pass-through) |
| `s_rvalid` | output | 2 | pin (pass-through) |
| `s_rready` | input | 2 | pin (pass-through) |
| `m_awid` | output | 10 | pin (pass-through) |
| `m_awaddr` | output | 64 | pin (pass-through) |
| `m_awlen` | output | 16 | pin (pass-through) |
| `m_awsize` | output | 6 | pin (pass-through) |
| `m_awburst` | output | 4 | pin (pass-through) |
| `m_awvalid` | output | 2 | pin (pass-through) |
| `m_awready` | input | 2 | pin (pass-through) |
| `m_wdata` | output | 64 | pin (pass-through) |
| `m_wstrb` | output | 8 | pin (pass-through) |
| `m_wlast` | output | 2 | pin (pass-through) |
| `m_wvalid` | output | 2 | pin (pass-through) |
| `m_wready` | input | 2 | pin (pass-through) |
| `m_bid` | input | 10 | pin (pass-through) |
| `m_bresp` | input | 4 | pin (pass-through) |
| `m_bvalid` | input | 2 | pin (pass-through) |
| `m_bready` | output | 2 | pin (pass-through) |
| `m_arid` | output | 10 | pin (pass-through) |
| `m_araddr` | output | 64 | pin (pass-through) |
| `m_arlen` | output | 16 | pin (pass-through) |
| `m_arsize` | output | 6 | pin (pass-through) |
| `m_arburst` | output | 4 | pin (pass-through) |
| `m_arvalid` | output | 2 | pin (pass-through) |
| `m_arready` | input | 2 | pin (pass-through) |
| `m_rid` | input | 10 | pin (pass-through) |
| `m_rdata` | input | 64 | pin (pass-through) |
| `m_rresp` | input | 4 | pin (pass-through) |
| `m_rlast` | input | 2 | pin (pass-through) |
| `m_rvalid` | input | 2 | pin (pass-through) |
| `m_rready` | output | 2 | pin (pass-through) |
| `dec_err` | output | 1 | IRQ_STATUS.DECERR |

## APB wrapper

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

## Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x58430100.
2. Write 0x1 to IRQ_STATUS (0x004) to clear any stale bits.
3. Configure the core: write MAP_BASE0 (0x014), MAP_BASE1 (0x018), MAP_MASK0 (0x01C), MAP_MASK1 (0x020), MAP_EN (0x024). Reset values are in the register map; PSTRB selects the bytes written.
4. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x1 enables all).
5. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Write MAP_BASE0/1, MAP_MASK0/1 and MAP_EN while no transfer is in flight.
2. Set IRQ_ENABLE.DECERR to get an interrupt for accesses that hit no region.

## Running and verifying

All commands run from the repository root. Icarus Verilog 12 and Yosys 0.33 are enough for steps 1 to 3; step 4 also needs Verilator 5.052 and pyslang (see [README, Setup](../../README.md#setup)).

| Step | Command | Pass when | Output |
|---|---|---|---|
| 1. Core test | `make -f Makefile.AXI4_Crossbar sim` | a `TEST PASSED` line, no `ERROR` | console |
| 2. Core synthesis | `make -f Makefile.AXI4_Crossbar syn` | Yosys ends without `ERROR`; `stat` prints the cell count | `work/AXI4_Crossbar_top.json` |
| 3. APB wrapper test + synthesis | `make -f Makefile.AXI4_Crossbar apb` | `TEST PASSED: AXI4_Crossbar_apb`, then Yosys without `ERROR` | console, `work/AXI4_Crossbar_apb.json` |
| 4. Coverage (core, wrapper) | `bash scripts/cov/run_cov.sh AXI4_Crossbar`<br>`bash scripts/cov/run_cov.sh AXI4_Crossbar_apb` | `RESULT: CLOSED` (all five metrics 100%) | `work/cov/AXI4_Crossbar/score.json`, `work/cov/AXI4_Crossbar_apb/score.json` |

Expected end of a step 4 run:

```
===== AXI4_Crossbar =====
TEST: PASSED   SVA_FAILURES: 0
LINE ... TOGGLE ... FSM ... SVA ... FUNCTIONAL  (each n/n, 100.0%)
RESULT: CLOSED
```

**Core test** (`tb/AXI4_Crossbar_tb.sv`): drives `AXI4_Crossbar_top` through its own ports against a protocol peer or model and checks every result itself; any mismatch prints `ERROR`, and `TEST PASSED` is printed only when there were none.

**APB wrapper test** (`tb/AXI4_Crossbar_apb_tb.sv`), in this order:

1. Reset values of every register, ID included.
2. Writes to read-only registers are ignored.
3. Each RW register: all ones, all zeros, then 16 random writes with every PSTRB byte-lane pattern, read back each time.
4. Unmapped and misaligned addresses, reads and writes: PSLVERR, read data 0, no side effect on other registers.
5. Back-to-back transfers with no idle cycle.
6. IP traffic through the registers only (`tb/apb/AXI4_Crossbar_apb_func.svh`): the programming sequence above, every interrupt bit set, enabled and cleared (100% wrapper toggle coverage confirms each bit moved).
7. PRESETN asserted mid-run: `irq` and PRDATA go to 0, registers return to reset values.

**Checkers** (`tb/cov/AXI4_Crossbar_sva.sv`, `tb/cov/AXI4_Crossbar_apb_sva.sv`): SVA protocol and APB assertions plus covergroups, bound in by the coverage flow. An assertion failure prints `SVA_FAIL` and fails the run even when the test itself passed.

Whole portfolio: `bash scripts/ci_regression.sh` runs steps 1 to 3 for every IP (what CI runs), and `bash scripts/cov/run_all.sh 4` runs step 4 for every IP.

## Verification

Five-metric coverage with Verilator 5.052 (`scripts/cov/run_cov.sh`); see [COVERAGE_CLOSURE.md](../COVERAGE_CLOSURE.md) for the flow. Line and toggle count only the named RTL file.

| Scope | Test | Line | Toggle | FSM | SVA | Functional |
|---|---|---|---|---|---|---|
| core `rtl/AXI4_Crossbar_top.sv` | pass | 85/85 | 2046/2046 | n/a | 21/21 | 32/32 |
| wrapper `rtl/AXI4_Crossbar_apb.sv` | pass | 34/34 | 2458/2458 | n/a | 12/12 | 33/33 |

Core TB (tb/AXI4_Crossbar_tb.sv): two managers with independent AW / W / AR processes and random gaps and ready, two memory subordinates with random latency and every RESP value, scoreboards per manager for B and R data, checks that every crossbar-driven channel holds VALID and payload while stalled; fixed, overlapping, disabled and random maps, unmapped accesses, bursts up to 256 beats, W before AW, and reset in flight.
Checker tb/cov/AXI4_Crossbar_sva.sv: its own address decode and per-manager outstanding counts check routing, the one-target rule, MAXOUT, W order per subordinate, ID routing of B / R and the decode-error responses; coverage of arbitration, map hits, burst lengths, W-before-AW and decode errors.
