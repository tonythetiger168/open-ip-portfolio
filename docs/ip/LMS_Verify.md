# Post-quantum hash-based signature verifier: LMS and HSS (RFC 8554, NIST SP 800-208) with SHA-256 and SHA-256/192, all LMS heights and LM-OTS widths, HSS up to 8 levels, streaming without a signature buffer

Protocol IP `LMS_Verify`, version 1.0. Apache-2.0.

| Item | Value |
|---|---|
| Core | `LMS_Verify_top` (`rtl/LMS_Verify_top.sv`) |
| Register interface | APB4 slave `LMS_Verify_apb`, 32-bit data, 12-bit byte address, zero wait states |
| Clock, reset | PCLK (rising edge), PRESETN (active low, asynchronous) |
| ID register | 0x4C4D0100 (code 0x4C4D, version 1.0) |
| Registers | 25 words, 0x000 to 0x060 |
| Interrupts | 5 sources into one level-high `irq` |
| Data streams | SIG (to the core), MSG (to the core) |
| Protocol pins | none (register access only) |

## Overview

LMS_Verify_top v1.0: post-quantum hash-based signature verifier, LMS and HSS (RFC 8554, NIST SP 800-208) with the SHA-256 parameter sets: SHA-256 (n = 32) and SHA-256/192 (n = 24), LMS heights 5 .. 25, LM-OTS Winternitz widths 1, 2, 4 and 8, HSS with 1 .. 8 levels. The signature scheme that CNSA 2.0 requires for firmware and software signing.

- Public key (sampled at start): pk_L levels (1..8), the top-level LMS
type pk_lms, LM-OTS type pk_ots, identifier pk_I and root pk_T (n
bytes, byte 0 in bits 255:248; for n = 24 bits 63:0 are ignored).
Accepted types: LMS 0x05..0x0E, LM-OTS 0x01..0x08, with the same n.
- Signature stream s_* (32-bit words, byte 0 of a field in bits 31:24:
the big-endian order of RFC 8554), with valid / ready. The HSS
signature is sent with each level reordered so that the signed message
follows C (the verifier then needs no signature buffer):
Nspk, then for each level l = 0 .. L-1:
q, LM-OTS type, C, [l < L-1: the public key of level l+1 =
LMS type, LM-OTS type, I, T], y[0 .. p-1], LMS type, path[0 .. h-1]
(scripts/lms/lms_model.py to_stream). Each level may use other types
than the one above it (they come from the signed public key).
- Message port m_* (the message signed by the last level): 32-bit words,
byte 0 in bits 31:24; m_last marks the last word and m_nb (0..4) its
valid bytes (0 only for an empty message; values above 4 count as 4).
Up to 2^MLW - 55 bytes; longer messages wrap the hash length and fail.
- done pulses at the end with ok (the signature is valid) and err_code:
0 valid, 1 bad public key (pk_L or types), 2 Nspk != L - 1,
3 LM-OTS type of a signature differs from its key, 4 LMS type differs,
5 leaf index q >= 2^h, 6 a signed public key has bad types,
7 the computed root differs (forged or corrupted signature / message).
A check stops the verification at the first bad field. err_lvl is the
level that failed. While idle both streams are taken and dropped, so a
word left over from a rejected signature never reaches the next one.
- start is taken when idle; clr aborts from any state and clears every
register (the stream words not yet taken are left to the host).
- One SHA-256 compression unit, one round per clock (65 clocks a block),
shared by the Winternitz chains (one block each, built in one clock)
and a byte-serial streaming hash (Q, the OTS public key Kc and the
tree nodes), which fills its next block while the unit runs.
Chains dominate: about p * (2^w - 1) / 2 blocks per level, e.g.
SHA-256 n = 32, w = 8: ~ 34 * 127.5 * 65 = 282 k clocks; w = 4: 33 k.

Features:

- LMS and HSS signature verification (RFC 8554, NIST SP 800-208): the hash-based signatures that CNSA 2.0 requires for firmware and software signing; their security rests only on SHA-256, so a quantum computer does not break them.
- All SP 800-208 SHA-256 parameter sets: SHA-256 (n = 32) and SHA-256/192 (n = 24), LMS heights 5, 10, 15, 20 and 25, LM-OTS Winternitz widths 1, 2, 4 and 8; HSS with 1 to 8 levels, each level with its own types (taken from the signed public key).
- Streaming: the signature and the message go through once and nothing is buffered, so a 1 .. 2^24 byte message and any signature size fit in about 4.4 k flip-flops.
- One SHA-256 unit at one round per clock, shared between the Winternitz chains (each a single block built in one clock) and a byte-serial hash for the message, the OTS public key and the tree nodes, which fills its next block while the unit runs.
- Fails closed at the first bad field with an error code and the level: wrong types, leaf index out of range, bad signed public key, root mismatch.

