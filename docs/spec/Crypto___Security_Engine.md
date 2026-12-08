<!-- SPDX-License-Identifier: Apache-2.0 -->
# Crypto___Security_Engine: design specification

A SHA-256, SHA-384 and SHA-512 (FIPS 180-4) engine with HMAC (RFC 2104 / FIPS 198-1), for
messages of up to one block. SHA-384 and SHA-512 are the CNSA 2.0 hash functions. Not
implemented: messages longer than one block (64 bytes for SHA-256, 128 bytes for SHA-384 /
SHA-512), keys longer than one block (software hashes them first), SHA-224 and SHA-512/t,
side-channel countermeasures. Core `Crypto___Security_Engine_top`
(`rtl/Crypto___Security_Engine_top.sv`), testbench `tb/Crypto___Security_Engine_tb.sv`, checker
`tb/cov/Crypto___Security_Engine_sva.sv`.

Conventions on this page: every flop is clocked on the rising edge of `clk` and reset
asynchronously by `rst_n` low. Message and key are 1024-bit blocks written as eight 128-bit
words, word 0 holding the first bytes in its most significant bits. SHA-256 uses words 0-3
(64 bytes), SHA-384 / SHA-512 all eight.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset | low | async | - |
| `msg_we` | input | 1 | write a message word (ignored with `irq` while busy) | high | `clk` | - |
| `msg_widx` | input | 3 | word index: 0 = bytes 0..15 (most significant first) .. 7 = bytes 112..127 | - | `clk` | - |
| `msg` | input | 128 | message word | - | `clk` | - |
| `key_we` | input | 1 | write a key word (ignored with `irq` while busy) | high | `clk` | - |
| `key_widx` | input | 3 | word index: 0 = key bytes 0..15 | - | `clk` | - |
| `key` | input | 128 | key word (the driver zero-pads keys under the block size) | - | `clk` | - |
| `msg_len` | input | 8 | message length in bytes: 0..64 for SHA-256, 0..128 for SHA-384 / SHA-512 | - | `clk` | - |
| `start` | input | 1 | start hashing | high | `clk` | - |
| `mode` | input | 1 | 0 hash, 1 HMAC | - | `clk` | - |
| `alg` | input | 2 | 0 SHA-256, 1 SHA-384, 2 SHA-512, 3 reserved (`start` refused) | - | `clk` | - |
| `busy` | output | 1 | an operation is running; combinational from flops | high | `clk` | 0 |
| `done` | output | 1 | one-clock pulse: `digest` is valid | high | `clk` | 0 |
| `digest` | output | 512 | last digest, right-aligned: SHA-256 in bits 255:0, SHA-384 in 383:0, SHA-512 in 511:0, first byte at the top of that range; holds | - | `clk` | 0 |
| `irq` | output | 1 | one-clock pulse: write or start while busy, or a rejected `start` | high | `clk` | 0 |

### Internal signals used by the verification

The FSM coverage collector binds `cs`; `rcnt` and `blk_type` are listed for debugging.

