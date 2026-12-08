<!-- SPDX-License-Identifier: Apache-2.0 -->
# CSE: design specification

Crypto and Security Engine: an AES-128 / AES-192 / AES-256 (FIPS-197) ECB block core. The key
expansion runs first, four key words per clock, then an iterative one-round-per-clock datapath. The key
is written through an 8 x 32-bit key port, and the core takes one command at a time. AES-256 is the
block cipher CNSA 2.0 requires.
Core `CSE_top` (`rtl/CSE_top.sv`), testbench `tb/CSE_tb.sv`, checker `tb/cov/CSE_sva.sv`.

Conventions on this page: every flop is clocked on the rising edge of `clk` and reset
asynchronously by `rst_n` low. Edge E0 is the clock edge that samples `start` while idle.

## 1. Interface

| Port | Dir | Width | Meaning | Active | Clock | Reset |
|---|---|---|---|---|---|---|
| `clk` | input | 1 | clock | rising edge | - | - |
| `rst_n` | input | 1 | asynchronous reset | low | async | - |
| `key_we` | input | 1 | write one 32-bit key word this clock | high | `clk` | - |
| `key_widx` | input | 3 | key word index: 0 = key bits 255:224 (the first word in FIPS-197 order) .. 7 = bits 31:0 | - | `clk` | - |
| `key` | input | 32 | key word | - | `clk` | - |
| `start` | input | 1 | start one block operation (sampled while idle) | high | `clk` | - |
| `enc_dec` | input | 1 | 1 encrypt, 0 decrypt; sampled with `start` | - | `clk` | - |
| `key_len` | input | 2 | key length, sampled with `start`: 0 AES-128 (key words 0-3), 1 AES-192 (words 0-5), 2 AES-256 (words 0-7), 3 reserved (`start` refused) | - | `clk` | - |
| `din` | input | 128 | input block, FIPS-197 byte order (byte 0 = bits 127:120); sampled with `start` | - | `clk` | - |
| `busy` | output | 1 | an operation is in progress (`cs` != IDLE); combinational from the state | high | `clk` | 0 |
| `done` | output | 1 | one-clock pulse: the operation finished, `dout` valid | high | `clk` | 0 |
| `dout` | output | 128 | result block; held until the next result | - | `clk` | 0 |
| `irq` | output | 1 | one-clock pulse: a `start` or `key_we` while busy, or a `start` with `key_len` 3, was ignored | high | `clk` | 0 |

### Internal signals used by the verification

fsm_cov binds the control state; keep its name and encoding.

| Signal | Width | Meaning |
|---|---|---|
| `cs` | 2 | control FSM: 0 IDLE, 1 KEY (key expansion), 2 RUN (rounds), 3 DONE |

## 2. Registers

<!-- AUTO:registers -->
Generated from [`docs/ip/CSE.md`](../ip/CSE.md) (source: `scripts/apb/specs/CSE.json`); do not edit by hand.

`CSE_apb` is an APB4 slave (AMBA APB protocol v2.0): zero wait states, 32-bit data, 12-bit byte address, PSTRB byte lanes on every writable register, PSLVERR on an unmapped or misaligned address (reads then return 0, writes are dropped). Writes to read-only registers are ignored without an error. The core runs on PCLK and PRESETN. `irq` is level-high: `|(IRQ_STATUS & IRQ_ENABLE)`.

### Register map

