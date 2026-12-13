<!-- SPDX-License-Identifier: Apache-2.0 -->
# LMS_Verify: design specification

A post-quantum signature verifier for the hash-based schemes LMS and HSS (RFC 8554, NIST SP
800-208) with the SHA-256 parameter sets: SHA-256 (n = 32) and SHA-256/192 (n = 24), LMS
heights 5, 10, 15, 20 and 25, LM-OTS Winternitz widths 1, 2, 4 and 8, HSS with 1 to 8 levels.
This is the signature that CNSA 2.0 requires for firmware and software signing; its security
rests on SHA-256 alone, so Shor's algorithm does not apply. Not implemented: the SHAKE256
parameter sets of SP 800-208, XMSS / XMSS^MT, signing (stateful: it belongs in an HSM). Core
`LMS_Verify_top` (`rtl/LMS_Verify_top.sv`), testbench `tb/LMS_Verify_tb.sv` (records in
`tb/LMS_Verify_vec.hex`, made by `scripts/lms/gen_vec.py`), checker `tb/cov/LMS_Verify_sva.sv`
(with the shared LMS model `tb/cov/lms_model.svh`).

Conventions on this page: every flop is clocked on the rising edge of `clk` and reset
asynchronously by `rst_n` low. Inputs are sampled at the rising edge. Multi-byte fields are
big-endian as in RFC 8554: byte 0 of a field is in bits 31:24 of its first word. n is the hash
length of the current level (32 or 24 bytes), p, w and ls the LM-OTS parameters, h the tree height.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset | low | async | - |
| `start` | input | 1 | start a verification with the `pk_*` inputs (taken when idle) | high | `clk` | - |
| `clr` | input | 1 | abort and clear every register (wins over `start`) | high | `clk` | - |
| `pk_L` | input | 4 | HSS levels L, 1..8 | - | with `start` | - |
| `pk_lms` | input | 32 | LMS type of the top tree: 0x05..0x09 (n = 32, h = 5..25), 0x0A..0x0E (n = 24) | - | with `start` | - |
| `pk_ots` | input | 32 | LM-OTS type of the top tree: 0x01..0x04 (n = 32, w = 1, 2, 4, 8), 0x05..0x08 (n = 24) | - | with `start` | - |
| `pk_I` | input | 128 | tree identifier I, byte 0 in bits 127:120 | - | with `start` | - |
| `pk_T` | input | 256 | root T[1], byte 0 in bits 255:248; for n = 24 bits 63:0 are ignored | - | with `start` | - |
| `s_valid` | input | 1 | a signature stream word is offered | high | `clk` | - |
| `s_data` | input | 32 | signature stream word (§3.1) | - | `clk` | - |
| `s_ready` | output | 1 | the core takes the word; combinational from the state | high | comb | 1 |
| `m_valid` | input | 1 | a message word is offered | high | `clk` | - |
| `m_data` | input | 32 | message word, byte 0 in bits 31:24 | - | `clk` | - |
| `m_last` | input | 1 | last word of the message | high | `clk` | - |
| `m_nb` | input | 3 | valid bytes of the last word from byte 0, 0..4 (0 only for an empty message, more than 4 counts as 4); ignored without `m_last` | - | `clk` | - |
| `m_ready` | output | 1 | the core takes the message word; combinational | high | comb | 1 |
| `busy` | output | 1 | a verification is running; combinational from the state | high | comb | 0 |
| `done` | output | 1 | one-clock pulse at the end of a verification | high | `clk` | 0 |
| `ok` | output | 1 | the last verification accepted the signature (held until the next `start`) | high | `clk` | 0 |
| `err_code` | output | 3 | 0 valid, or why it was refused (§5); held | - | `clk` | 0 |
| `err_lvl` | output | 3 | the HSS level that failed (the last level when valid); held | - | `clk` | 0 |

### Internal signals used by the verification

The TB reads `tmp`, `hk`, `fb` and `S` after `clr` (all must be zero); the Root_of_Trust TB
reads `st`, `yi` and `busy` of its instance `u_lms`; the FSM coverage collector
(`tb/cov/LMS_Verify_fsm_cov.sv`) binds `st`.