Stream order: RFC 8554 puts the signed message after the signature; this core needs it right after C. scripts/lms/lms_model.py to_stream reorders a standard HSS signature (Nspk, then per level q, LM-OTS type, C, the next level's public key for every level but the last, y[0..p-1], LMS type, path[0..h-1]); the last level's message goes to MSG.
Verification time is dominated by the Winternitz chains: about p * (2^w - 1) / 2 SHA-256 blocks of 65 clocks per level, e.g. 282 k clocks for SHA-256 w = 8 and 33 k for w = 4; the message costs about one clock per byte.
Verification uses only public data, so it needs no side-channel protection. Signing (stateful: a one-time key must never be reused) belongs in an HSM or the signing server, not in this IP.
Not implemented: the SHAKE256 parameter sets of SP 800-208 and XMSS / XMSS^MT.

## Files

| File | Content |
|---|---|
| `rtl/LMS_Verify_top.sv` | protocol core |
| `rtl/LMS_Verify_apb.sv` | APB4 register wrapper (generated) |
| `tb/LMS_Verify_tb.sv` | core testbench |
| `tb/LMS_Verify_apb_tb.sv`, `tb/apb/LMS_Verify_apb_func.svh` | wrapper testbench (generated part + IP-specific part) |
| `tb/cov/LMS_Verify_sva.sv`, `tb/cov/LMS_Verify_apb_sva.sv` | coverage checkers (core, wrapper) |
| `scripts/apb/specs/LMS_Verify.json` | register spec the wrapper, TB, checker and this page are generated from |

How to run the tests and the coverage flow: see [Running and verifying](#running-and-verifying).

## Parameters

`LMS_Verify_apb` has the core's parameters and passes them to `LMS_Verify_top` unchanged.

| Parameter | Type | Default |
|---|---|---|
| `MLW` | int | `24` |

## Wrapper pins

Pins of `LMS_Verify_apb`. Widths of the pass-through pins are at the default parameters.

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

## Core ports

| Port | Dir | Width | In the APB wrapper |
|---|---|---|---|
| `clk` | input | 1 | PCLK |
| `rst_n` | input | 1 | PRESETN |
| `start` | input | 1 | CMD[0:0] |
| `clr` | input | 1 | CMD[1:1] |
| `pk_L` | input | 4 | PK_LEVELS[3:0] |
| `pk_lms` | input | 32 | PK_LMS[31:0] |
| `pk_ots` | input | 32 | PK_OTS[31:0] |
| `pk_I` | input | 128 | PK_I0[31:0], PK_I1[31:0], PK_I2[31:0], PK_I3[31:0] |
| `pk_T` | input | 256 | PK_T0[31:0], PK_T1[31:0], PK_T2[31:0], PK_T3[31:0], PK_T4[31:0], PK_T5[31:0], PK_T6[31:0], PK_T7[31:0] |
| `s_valid` | input | 1 | SIG commit / FLAGS |
| `s_data` | input | 32 | SIG[31:0] |
| `s_ready` | output | 1 | SIG handshake |
| `m_valid` | input | 1 | MSG commit / FLAGS |
| `m_data` | input | 32 | MSG0[31:0] |
| `m_last` | input | 1 | MSG1[3:3] |
| `m_nb` | input | 3 | MSG1[2:0] |
| `m_ready` | output | 1 | MSG handshake |
| `busy` | output | 1 | STATUS[0:0] |
| `done` | output | 1 | IRQ_STATUS.DONE |
| `ok` | output | 1 | STATUS[1:1] |
| `err_code` | output | 3 | STATUS[4:2] |
| `err_lvl` | output | 3 | STATUS[7:5] |

## APB wrapper

`LMS_Verify_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x4C4D0100 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | PK_LEVELS | RW | 0x00000001 | HSS public key: number of levels |
| 0x018 | PK_LMS | RW | 0x00000005 | HSS public key: LMS type of the top tree |
| 0x01C | PK_OTS | RW | 0x00000004 | HSS public key: LM-OTS type of the top tree |
| 0x020 | PK_I0 | RW | 0x00000000 | HSS public key: tree identifier I (16 bytes); PK_I3 holds bytes 0..3 (byte 0 in bits 31:24), PK_I0 bytes 12..15 |
| 0x024 | PK_I1 | RW | 0x00000000 | HSS public key: tree identifier I (16 bytes); PK_I3 holds bytes 0..3 (byte 0 in bits 31:24), PK_I0 bytes 12..15 |
| 0x028 | PK_I2 | RW | 0x00000000 | HSS public key: tree identifier I (16 bytes); PK_I3 holds bytes 0..3 (byte 0 in bits 31:24), PK_I0 bytes 12..15 |
| 0x02C | PK_I3 | RW | 0x00000000 | HSS public key: tree identifier I (16 bytes); PK_I3 holds bytes 0..3 (byte 0 in bits 31:24), PK_I0 bytes 12..15 |
| 0x030 | PK_T0 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x034 | PK_T1 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x038 | PK_T2 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x03C | PK_T3 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x040 | PK_T4 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x044 | PK_T5 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x048 | PK_T6 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x04C | PK_T7 | RW | 0x00000000 | HSS public key: root T[1]; PK_T7 holds bytes 0..3 (byte 0 in bits 31:24); for n = 24 PK_T1 and PK_T0 are ignored |
| 0x050 | CMD | WO (pulse) | 0x00000000 | Commands (write 1) |
| 0x054 | SIG | RW | 0x00000000 | Signature word (byte 0 of a field in bits 31:24), in the reordered stream format: Nspk, then per level q, LM-OTS type, C, [next public key], y[], LMS type, path[] |
| 0x058 | MSG0 | RW | 0x00000000 | Message word: MSG0 = 4 bytes (byte 0 in bits 31:24), then MSG1 = {last, nb}, which commits it |
| 0x05C | MSG1 | RW | 0x00000000 | Message word: MSG0 = 4 bytes (byte 0 in bits 31:24), then MSG1 = {last, nb}, which commits it |
| 0x060 | STATUS | RO | core | Result of the last verification |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x064 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x4C4D | IP code |
| ID | 15:8 | MAJOR | RO | 0x01 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 4:0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 4:0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| FLAGS | 1:0 | one bit per stream flag | RO | 0x0 | see FLAGS |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| PK_LEVELS | 3:0 | `pk_L` | RW | 0x1 | L, 1..8 (1 is a plain LMS key in HSS form) |
| PK_LMS | 31:0 | `pk_lms` | RW | 0x5 | 0x05..0x09 SHA-256 n = 32, h = 5..25; 0x0A..0x0E SHA-256/192 n = 24, h = 5..25 |
| PK_OTS | 31:0 | `pk_ots` | RW | 0x4 | 0x01..0x04 SHA-256 n = 32, w = 1, 2, 4, 8; 0x05..0x08 SHA-256/192 n = 24 |
| PK_I0 | 31:0 | `pk_I[31:0]` | RW | 0x0 | identifier I |
| PK_I1 | 31:0 | `pk_I[63:32]` | RW | 0x0 | identifier I |
| PK_I2 | 31:0 | `pk_I[95:64]` | RW | 0x0 | identifier I |
| PK_I3 | 31:0 | `pk_I[127:96]` | RW | 0x0 | identifier I |
| PK_T0 | 31:0 | `pk_T[31:0]` | RW | 0x0 | root |
| PK_T1 | 31:0 | `pk_T[63:32]` | RW | 0x0 | root |
| PK_T2 | 31:0 | `pk_T[95:64]` | RW | 0x0 | root |
| PK_T3 | 31:0 | `pk_T[127:96]` | RW | 0x0 | root |
| PK_T4 | 31:0 | `pk_T[159:128]` | RW | 0x0 | root |
| PK_T5 | 31:0 | `pk_T[191:160]` | RW | 0x0 | root |
| PK_T6 | 31:0 | `pk_T[223:192]` | RW | 0x0 | root |
| PK_T7 | 31:0 | `pk_T[255:224]` | RW | 0x0 | root |
| CMD | 0 | `start` | WO (pulse) | 0x0 | start a verification with the PK_* registers (taken when idle) |
| CMD | 1 | `clr` | WO (pulse) | 0x0 | abort and clear every register of the core |
| SIG | 31:0 | `s_data` | RW | 0x0 | Signature word (byte 0 of a field in bits 31:24), in the reordered stream format: Nspk, then per level q, LM-OTS type, C, [next public key], y[], LMS type, path[] |
| MSG0 | 31:0 | `m_data` | RW | 0x0 | message bytes, byte 0 in bits 31:24 |
| MSG1 | 2:0 | `m_nb` | RW | 0x0 | valid bytes of the last word, 0..4 (0 only for an empty message) |
| MSG1 | 3 | `m_last` | RW | 0x0 | last word of the message |
| STATUS | 0 | `busy` | RO | core | a verification is running |
| STATUS | 1 | `ok` | RO | core | the last verification accepted the signature |
| STATUS | 4:2 | `err_code` | RO | core | 0 valid, 1 bad public key, 2 Nspk != L - 1, 3 LM-OTS type differs, 4 LMS type differs, 5 q >= 2^h, 6 bad signed public key, 7 root mismatch |
| STATUS | 7:5 | `err_lvl` | RO | core | HSS level that failed (or the last level when valid) |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | DONE | a verification ended (STATUS.ok and err_code hold the result) |
| 1 | SIG_DONE | SIG beat accepted by the core |
| 2 | SIG_OVF | write to SIG while full (dropped) |
| 3 | MSG_DONE | MSG beat accepted by the core |
| 4 | MSG_OVF | write to MSG while full (dropped) |

### FLAGS

| Bit | Name | Meaning |
|---|---|---|
| 0 | SIG_FULL | SIG holds a beat the core has not taken |
| 1 | MSG_FULL | MSG holds a beat the core has not taken |

### Streams

* **SIG** feeds `s_data`/`s_valid`. Writing SIG commits the beat: FLAGS.SIG_FULL is set and `s_valid` stays high until the core's `s_ready`; then SIG_DONE is set. A write while full is dropped and sets SIG_OVF.
* **MSG** feeds `m_data`, `m_nb`, `m_last`/`m_valid`. Writing MSG1 commits the beat: FLAGS.MSG_FULL is set and `m_valid` stays high until the core's `m_ready`; then MSG_DONE is set. A write while full is dropped and sets MSG_OVF.

## Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x4C4D0100.
2. Write 0x1F to IRQ_STATUS (0x004) to clear any stale bits.
3. Configure the core: write PK_LEVELS (0x014), PK_LMS (0x018), PK_OTS (0x01C), PK_I0 (0x020), PK_I1 (0x024), PK_I2 (0x028), PK_I3 (0x02C), PK_T0 (0x030), PK_T1 (0x034), PK_T2 (0x038), PK_T3 (0x03C), PK_T4 (0x040), PK_T5 (0x044), PK_T6 (0x048), PK_T7 (0x04C). Reset values are in the register map; PSTRB selects the bytes written.
4. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x1F enables all).
5. To issue a command, write 1 to `start` (CMD bit 0), `clr` (CMD bit 1) at 0x050; the core sees a one-clock pulse, and the register reads 0.
6. To send on SIG: wait until FLAGS.SIG_FULL (bit 0) is 0, or for IRQ SIG_DONE, then write SIG (0x054). The last write commits the beat. SIG_OVF means a write came while the register was full and was dropped.
7. To send on MSG: wait until FLAGS.MSG_FULL (bit 1) is 0, or for IRQ MSG_DONE, then write MSG0 (0x058) then MSG1 (0x05C). The last write commits the beat. MSG_OVF means a write came while the register was full and was dropped.
8. Read STATUS (0x060) for the core's live `busy`, `ok`, `err_code`, `err_lvl`; it needs no clearing.
9. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.

IP-specific use:

1. Write PK_LEVELS, PK_LMS, PK_OTS, PK_I0..3 and PK_T0..7 (e.g. from OTP), then CMD.start = 1.
2. Write the signature stream to SIG (wait for FLAGS.SIG_FULL = 0 before each word) and the message to MSG (MSG0 then MSG1 = nb | last << 3; wait for FLAGS.MSG_FULL = 0). The core asks for MSG after C of the last level.
3. Wait for IRQ_STATUS.DONE; STATUS.ok = 1 is a valid signature, otherwise err_code and err_lvl say what failed. After a failure the core takes no more words: CMD.clr empties nothing in the wrapper, so stop writing.

## Running and verifying

All commands run from the repository root. Icarus Verilog 12 and Yosys 0.33 are enough for steps 1 to 3; step 4 also needs Verilator 5.052 and pyslang (see [README, Setup](../../README.md#setup)).

| Step | Command | Pass when | Output |
|---|---|---|---|
| 1. Core test | `make -f Makefile.LMS_Verify sim` | a `TEST PASSED` line, no `ERROR` | console |
| 2. Core synthesis | `make -f Makefile.LMS_Verify syn` | Yosys ends without `ERROR`; `stat` prints the cell count | `work/LMS_Verify_top.json` |
| 3. APB wrapper test + synthesis | `make -f Makefile.LMS_Verify apb` | `TEST PASSED: LMS_Verify_apb`, then Yosys without `ERROR` | console, `work/LMS_Verify_apb.json` |
| 4. Coverage (core, wrapper) | `bash scripts/cov/run_cov.sh LMS_Verify`<br>`bash scripts/cov/run_cov.sh LMS_Verify_apb` | `RESULT: CLOSED` (all five metrics 100%) | `work/cov/LMS_Verify/score.json`, `work/cov/LMS_Verify_apb/score.json` |

Expected end of a step 4 run:

```
===== LMS_Verify =====
TEST: PASSED   SVA_FAILURES: 0
LINE ... TOGGLE ... FSM ... SVA ... FUNCTIONAL  (each n/n, 100.0%)
RESULT: CLOSED
```

**Core test** (`tb/LMS_Verify_tb.sv`): drives `LMS_Verify_top` through its own ports against a protocol peer or model and checks every result itself; any mismatch prints `ERROR`, and `TEST PASSED` is printed only when there were none.

**APB wrapper test** (`tb/LMS_Verify_apb_tb.sv`), in this order:

1. Reset values of every register, ID included.
2. Writes to read-only registers are ignored.
3. Each RW register: all ones, all zeros, then 16 random writes with every PSTRB byte-lane pattern, read back each time.
4. Unmapped and misaligned addresses, reads and writes: PSLVERR, read data 0, no side effect on other registers.
5. Back-to-back transfers with no idle cycle.
6. IP traffic through the registers only (`tb/apb/LMS_Verify_apb_func.svh`): the programming sequence above, every interrupt bit set, enabled and cleared, stream FULL/AVAIL/OVF cases (100% wrapper toggle coverage confirms each bit moved).
7. PRESETN asserted mid-run: `irq` and PRDATA go to 0, registers return to reset values.

**Checkers** (`tb/cov/LMS_Verify_sva.sv`, `tb/cov/LMS_Verify_apb_sva.sv`): SVA protocol and APB assertions plus covergroups, bound in by the coverage flow. An assertion failure prints `SVA_FAIL` and fails the run even when the test itself passed.

Whole portfolio: `bash scripts/ci_regression.sh` runs steps 1 to 3 for every IP (what CI runs), and `bash scripts/cov/run_all.sh 4` runs step 4 for every IP.

## Verification

Five-metric coverage with Verilator 5.052 (`scripts/cov/run_cov.sh`); see [COVERAGE_CLOSURE.md](../COVERAGE_CLOSURE.md) for the flow. Line and toggle count only the named RTL file.

| Scope | Test | Line | Toggle | FSM | SVA | Functional |
|---|---|---|---|---|---|---|
| core `rtl/LMS_Verify_top.sv` | pass | 203/203 (+1 excl.) | 11246/11246 (+20 excl.) | 47/47 | 10/10 | 49/49 |
| wrapper `rtl/LMS_Verify_apb.sv` | pass | 83/83 | 2576/2576 | n/a | 30/30 | 87/87 |

Core: tb/LMS_Verify_tb.sv runs every record of tb/LMS_Verify_vec.hex from scripts/lms/gen_vec.py: the two RFC 8554 test cases, real HSS signatures from pyhsslms, synthetic valid signatures for all 10 LMS and 8 LM-OTS types, message lengths 0..200, leaf indexes 0 and 2^h - 1, HSS with 3 and 8 levels and mixed n, and a rejection for every error code and every corrupted field, with random gaps on both streams; then clr in every phase and a reset mid-run.
The Python model scripts/lms/lms_model.py is written from RFC 8554 and agrees with pyhsslms on real and corrupted signatures (scripts/lms/check_pyhsslms.py).