| Offset | Name | Access | Reset | Description |
|---|---|---|---|---|
| 0x000 | ID | RO | 0x43450300 | IP identification: code, major and minor version |
| 0x004 | IRQ_STATUS | W1C | 0x00000000 | Sticky interrupt bits, write 1 to clear |
| 0x008 | IRQ_ENABLE | RW | 0x00000000 | Interrupt enables; irq = \|(IRQ_STATUS & IRQ_ENABLE) |
| 0x00C | FLAGS | RO | 0x00000000 | Stream holding-register state |
| 0x010 | SCRATCH | RW | 0x00000000 | Scratch register, no effect on the core |
| 0x014 | KEY0 | WO (core) | core | key bits [255:224] (write only; reset 0): the first key word for every key length; a write while busy is refused (PROTOCOL) |
| 0x018 | KEY1 | WO (core) | core | key bits [223:192] (write only; reset 0) |
| 0x01C | KEY2 | WO (core) | core | key bits [191:160] (write only; reset 0) |
| 0x020 | KEY3 | WO (core) | core | key bits [159:128] (write only; reset 0): the last word of an AES-128 key |
| 0x024 | KEY4 | WO (core) | core | key bits [127:96] (write only; reset 0) |
| 0x028 | KEY5 | WO (core) | core | key bits [95:64] (write only; reset 0): the last word of an AES-192 key |
| 0x02C | KEY6 | WO (core) | core | key bits [63:32] (write only; reset 0) |
| 0x030 | KEY7 | WO (core) | core | key bits [31:0] (write only; reset 0): the last word of an AES-256 key |
| 0x034 | DIN0 | RW | 0x00000000 | Input block |
| 0x038 | DIN1 | RW | 0x00000000 | Input block |
| 0x03C | DIN2 | RW | 0x00000000 | Input block |
| 0x040 | DIN3 | RW | 0x00000000 | Input block |
| 0x044 | CTRL | RW | 0x00000001 | Operation |
| 0x048 | CMD | WO (pulse) | 0x00000000 | Commands |
| 0x04C | DOUT0 | RO | core | Result |
| 0x050 | DOUT1 | RO | core | Result |
| 0x054 | DOUT2 | RO | core | Result |
| 0x058 | DOUT3 | RO | core | Result |
| 0x05C | STATUS | RO | core | Engine state |

Unlisted bits read 0 and ignore writes. Reset "core": the register reads the core's outputs directly, so after reset it shows the core's own reset state. WO (pulse) registers read 0. Offsets from 0x060 up to 0xFFC are unmapped (PSLVERR).

### Fields

| Register | Bits | Field | Access | Reset | Description |
|---|---|---|---|---|---|
| ID | 31:16 | CODE | RO | 0x4345 | IP code |
| ID | 15:8 | MAJOR | RO | 0x03 | major version |
| ID | 7:0 | MINOR | RO | 0x00 | minor version |
| IRQ_STATUS | 1:0 | one bit per interrupt | W1C | 0x0 | see Interrupts |
| IRQ_ENABLE | 1:0 | one bit per interrupt | RW | 0x0 | 1 enables the IRQ_STATUS bit onto `irq` |
| SCRATCH | 31:0 | SCRATCH | RW | 0x00000000 | free for software |
| KEY0 | 31:0 | core register | WO (core) | core | written at core register 0 |
| KEY1 | 31:0 | core register | WO (core) | core | written at core register 1 |
| KEY2 | 31:0 | core register | WO (core) | core | written at core register 2 |
| KEY3 | 31:0 | core register | WO (core) | core | written at core register 3 |
| KEY4 | 31:0 | core register | WO (core) | core | written at core register 4 |
| KEY5 | 31:0 | core register | WO (core) | core | written at core register 5 |
| KEY6 | 31:0 | core register | WO (core) | core | written at core register 6 |
| KEY7 | 31:0 | core register | WO (core) | core | written at core register 7 |
| DIN0 | 31:0 | `din[31:0]` | RW | 0x0 | the 128-bit block taken by START (plaintext to encrypt, ciphertext to decrypt) |
| DIN1 | 31:0 | `din[63:32]` | RW | 0x0 | the 128-bit block taken by START (plaintext to encrypt, ciphertext to decrypt) |
| DIN2 | 31:0 | `din[95:64]` | RW | 0x0 | the 128-bit block taken by START (plaintext to encrypt, ciphertext to decrypt) |
| DIN3 | 31:0 | `din[127:96]` | RW | 0x0 | the 128-bit block taken by START (plaintext to encrypt, ciphertext to decrypt) |
| CTRL | 0 | `enc_dec` | RW | 0x1 | 1: encrypt, 0: decrypt; taken by START |
| CTRL | 2:1 | `key_len` | RW | 0x0 | key length taken by START: 0 AES-128 (KEY0-3), 1 AES-192 (KEY0-5), 2 AES-256 (KEY0-7); 3 is reserved (START refused, PROTOCOL) |
| CMD | 0 | `start` | WO (pulse) | 0x0 | write 1: run one block with the current key, DIN and CTRL (21, 25 or 28 clocks for AES-128, -192, -256); refused while busy or with key_len 3 (PROTOCOL) |
| DOUT0 | 31:0 | `dout[31:0]` | RO | core | the 128-bit result of the last operation, valid from DONE |
| DOUT1 | 31:0 | `dout[63:32]` | RO | core | the 128-bit result of the last operation, valid from DONE |
| DOUT2 | 31:0 | `dout[95:64]` | RO | core | the 128-bit result of the last operation, valid from DONE |
| DOUT3 | 31:0 | `dout[127:96]` | RO | core | the 128-bit result of the last operation, valid from DONE |
| STATUS | 0 | `busy` | RO | core | an operation is running (key expansion, then the rounds) |