| Signal | Width | Meaning |
|---|---|---|
| `st` | 5 | state (§3.2): 0 IDLE, 1 NSPK, 2 Q, 3 QPRE, 4 OTS, 5 C, 6 PUB, 7 MSG, 8 QFIN, 9 CK, 10 KPRE, 11 YR, 12 YC, 13 YZ, 14 KFIN, 15 LT, 16 LPRE, 17 NFEED, 18 NWAIT, 19 PR, 20 NPRE |
| `yi` | 9 | Winternitz chain index i |
| `tmp` | 256 | chain value / tree node, top aligned |
| `hk` | 256 | chaining value of the streaming hash |
| `fb` | 512 | block being filled by the streaming hash |
| `S` | 272 | Q \|\| Cksm(Q), shifted left by w bits per chain |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/LMS_Verify.md`](../ip/LMS_Verify.md) (source: `scripts/apb/specs/LMS_Verify.json`); do not edit by hand.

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

### Programming sequence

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
<!-- /AUTO:registers -->

## 3. Timing

### 3.1 Stream format

RFC 8554 sends the signed message after the signature. The core needs it right after C (it
hashes Q = H(I || u32(q) || D_MESG || C || message) before the chains), so every level of the
HSS signature is reordered (`scripts/lms/lms_model.py` `to_stream`):

| Words | Field | Check |
|---|---|---|
| 1 | Nspk | = L - 1, else code 2 |
| per level l = 0 .. L-1: | | |
| 1 | q, the leaf index | q < 2^h, else code 5 |
| 1 | LM-OTS type | = the level's key, else code 3 |
| n/4 | C | |
| 6 + n'/4 (l < L-1) | the public key of level l+1: LMS type, LM-OTS type, I, T (n' its own n) | supported and same n, else code 6 (checked at its second word) |
| (l = L-1) | the message, on `m_*` | |
| p n/4 | y[0 .. p-1] | |
| 1 | LMS type | = the level's key, else code 4 |
| h n/4 | path[0 .. h-1] | |

The public key of level l+1 becomes the key of the next level once level l verifies.

### 3.2 Sequence

`start` in IDLE samples the `pk_*` inputs; with a bad key (L outside 1..8, an unknown type,
LMS and LM-OTS with different n) the core ends at once with code 1, else it goes to NSPK.
Per level:

1. Q: the streaming hash is opened with I || u32(q) || 0x8181 (22 bytes, QPRE), then C and the
   message (the next public key, or `m_*` until `m_last`) are fed one byte per clock; QFIN pads.
2. CK: Cksm(Q) = sum of (2^w - 1 - coefficient) over the 8n/w coefficients of Q, shifted left
   by ls, one coefficient per clock, and placed after Q in `S`.
3. KPRE opens the hash of the OTS public key with I || u32(q) || 0x8080.
4. For i = 0 .. p-1: YR takes y[i] (n/4 words) into `tmp`; YC runs the chain from j = the
   top w bits of `S` to 2^w - 2, each step one SHA-256 block H(I || u32(q) || u16(i) || u8(j)
   || tmp) built in one clock and compressed in 65; YZ hands `tmp` (z[i]) to the second byte
   feeder, which appends it to the OTS public key hash while the next chain runs, and shifts `S`.
5. KFIN pads: the hash is Kc. LT checks the LMS type word.
6. LPRE: the leaf H(I || u32(2^h + q) || 0x8282 || Kc); then for each path node PR takes it
   and NPRE / NFEED hash H(I || u32(node / 2) || 0x8383 || left || right), the path node on
   the left when the node index is odd.
7. NWAIT, after the last node: the root is compared with T (n bytes): a mismatch ends with
   code 7; the last level ends with `done` and `ok`; otherwise the next level starts at Q.

`done` pulses the clock after the result is known, together with the result outputs, and the
core is IDLE (`busy` 0) in that clock.

### 3.3 SHA-256 unit and streaming hash

One compression unit (64 rounds, one per clock, plus one clock for the final addition) serves
two clients: the streaming hash (Q, Kc, the tree nodes), whose full block is copied out so
that the next block can be filled meanwhile, and the chain blocks. A full streaming block goes
first. Padding (0x80, zeros, the 64-bit bit length) is pushed through the same byte path. For
n = 24 every hash result is truncated to its first 24 bytes (SHA-256/192 of SP 800-208).

### 3.4 Streams

`s_ready` is 1 in IDLE, NSPK, Q, OTS, LT, YR and PR, and in C and PUB once the previous word has
been fed (4 clocks a word); `m_ready` is 1 in MSG while no word is being fed and the last word
has not been taken, and in IDLE. While idle both streams are taken and dropped, so a word the
host had already offered for a refused signature never reaches the next verification. Busy,
the core never has both streams open.

### 3.5 Throughput

About p (2^w - 1) / 2 chain blocks of 65 clocks per level, plus 4 clocks per C word, about 2 per
message byte and 65 to 130 per tree node. Measured in the TB: RFC 8554 test case 1 (h = 5, w =
8) 578 k clocks, synthetic h = 5, w = 2 about 20 k.

### 3.6 Reset and clr

While `rst_n` is low and in the clock after `clr`: IDLE, every register zero, `ok` 0,
`err_code` 0, `s_ready` and `m_ready` 1.

## 4. Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `MLW` | 24 | bits of the streaming hash byte counter: messages up to 2^MLW - 55 bytes (a longer one wraps the length field, so its signature fails) |

## 5. Errors and corner cases

| Case | Behaviour |
|---|---|
| `pk_L` 0 or above 8, unknown type, mixed n | code 1 at once, no word taken |
| Nspk != L - 1 | code 2 |
| LM-OTS type word differs from the key | code 3 |
| LMS type word differs from the key | code 4 |
| q >= 2^h (also any high bit) | code 5 |
| signed public key with an unknown type or mixed n | code 6 |
| root mismatch (forged or corrupted C, y, path, message or key) | code 7 |
| a refused signature | the verification stops at the field; later words are not taken until IDLE drops them |
| empty message | one `m_*` word with `m_last` and `m_nb` 0 |
| `m_nb` above 4 | 4 |
| `start` while busy | ignored |
| `clr` in any state | IDLE and cleared; no `done` |
| reset in the middle | IDLE and cleared |

## 6. TB check map

Messages are printed by `tb/LMS_Verify_tb.sv` as `ERROR @<time>: <message>`. Assertions `a_*` are
in the bound checker `tb/cov/LMS_Verify_sva.sv`, which verifies every taken signature again
with its own SHA-256 and LMS model. Every record of `tb/LMS_Verify_vec.hex` (the RFC 8554 test
cases, pyhsslms signatures, synthetic signatures for every type, HSS with 3 and 8 levels, a
rejection for every code) runs with random gaps on both streams; then `clr` in every phase of a
short case and a reset in the middle.

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "neither busy nor done after start" | `start` is taken in IDLE | §3.2 |
| "case %0d: no done" | every verification ends | §3.2 |
| "case %0d: ok %0d code %0d lvl %0d, expected %03x" | result as the Python model | §3.1, §5 |
| "done not a pulse / busy after done" | one-clock `done`, IDLE after it | §3.2 |
| "case %0d: took %0d of %0d words" | a valid signature takes every word | §3.1 |
| "clr: still busy (or a result left)" | `clr` ends the run and leaves no `done` / `ok` | §3.6 |
| "clr: state not cleared" | `clr` zeroes `tmp`, `hk`, `fb`, `S`, the Merkle parity `odd` and the chain-block flag `cw` | §3.6 |
| "clr: compression unit not idle" | after `clr` no SHA-256 compression runs or is pending (`srnd` = 64, no `cfin` / `creq` / `cdone`) | §3.6 |
| "reset: busy" | reset ends the run | §3.6 |
| "reset: compression unit not idle" | after reset no SHA-256 compression runs or is pending (`srnd` = 64, no `cfin` / `creq` / `cdone`) | §3.6 |
| "reset: node hash state not cleared" | after reset `odd`, `cw` and the node phase `ph` are 0 | §3.6 |
| a_result | ok, err_code, err_lvl as the checker's model | §3.1, §5 |
| a_words_taken | exactly the signature and message words needed for that result | §3.1, §3.4 |
| a_ok_code | `ok` only with code 0 | §5 |
| a_done_pulse | `done` lasts one clock | §3.2 |
| a_done_idle | not busy with `done` | §3.2 |
| a_idle_drains | both streams open while idle | §3.4 |
| "idle: streams not drained" | words offered while idle are taken and dropped | §3.4 |
| a_one_stream | never both streams open while busy | §3.4 |
| a_start | `start` in IDLE gives busy or done | §3.2 |
| a_clr | IDLE after `clr` | §3.6 |
| a_reset | reset values | §3.6 |