| Signal | Width | Meaning |
|---|---|---|
| `cs` | 3 | 0 IDLE, 1 BLOCK (load a block), 2 ROUNDS, 3 FINISH (add to the hash state), 4 DONE |
| `rcnt` | 7 | round 0..63 (SHA-256) or 0..79 (SHA-384 / SHA-512) |
| `blk_type` | 3 | block being compressed: 0 none, 1 key ^ ipad, 2 message block 1, 3 message block 2, 4 key ^ opad, 5 outer (inner digest) |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/Crypto___Security_Engine.md`](../ip/Crypto___Security_Engine.md) (source: `scripts/apb/specs/Crypto___Security_Engine.json`); do not edit by hand.

`Crypto___Security_Engine_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x53480300 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | MSG0 | RW | 0x00000000 | Message staging |
| 0x018 | MSG1 | RW | 0x00000000 | Message staging |
| 0x01C | MSG2 | RW | 0x00000000 | Message staging |
| 0x020 | MSG3 | RW | 0x00000000 | Message staging |
| 0x024 | KEY0 | RW | 0x00000000 | HMAC key staging |
| 0x028 | KEY1 | RW | 0x00000000 | HMAC key staging |
| 0x02C | KEY2 | RW | 0x00000000 | HMAC key staging |
| 0x030 | KEY3 | RW | 0x00000000 | HMAC key staging |
| 0x034 | CTRL | RW | 0x00000000 | Operation |
| 0x038 | CMD | WO (pulse) | 0x00000000 | Commands (refused while busy: PROTOCOL) |
| 0x03C | DIGEST0 | RO | core | Result |
| 0x040 | DIGEST1 | RO | core | Result |
| 0x044 | DIGEST2 | RO | core | Result |
| 0x048 | DIGEST3 | RO | core | Result |
| 0x04C | DIGEST4 | RO | core | Result |
| 0x050 | DIGEST5 | RO | core | Result |
| 0x054 | DIGEST6 | RO | core | Result |
| 0x058 | DIGEST7 | RO | core | Result |
| 0x05C | DIGEST8 | RO | core | Result |
| 0x060 | DIGEST9 | RO | core | Result |
| 0x064 | DIGEST10 | RO | core | Result |
| 0x068 | DIGEST11 | RO | core | Result |
| 0x06C | DIGEST12 | RO | core | Result |
| 0x070 | DIGEST13 | RO | core | Result |
| 0x074 | DIGEST14 | RO | core | Result |
| 0x078 | DIGEST15 | RO | core | Result |
| 0x07C | STATUS | RO | core | Engine state |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x080 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x5348 | IP code |
| ID | 15:8 | MAJOR | RO | 0x03 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 1:0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 1:0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| MSG0 | 31:0 | `msg[31:0]` | RW | 0x0 | 128 bits of the message block, loaded into slot CTRL.msg_widx by CMD.msg_we (slot 0: the first 16 message bytes, byte 0 in MSG3 bits [31:24]; SHA-256 uses slots 0-3, SHA-384 / SHA-512 slots 0-7) |
| MSG1 | 31:0 | `msg[63:32]` | RW | 0x0 | 128 bits of the message block, loaded into slot CTRL.msg_widx by CMD.msg_we (slot 0: the first 16 message bytes, byte 0 in MSG3 bits [31:24]; SHA-256 uses slots 0-3, SHA-384 / SHA-512 slots 0-7) |
| MSG2 | 31:0 | `msg[95:64]` | RW | 0x0 | 128 bits of the message block, loaded into slot CTRL.msg_widx by CMD.msg_we (slot 0: the first 16 message bytes, byte 0 in MSG3 bits [31:24]; SHA-256 uses slots 0-3, SHA-384 / SHA-512 slots 0-7) |
| MSG3 | 31:0 | `msg[127:96]` | RW | 0x0 | 128 bits of the message block, loaded into slot CTRL.msg_widx by CMD.msg_we (slot 0: the first 16 message bytes, byte 0 in MSG3 bits [31:24]; SHA-256 uses slots 0-3, SHA-384 / SHA-512 slots 0-7) |
| KEY0 | 31:0 | `key[31:0]` | RW | 0x0 | 128 bits of the key block, loaded into slot CTRL.key_widx by CMD.key_we (same byte order as MSG; the key block is 64 bytes for SHA-256 and 128 bytes for SHA-384 / SHA-512, and a shorter key is zero-padded by software) |
| KEY1 | 31:0 | `key[63:32]` | RW | 0x0 | 128 bits of the key block, loaded into slot CTRL.key_widx by CMD.key_we (same byte order as MSG; the key block is 64 bytes for SHA-256 and 128 bytes for SHA-384 / SHA-512, and a shorter key is zero-padded by software) |
| KEY2 | 31:0 | `key[95:64]` | RW | 0x0 | 128 bits of the key block, loaded into slot CTRL.key_widx by CMD.key_we (same byte order as MSG; the key block is 64 bytes for SHA-256 and 128 bytes for SHA-384 / SHA-512, and a shorter key is zero-padded by software) |
| KEY3 | 31:0 | `key[127:96]` | RW | 0x0 | 128 bits of the key block, loaded into slot CTRL.key_widx by CMD.key_we (same byte order as MSG; the key block is 64 bytes for SHA-256 and 128 bytes for SHA-384 / SHA-512, and a shorter key is zero-padded by software) |
| CTRL | 7:0 | `msg_len` | RW | 0x0 | message length in bytes, 0..64 for SHA-256, 0..128 for SHA-384 / SHA-512; START with more is refused (PROTOCOL) |
| CTRL | 8 | `mode` | RW | 0x0 | 0: hash, 1: HMAC |
| CTRL | 11:9 | `msg_widx` | RW | 0x0 | message slot (0..7) written by CMD.msg_we |
| CTRL | 14:12 | `key_widx` | RW | 0x0 | key slot (0..7) written by CMD.key_we |
| CTRL | 16:15 | `alg` | RW | 0x0 | 0: SHA-256, 1: SHA-384, 2: SHA-512; 3 is reserved (START refused, PROTOCOL) |
| CMD | 0 | `msg_we` | WO (pulse) | 0x0 | write 1: load MSG into message slot CTRL.msg_widx |
| CMD | 1 | `key_we` | WO (pulse) | 0x0 | write 1: load KEY into key slot CTRL.key_widx |
| CMD | 2 | `start` | WO (pulse) | 0x0 | write 1: hash the message (CTRL.msg_len bytes) with CTRL.alg in CTRL.mode |
| DIGEST0 | 31:0 | `digest[31:0]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST1 | 31:0 | `digest[63:32]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST2 | 31:0 | `digest[95:64]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST3 | 31:0 | `digest[127:96]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST4 | 31:0 | `digest[159:128]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST5 | 31:0 | `digest[191:160]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST6 | 31:0 | `digest[223:192]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST7 | 31:0 | `digest[255:224]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST8 | 31:0 | `digest[287:256]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST9 | 31:0 | `digest[319:288]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST10 | 31:0 | `digest[351:320]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST11 | 31:0 | `digest[383:352]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST12 | 31:0 | `digest[415:384]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST13 | 31:0 | `digest[447:416]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST14 | 31:0 | `digest[479:448]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| DIGEST15 | 31:0 | `digest[511:480]` | RO | core | the digest of the last operation, valid from DONE, right-aligned: the first digest byte is DIGEST7 bits [31:24] for SHA-256, DIGEST11 bits [31:24] for SHA-384 and DIGEST15 bits [31:24] for SHA-512 |
| STATUS | 0 | `busy` | RO | core | an operation is running |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | DONE | an operation finished; DIGEST holds the result |
| 1 | PROTOCOL | a command while busy, or START with msg_len above the block size or with alg 3 (refused) |

### Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x53480300.
2. Write 0x3 to IRQ_STATUS (0x004) to clear any stale bits.
3. Configure the core: write MSG0 (0x014), MSG1 (0x018), MSG2 (0x01C), MSG3 (0x020), KEY0 (0x024), KEY1 (0x028), KEY2 (0x02C), KEY3 (0x030), CTRL (0x034). Reset values are in the register map; PSTRB selects the bytes written.
4. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x3 enables all).
5. To issue a command, write 1 to `msg_we` (CMD bit 0), `key_we` (CMD bit 1), `start` (CMD bit 2) at 0x038; the core sees a one-clock pulse, and the register reads 0.
6. Read DIGEST0 (0x03C), DIGEST1 (0x040), DIGEST2 (0x044), DIGEST3 (0x048), DIGEST4 (0x04C), DIGEST5 (0x050), DIGEST6 (0x054), DIGEST7 (0x058), DIGEST8 (0x05C), DIGEST9 (0x060), DIGEST10 (0x064), DIGEST11 (0x068), DIGEST12 (0x06C), DIGEST13 (0x070), DIGEST14 (0x074), DIGEST15 (0x078) for the core's live `digest[31:0]`, `digest[63:32]`, `digest[95:64]`, `digest[127:96]`, `digest[159:128]`, `digest[191:160]`, `digest[223:192]`, `digest[255:224]`, `digest[287:256]`, `digest[319:288]`, `digest[351:320]`, `digest[383:352]`, `digest[415:384]`, `digest[447:416]`, `digest[479:448]`, `digest[511:480]`; it needs no clearing.
7. Read STATUS (0x07C) for the core's live `busy`; it needs no clearing.
8. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.
<!-- /AUTO:registers -->

## 3. Timing

### 3.1 Operation

`start` in IDLE captures `mode`, `alg` and `msg_len` and starts. It is rejected instead (`irq`
pulses and the engine stays idle) when `alg` is 3, or when `msg_len` is over the block size (64
bytes for SHA-256, 128 for SHA-384 / SHA-512). Message and key writes are taken only while idle.

The datapath has 64-bit registers. SHA-256 uses their low 32 bits: every sum is masked to 32
bits, and the round functions are the 32-bit ones. The round constants are one table of the 80
SHA-512 constants; SHA-256 uses the upper 32 bits of the first 64, as FIPS 180-4 defines them.

Let B be the block size (64 or 128 bytes) and L the length-field size (8 or 16 bytes). The blocks
compressed, in order:

| Mode | `msg_len` | Blocks | n |
|---|---|---|---|
| hash | 0..B-L-1 (55 / 111) | message (padded) | 1 |
| hash | B-L..B (56..64 / 112..128) | message, padding block | 2 |
| HMAC | 0..B-L-1 | K ^ 0x36.., message, K ^ 0x5c.., outer | 4 |
| HMAC | B-L..B | K ^ 0x36.., message, padding, K ^ 0x5c.., outer | 5 |

Padding is standard: the message bytes, 0x80, zeros, and the bit length in the last L bytes. For
HMAC's inner hash, that length counts the key block plus the message. When the message has B-L
or more bytes, the length goes in a second block (and the 0x80 too when the message fills the
block). The outer block is the inner digest (32, 48 or 64 bytes; SHA-384 truncates to 48), 0x80,
zeros and the outer length: 768, 1408 or 1536 bits.

Each block takes 66 clocks for SHA-256: load, 64 rounds (one per clock), add to the hash state.
SHA-384 and SHA-512 take 82 clocks, with 80 rounds. The hash state restarts from the initial
value for the outer hash. `done` pulses 2 + 66 x n (or 2 + 82 x n) clocks after the clock that
takes `start`, with `digest` set in the same clock. `busy` is high from the clock after `start`
until that clock.

### 3.2 Violations

While busy, `msg_we`, `key_we` or `start` each pulse `irq` one clock later and are ignored; the
operation continues.

### 3.3 Reset

While `rst_n` is low: idle, message, key and digest 0.

## 4. Parameters

None.

## 5. Errors and corner cases

| Case | Behaviour |
|---|---|
| `msg_len` over the block size, or `alg` 3 | rejected, `irq`, the digest kept |
| write or start while busy | ignored, `irq` |
| `msg_len` B-L-1 / B-L / B | one block / two blocks / 0x80 in the second block |
| empty message | hashed (one block) |

## 6. TB check map

The TB prints `ERROR: <message>`. Assertions `a_*` are in the bound checker
`tb/cov/Crypto___Security_Engine_sva.sv`, which computes the expected digest itself. The TB runs
45 known-answer vectors from Python's hashlib / hmac: NIST "abc", empty, the 56- and 112-byte NIST
messages, RFC 4231 HMAC test cases 1 and 2, and every padding boundary for each algorithm, plain
and HMAC. Each vector's digest is compared with the TB message that names it (for example
"SHA-384 HMAC RFC 4231 TC1"). The TB also runs violations, rejected starts, back-to-back
operations, a reset mid-run and random operations.

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "reset state" | reset | §3.3 |
| "timeout waiting for done" | operations finish | §3.1 |
| "latency" | 2 + 66 x n (SHA-256) or 2 + 82 x n clocks | §3.1 |
| "busy not set during hashing" | `busy` | §3.1 |
| "no irq on busy violation" | violations flagged | §3.2 |
| "timeout after busy violation" | operation continues | §3.2 |
| "start %0d not rejected" | `msg_len` 65 (SHA-256), 129 (SHA-384 / SHA-512) and `alg` 3 rejected | §3.1 |
| "digest changed by a rejected start" | a rejected start keeps the digest | §5 |
| "reset during hash" | reset | §3.3 |
| "repeated operation gave another digest" | same input, same digest | §3.1 |
| "busy stuck after done" | `busy` drops | §3.1 |
| a_reset_quiet | reset | §3.3 |
| a_busy_model | `busy` as the model | §3.1 |
| a_digest | digest as the reference | §3.1 |
| a_latency | 2 + 66 x n or 2 + 82 x n clocks | §3.1 |
| a_done_only_when_busy | `done` ends an operation | §3.1 |
| a_violation_irq | violations flagged | §3.2 |
| a_no_spurious_irq | no other `irq` | §3.2 |
| a_reject_stays_idle | a rejected start leaves the engine idle | §3.1 |