### Interrupts (IRQ_STATUS, IRQ_ENABLE)

A bit is set while its source is active, stays set until written with 1, and a set in the same clock as the clear wins.

| Bit | Name | Set when |
|---|---|---|
| 0 | DONE | an operation finished; DOUT holds the result |
| 1 | PROTOCOL | START or a KEY write while busy, or START with key_len 3 (refused) |

### Core register port

The KEY words reach the core's own register port. A write to one pulses `key_we` for one clock with `key_widx` (the core register) and `key` (PWDATA's low bits); it must cover the whole word (PSTRB = 4'hF): a partial write is dropped with PSLVERR. 

### Programming sequence

1. Release PRESETN. Read ID (0x000) and check it is 0x43450300.
2. Write 0x3 to IRQ_STATUS (0x004) to clear any stale bits.
3. Configure the core: write DIN0 (0x034), DIN1 (0x038), DIN2 (0x03C), DIN3 (0x040), CTRL (0x044). Reset values are in the register map; PSTRB selects the bytes written.
4. Write IRQ_ENABLE (0x008) with the interrupts to use (bit order as in the Interrupts table; 0x3 enables all).
5. Access the core's registers through the KEY words (0x014 onward), one word per core register; write whole words (PSTRB = 0xF), a partial write is dropped with PSLVERR.
6. To issue a command, write 1 to `start` (CMD bit 0) at 0x048; the core sees a one-clock pulse, and the register reads 0.
7. Read DOUT0 (0x04C), DOUT1 (0x050), DOUT2 (0x054), DOUT3 (0x058) for the core's live `dout[31:0]`, `dout[63:32]`, `dout[95:64]`, `dout[127:96]`; it needs no clearing.
8. Read STATUS (0x05C) for the core's live `busy`; it needs no clearing.
9. On `irq`: read IRQ_STATUS, handle every bit that is set and enabled, then write those bits back to IRQ_STATUS to clear them. A source that is still active sets its bit again.
<!-- /AUTO:registers -->

## 3. Timing

### 3.1 Algorithm

Standard AES per FIPS-197, with Nk = 4, 6 or 8 key words and Nr = 10, 12 or 14 rounds. The
128-bit block maps to the state with byte i at bits 127-8i .. 120-8i (state[r][c] = in[4c+r]).
The key is taken from key register bits 255 down: Nk words, the first word at bits 255:224.
Encrypt: AddRoundKey(rk0), rounds 1..Nr-1 (SubBytes, ShiftRows, MixColumns, AddRoundKey), then
round Nr without MixColumns. Decrypt is the straight inverse cipher: AddRoundKey(rk Nr), then for
rounds Nr-1..1 InvShiftRows, InvSubBytes, AddRoundKey(rk r), InvMixColumns, and finally
InvShiftRows, InvSubBytes, AddRoundKey(rk0).

The key expansion follows FIPS-197 5.2: w[i] = w[i-Nk] ^ t. Here t is SubWord(RotWord(w[i-1])) ^
Rcon for i mod Nk = 0, SubWord(w[i-1]) for Nk = 8 and i mod 8 = 4, and w[i-1] otherwise. The core
expands 4 (Nr + 1) words (44, 52 or 60) into a word store, four words per clock. Each word depends
on the one before it, in the same clock. Round key r is words 4r .. 4r+3.

The TB checks these known-answer vectors both ways:
- AES-128: FIPS-197 C.1, AESAVS all-zero, SP 800-38A F.1.1, all ones;
- AES-192: FIPS-197 C.2, SP 800-38A F.1.3;
- AES-256: FIPS-197 C.3, SP 800-38A F.1.5, an all-zero key and block, all ones.

### 3.2 Operation timing

Let K = 10, 12 or 13 be the number of expansion clocks for AES-128, -192 or -256 (the first word
expanded is Nk, four per clock, up to 4 (Nr + 1)).

| Edge | State after the edge | Work |
|---|---|---|
| E0 | KEY | `start` sampled while IDLE with `key_len` != 3: `enc_dec`, `key_len`, `din` and the key register (as it was before E0) are captured, and key words 0..7 are loaded into the word store |
| E1 .. EK | KEY, RUN after EK | four key words per clock; at EK the state is loaded with `din` ^ rk0 (encrypt) or `din` ^ rk Nr (decrypt; its last words come from this clock's expansion) |
| EK+1 .. EK+Nr-1 | RUN | rounds 1..Nr-1 (encrypt) or Nr-1..1 (decrypt), one per clock |
| EK+Nr | DONE | last round; `dout` takes the result |
| EK+Nr+1 | IDLE | `done` = 1 for one clock |

`busy` is high from just after E0 to just after EK+Nr+1. That is 21, 25 or 28 clocks for
AES-128, -192 or -256. `busy` falls as `done` rises. Encrypt and decrypt take the same time.
`dout` is updated at EK+Nr and holds until the next operation's last round. A new `start` is
accepted in the first clock after `done`.

### 3.3 Key writes and violations

`key_we` while idle writes `key` into key bits 255-32 x `key_widx` .. 224-32 x `key_widx`. The key
register is not cleared between operations. AES-128 uses words 0-3 and AES-192 uses words 0-5; the
other words are ignored. A key write in the same clock as the `start` that launches an operation
updates the key register, but that operation has already captured the old key. The next operation
uses the new word.

These are protocol violations:
- `key_we` or `start` while `busy` (KEY, RUN and DONE);
- `start` with `key_len` = 3, even while idle.

A violation changes neither the key nor the operation. `irq` pulses high for one clock, in the
clock after the violation. When several happen in the same clock, there is one pulse.

### 3.4 Reset

`busy` = 0, `done` = 0, `irq` = 0, `dout` = 0, the key register and the word store = 0, and the
state is IDLE. A reset during an operation aborts it, and no `done` follows.

## 4. Parameters

None.

## 5. Errors and corner cases

- `start` or `key_we` while busy, or `start` with `key_len` 3, is ignored and pulses `irq`
  (section 3.3). There is no error status other than `irq`.
- `start` during DONE (the clock just before `done` rises) is still a violation.
- `key_widx` has no illegal values. Writing fewer than eight words keeps the other words' old
  contents.

## 6. TB check map

| Check (TB message or assertion) | What it requires | Spec |
|---|---|---|
| "reset state" | reset values | §3.4 |
| "random round trip" | decrypt(encrypt(x)) == x for random keys and blocks of every length | §3.1, §3.2 |
| "latency" | start to `done`: 21, 25 or 28 clocks for AES-128, -192, -256 | §3.2 |
| "AES-128 ignores key words 4-7" | a 128-bit key is words 0-3 only | §3.3 |
| "AES-192 ignores key words 6-7" | a 192-bit key is words 0-5 only | §3.3 |
| "start with key_len 3 refused" | the reserved key length starts nothing (and pulses `irq`) | §3.3 |
| "violations ignored with irq" | `start` / `key_we` while busy pulse `irq` and change nothing | §3.3 |
| "irq" | `irq` is high exactly in the clock after a `start` or `key_we` while busy, or a `start` with `key_len` 3, else 0 | §3.3 |
| "start with key write: old key used" | a key word written in the `start` clock is not used by that operation | §3.3 |
| "the next operation uses the new key word" | ...but by the next one | §3.3 |
| "reset while busy" | reset aborts the operation | §3.4 |
| "decrypt(0) inverse round trip" | encrypt(decrypt(0)) = 0 | §3.2 |
| "decrypt(1s) inverse round trip" | encrypt(decrypt(all ones)) = all ones | §3.2 |
| a_reset_idle | in reset: `busy`, `done`, `irq` = 0, `dout` = 0 | §3.4 |
| a_busy | `busy` exactly for the 21 / 25 / 28 clocks of an operation | §3.2 |
| a_done_at_latency | `done` with the right `dout` (the checker's own AES) 21 / 25 / 28 clocks after `start` | §3.1, §3.2 |
| a_done_only_at_end | no other `done` | §3.2 |
| a_irq | `irq` = $past((`key_we` \|\| `start`) while busy, or `start` with `key_len` 3) | §3.3 |
