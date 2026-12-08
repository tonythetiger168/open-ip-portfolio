# Sign-off status

What each hardened IP has been put through, with the open-source flow this
repository can run, and what a production (SoC vendor) sign-off would still
need. IPs are added here as they are brought up to this bar; the others have
the five-metric coverage of [COVERAGE_CLOSURE.md](COVERAGE_CLOSURE.md) only.

## Checks

| Check | How | Pass criterion |
|---|---|---|
| Lint | `verilator --lint-only -Wall rtl/<P>_top.sv` | no warnings |
| Simulation | `make -f Makefile.<P> sim`, `make -f Makefile.<P> apb` (Icarus) | TEST PASSED |
| Coverage | `bash scripts/cov/run_cov.sh <P>` and `<P>_apb` (Verilator, bound checker with an independent model) | line, toggle, FSM, SVA, functional all 100% (exclusions justified in `scripts/cov/exclude/`) |
| Mutation | `python3 scripts/mut/run_mut.py <P> --flow cov -n N` | every mutant killed, or listed as equivalent with a reason in `scripts/mut/equivalent.txt` |
| Formal | `bash scripts/formal/run_formal.sh <P>` (yosys SAT): the properties in `formal/<P>_props.svh` with every input free after reset | bounded proof to the depth in `formal/<P>.cfg`; k-induction where it closes |
| Exhaustive | `python3 scripts/formal/exhaust_ml_kem.py`, `python3 scripts/formal/exhaust_ml_dsa.py`, `python3 scripts/formal/exhaust_ethfec.py`, `python3 scripts/formal/exhaust_ethpcs.py` (Verilator): the arithmetic and data functions and constant tables, cut out of the RTL, against their definitions or the checker's own versions; for the PCS also every reachable gearbox state | every input matches |
| Area / depth | `bash scripts/syn/ppa_report.sh <P>` (yosys + ABC, 2-input gates) | area in NAND2 gate equivalents and the deepest flip-flop to flip-flop path in gate levels |

The area and depth numbers are technology-independent estimates: no foundry
library is used, the GE weights are the textbook ones, and the depth is in
gate levels, not picoseconds. They rank designs and find deep paths; they are
not a timing sign-off.

## Results

| IP | Lint | Coverage (core / APB) | Mutation | Formal | Area | Deepest path |
|---|---|---|---|---|---|---|
| UCIe 3.0 | clean | 100% / 100% | 40/40 killed (2 equivalent listed) | bounded proof, 5 properties, depth 20 | 53.7 kGE (5244 flip-flops) | 44 gate levels |
| PCIe 3.0 | clean | 100% / 100% | 40/40 killed | bounded proof, 11 properties, depth 25 | 27.0 kGE (2765 flip-flops) | 64 gate levels |
| CXL 3.0 | clean | 100% / 100% | 40/40 killed (7 equivalent listed) | bounded proof, 10 properties, depth 36 | 139.4 kGE (16554 flip-flops) | 82 gate levels |
| ML-KEM 1.1 | clean | 100% / 100% | 40/40 killed (4 equivalent listed) | exhaustive arithmetic: pass (see below) | 100.7 kGE logic (2891 flip-flops) + 94 kbit RAM | 53 gate levels |
| ML-DSA 1.0 | clean | 100% / 100% | 40 sampled: 35 killed, 5 equivalent (8 equivalent listed) | exhaustive arithmetic: pass (see below) | 135.6 kGE logic (3874 flip-flops) + 503 kbit RAM | 59 gate levels |
| Ethernet RS-FEC 1.0 | clean | 100% / 100% | 40/40 killed (6 equivalent listed) | exhaustive arithmetic: pass (see below) | 366.9 kGE (3661 flip-flops) | 82 gate levels |
| Ethernet PCS 1.0 | clean | 100% / 100% | 40/40 killed (3 equivalent listed) | exhaustive functions and gearboxes: pass (see below) | 63.4 kGE (2773 flip-flops) + 2 RS-FEC cores | 40 gate levels (82 in the RS-FEC) |
| Root of Trust 1.1 | clean | 100% / 100% | 24 sampled: 23 killed, 1 equivalent (2 equivalent listed) | bounded proof, 14 properties, depth 24 (LMS engine cut, see below) | 30.7 kGE (2274 flip-flops) + 1 LMS_Verify core | 74 gate levels (76 in the LMS_Verify) |
| LMS / HSS verifier 1.0 | clean | 100% / 100% | 24 sampled: 23 killed, 1 equivalent (4 equivalent listed) | none (see below) | 68.1 kGE (4316 flip-flops) | 76 gate levels |
| SHA-3 1.0 | clean | 100% / 100% | 32/32 killed (every site; none equivalent) | bounded proof, 7 properties, depth 30, and k-induction (any depth) | 51.4 kGE (1620 flip-flops) | 20 gate levels |
| AES-GCM 1.0 | clean | 100% / 100% | 40/40 killed (6 equivalent listed) | bounded proof, 12 properties, depth 24 (reduced AES, see below) | 49.9 kGE (1619 flip-flops) | 56 gate levels |
| TRNG 1.0 | clean | 100% / 100% | 40/40 killed, Icarus flow (13 equivalent listed) | bounded proof, 7 properties, depth 20 | 21.4 kGE (1431 flip-flops) | 74 gate levels |
| PCIe / CXL IDE 1.0 | clean | 100% / 100% | 40 sampled: 37 killed, 3 equivalent (7 equivalent listed) | bounded proof, 9 properties (with the engines' 24), depth 10 | 124.9 kGE (8464 flip-flops) + 2 AES-GCM engines | 91 gate levels |
| SPDM 1.0 | clean | 100% / 100% | 40 sampled: 37 killed, 3 equivalent (14 equivalent listed, mostly reset values that are set again before use; a first sample led to 2 new checker assertions) | bounded proof, 15 properties, depth 24 (engines cut, see below) | 72.4 kGE logic (5493 flip-flops) + 133 kbit RAM, plus 3 SHA-3 and 1 ML-DSA cores | 75 gate levels (59 in the ML-DSA) |

Formal properties:

- **UCIe** (`formal/UCIe_props.svh`): the link state is one of the seven; at
  most RB flits outstanding, with the replay pointer among them; payloads are
  taken only in ACTIVE and not while an L1 request is pending; the negotiated
  capabilities are a subset of our own. The main band, sideband and protocol
  side are free inputs: the far side may send any flit or message.
- **PCIe** (`formal/PCIe_props.svh`): ASPM, transmit and receive states legal,
  L1 only with the link up; at most TXN TLPs written and unacknowledged, the
  sent ones among them; `tlp_ready` only in L0 with the link up; at most RXN
  TLPs and RXN x MAXLEN bytes in the receive buffer; the header and data
  credits held per type never exceed those advertised, and the header credits
  held equal the TLPs in the buffer; the byte being read lies inside its TLP.
  The symbol inputs are free: the far side may send any symbol stream.
- **CXL** (`formal/CXL_props.svh`, 10 properties): the BI engine is in one
  of its three states and takes a device request only when idle with HDM-DB
  on; the snoop-filter count equals the number of lines not Invalid; the
  Req FIFO, the RwD ring and the CXL.io buffers never hold more than their
  size, and the CXL.io read beat stays inside its flit; the credits owed
  back to the host never exceed the buffer sizes; the unpacker stays inside
  the flit and an RwD owes at most one line of data; a DRS sends its data
  only after its header; a beat offered on the link stays, unchanged, until
  it is taken. Depth 36 covers a whole flit in each direction. The link
  receive side, the CXL.io ports, the device BI requests, the HDM base,
  bi_en and reset are free: the host may send any beat stream, with or
  without credits. k-induction does not close within 4 steps, so the result
  is the bounded one.
- **Root of Trust** (`formal/Root_of_Trust_props.svh`, 14 properties): the
  control state is legal; the device key is out only after a verified boot
  in DEV or PROD and is zero otherwise; the CPU runs in DEV and PROD only
  with the key, in TEST and RMA without, never in RAW, SCRAP or INVALID;
  after an escalation there is no CPU, debug, key or OTP access and no
  secret left in the hash block; the UDS is read only for the key
  derivation (and the read-back of its own program in TEST), never by a
  command; a command programs only a word open in the current state; the
  lifecycle and scrap words are programmed only by a transition, with a
  legal target and the right value, and never after three wrong tokens; an
  image is taken only in DEV or PROD before the boot decision; a
  signature word is taken only in a post-quantum boot, after the image and
  before the decision. The LMS_Verify engine is cut out under FORMAL: its
  outputs are free, so the properties hold whatever it decides. The OTP
  data, commands, tokens, image words and the escalation input are all
  free: the OTP may return anything, and any command sequence is tried.
- **TRNG** (`formal/TRNG_props.svh`, 7 properties, 8-sample window): shadow
  counters written in the property file follow every tested raw sample
  (the current run and the count of the window's first value since the
  start). A run reaching the repetition cutoff, or a count reaching the
  proportion cutoff, stops the core at the next clock; the core never stops
  without such a sample; nothing is collected or output before a full
  window has passed; a raised alert flag means the core is stopped; stopped
  or starting means no output and no sample data in the collection, output
  or hash registers. The ring oscillators, the configuration, the cutoffs
  (changing at any clock), en and ready are all free. A seed (512 samples)
  lies beyond the bound, so the output side is checked by the simulation
  checker, which recomputes every seed with its own SHA-256.
- **SPDM** (`formal/SPDM_props.svh`, 20 properties, 2 measurement indices,
  64-byte chain store). These engines are cut, so their outputs are free
  at every clock:
  - the SHA-3 transcript engines and the session sponge;
  - the key schedule;
  - the record layer, with AES-GCM;
  - ML-DSA and ML-KEM.

  The result holds whatever they answer. The engines themselves are
  checked in their own rows and in simulation. There is one assumption:
  the record layer drops every secured record while there is no session,
  and simulation checks that contract. The properties are:
  - the control state, the response segment and the response kind are
    legal;
  - a request byte is taken only when idle or receiving, and never while
    a response byte, a public-key word or a random word is offered;
  - a secured response comes only out of the record layer;
  - the public key goes out only with a key;
  - random words are taken only for a nonce or signing randomness;
  - ML-DSA starts only to sign with a key, or for KeyGen;
  - ML-KEM Encaps runs only for KEY_EXCHANGE with a KEM negotiated, and
    the encapsulation key streams only then;
  - a signing sequence belongs to CHALLENGE_AUTH, a signed MEASUREMENTS
    or KEY_EXCHANGE_RSP, with a key;
  - an IDE key-port command comes only from a secured request in an
    established session. The commands are one-hot, and the key is on
    the port only with KEY_PROG;
  - there is no session ID without a session, and a session exists only
    on a 1.4 connection;
  - there is no key while KeyGen runs;
  - negotiated algorithms exist only once ALGORITHMS was sent;
  - only the design's ERROR codes are ever chosen, and an ERROR pulse
    comes with a response;
  - a request cut by clr is drained only while idle;
  - a request being decoded holds at least one byte, unless it came
    secured (an empty record is decoded to an error).

  Requests of any length and content, commands, clr, random words,
  secured-message flags and back-pressure are all free. Depth 24 takes a
  short request through decode into its response. k-induction does not
  close within 4 steps, so the result is the bounded one. The message
  contents (transcripts, signatures, keys and encrypted records) are
  checked in simulation instead: against the reference model, which seals
  every record with AES-GCM, and against the checker's own SHA3-384 and
  HMAC.

- **SHA-3** (`formal/SHA3_props.svh`, 7 properties): the control, return
  and mode registers are legal; the lane index stays inside the rate block
  and a permutation starts at lane 0; the round counter runs only in a
  permutation; a SHA3 digest is squeezed from the first block and within its
  length; while idle nothing is taken or offered and the 1600-bit state is
  clear; never ready for input and offering output at once; done and err
  never together. Start, mode, message words, flags and back-pressure are
  free. For the proof the round function is cut (`knext` becomes a free
  value under `FORMAL`): the properties do not depend on it, and the
  solver could not hold 30 unrolled Keccak rounds. Its function is checked
  bit-exact against Python's hashlib in simulation and by the bound
  checker's own Keccak (constants from the FIPS 202 LFSR and rho walk). The
  properties also hold by k-induction (k <= 4), so at any depth.
- **AES-GCM** (`formal/AES_GCM_props.svh`, 12 properties): when idle the
  core holds no key, round key, AES state, H, E(K, J0), GHASH state or IV,
  nothing runs and no output is pending; AES-128 keeps no second key half;
  the round counter stays within the key size's rounds; the AES jobs run in
  order (H, then E(K, J0), then key stream) and a key stream block is held
  only once both are known; a block is taken only while a message runs,
  with a key stream block ready, GHASH idle and the output free; the tag is
  computed only with E(K, J0) known; an output block only within a message;
  the GHASH operand register is empty between multiplications; after a
  decryption the computed tag is never output, and tag_ok is set only by a
  decryption; the text length stays within its limit; done and err end the
  message. Keys, IV, data, block sizes and flags, back-pressure, start and
  clr are all free. Under `FORMAL` the core uses the identity S-box and 2 / 3
  AES rounds (none of the properties depends on the cipher's values; the
  full AES gave a 47-million-clause problem), so whole messages fit in 24
  clocks. The AES and GHASH values themselves are checked by simulation
  against NIST CAVP and Wycheproof vectors, and by a gate-level simulation
  of the synthesized netlist (below).

- **PCIe / CXL IDE** (`formal/PCIe_CXL_IDE_props.svh`, 9 properties, one
  stream, 3-bit invocation counters): a key slot that is not loaded holds
  no key and no counter; a loaded slot's counter is never 0 (it starts at 1
  and stops at all-ones, never wrapping); a Secure stream's active key set
  has a loaded key, in both directions; both state registers hold encoded
  states; an IDE prefix is 4 bytes, never last; a MAC block is last and 12
  bytes, or 0 bytes when nullified, and only a MAC is nullified; a receive
  END block is last and empty, and only an END is bad. Stream
  configuration, key commands, keys, blocks and back-pressure are free in
  every clock. The two AES_GCM_top engines run their reduced FORMAL AES and
  their own 12 properties each are proven in the same run (33 assertions).
  The run found a real hole: a stream made Secure as cachemem (only
  sub-stream 0 keyed) and then switched to TLPs sent a TLP with an
  unloaded sub-stream key (zero key, counter of an empty slot). Transmit
  now refuses a slot without a key (error 3), and the core test does
  exactly that switch. Two streams at depth 16 did not finish in 50
  minutes.

- **ML-KEM**: no SAT proof: the 8 KiB buffer and the 2560 x 12-bit
  polynomial store are too large for the open solver flow. Instead
  `scripts/formal/exhaust_ml_kem.py` cuts the arithmetic out of
  `rtl/ML_KEM_top.sv` unchanged and checks it for every input it can get:
  the reduction mod q for every x < 2^25 (the largest product is below
  2^24), addq / subq for every pair below q, Compress_d / Decompress_d for
  every input and d in {1, 4, 5, 10, 11}, the 128-entry zeta and gamma
  tables against 17^BitRev7(i), and the 24 Keccak round constants against
  the FIPS 202 LFSR. Functional correctness is shown by the FIPS 203
  vectors (NIST ACVP and the reference model, which passes all 240 ACVP
  cases) and by the bound checker, which recomputes every Keccak
  permutation and polynomial step from its inputs.
- **ML-DSA**: no SAT proof, for the same reason as ML-KEM (a 32 KiB
  buffer and a 43 x 256 x 23-bit polynomial store).
  `scripts/formal/exhaust_ml_dsa.py` cuts the arithmetic out of
  `rtl/ML_DSA_top.sv` unchanged and checks it for every input it can get:
  the three folds of the reduction mod q = 2^23 - 2^13 + 1 for every high
  part (and the last fold for every input below 2^27), addq / subq for
  every a < q against edge and random b and the reverse, Decompose,
  UseHint and Power2Round for every r < q with both gamma2, the
  CoeffFromHalfByte sampler for eta 2 and 4, the 256-entry zeta table
  against 1753^BitRev8(i) and the Keccak round constants. Functional
  correctness is shown by the FIPS 204 vectors (NIST ACVP KeyGen, SigGen
  and SigVer for all three parameter sets; the reference model
  `scripts/mldsa/mldsa_ref.py` passes all 615 ACVP cases) and by the bound
  checker, which recomputes every Keccak permutation and polynomial step
  from its inputs, including each rejection check of Sign and each hint
  decoding check of Verify.
- **Ethernet RS-FEC**: the datapath is GF(2^10) arithmetic and constant
  GF(2)-linear maps (encoder, syndromes, Chien / Forney evaluation and the
  per-beat rescaling). `scripts/formal/exhaust_ethfec.py` cuts them out of
  `rtl/Ethernet_RS_FEC_top.sv` unchanged and checks gmul for all 2^20
  pairs, the inverse for all 1024 inputs, and every column of every matrix
  against its definition (computed from alpha, g(x) and x^e mod g by long
  division); a linear map that is right on every unit vector is right on
  every input. The control (riBM, uncorrectable detection, pipeline) is
  checked by 23 vectors from the Python reference model and by the bound
  checker, which re-encodes and decodes every codeword with a classic
  Berlekamp-Massey decoder of its own.
- **Ethernet PCS**: `scripts/formal/exhaust_ethpcs.py` cuts the 256b/257b
  transcoder, the receive transcoder, the scrambler and the block-type
  decode out of `rtl/Ethernet_PCS_top.sv` unchanged and compares them with
  the bit-serial versions in the checker (written separately from clause
  119): every sync-header combination with the zero and every one-hot
  payload (the payload is moved bit for bit, so this covers every input;
  65792 inputs), every header / flag / block-type class of the receive side
  (132096), and the scrambler, which is linear, on every unit vector in
  both directions. It also enumerates every reachable state of the two
  gearboxes (257-bit blocks to 640-bit beats, 17 beats per codeword pair):
  the fill registers never overflow, and transmit fill bit 6 is never set
  (the one toggle exclusion). The alignment-marker group is a constant
  table generated by `scripts/ethpcs/gen_tables.py` from Table 119-2
  (`--check` compares it with the RTL). The marker lock, the codeword
  interleave and the error marking are checked by vectors from the Python
  model (`scripts/ethpcs/pcs_ref.py`) and by the bound checker, which
  re-encodes every pair bit-serially with its own marker table, scrambler
  and RS encoder.

Changes made for this bar:

- SHA-3 1.0 is new: the six FIPS 202 functions on one Keccak-f[1600] core
  (one round per clock, 64-bit lane streams, hardware padding, endless SHAKE
  output, the state wiped after every digest), the hash block the plan's
  ML-DSA and SPDM work builds on.
- CXL 3.0 deepens the CXL.mem Type 3 slice of 2.0 with a 256-byte flit
  link layer (header and sequence number, 14 generic slots, credit return,
  CRC-64), a CXL.io pass-through path with its own credits, and HDM-DB
  back-invalidation (snoop filter, eviction by BISnpInv, device-initiated
  BISnpCur / BISnpData / BISnpInv, BIRsp legality checks, BIConflict /
  BIConflictAck). The formal run found that a host sending messages without
  credit could push the credits owed back past the buffer size, where the
  counters wrapped and the device would have returned the wrong number of
  credits; a message is now accepted only into a buffer backed by a credit
  the host holds (in use plus owed below the size), otherwise it is dropped
  with ev_ovf. Mutation testing showed that no test made the first
  arbitration ties after reset (a directed phase now does), and that two
  terms of the DRS-before-NDR order flag had no effect (removed). The core
  and APB tests share one host model (`tb/CXL_host.svh`).
- AES-GCM 1.0 is new (AES-128 / AES-256, 96-bit IV). The test vectors are
  the NIST CAVP GCM files and Wycheproof (taken from the
  pycryptodome-test-vectors package, cut to `scripts/aes_gcm/kat.json`)
  and random cases from `scripts/aes_gcm/gcm_ref.py`. Mutation testing
  found a test gap: no message right after a reset carried AAD, so a wrong
  reset value of the "text seen" flag passed; the first message after
  reset now has AAD, and the checker also requires tag and tag_ok to stay
  0 while a message runs. As a first for this repository, the synthesized
  netlist (yosys + ABC, 2-input gates) was simulated with the core TB: all
  758 cases pass (`make -f Makefile.AES_GCM gls`, 22 minutes in Icarus). The APB generator got
  a `"secret"` register option (write-only, reads 0) for the key.
- Ethernet PCS 1.0 is new: the 802.3 clause 119 PCS (400GBASE-R, 16-lane markers)
  around two RS-FEC cores, with 256b/257b transcoding, the 1+x^39+x^58
  scrambler, the alignment-marker group every 4096 codeword pairs
  (inserted on transmit; lock, loss of lock and status on receive), the
  two-way 10-bit symbol interleave and the 17-beat gearbox. The flows now
  take `COVLIB` in a Makefile: files that are IPs of their own (here the
  RS-FEC) are compiled in but not scored in the coverage of the IP that
  uses them, are skipped by the FSM extraction, and are read as black
  boxes by the area report (their area is in their own row).
- SPDM 1.0 is new: an SPDM 1.2 (DMTF DSP0274) responder for device
  attestation, built on the SHA-3 and ML-DSA cores. It answers
  GET_VERSION, GET_CAPABILITIES, NEGOTIATE_ALGORITHMS, GET_DIGESTS,
  GET_CERTIFICATE, CHALLENGE and GET_MEASUREMENTS, keeps the M1 and L1
  transcripts in SHA3-384, and signs with ML-DSA-44, -65 or -87. The key
  is generated inside, from a seed register or a sideload port, and the
  private key never leaves the ML-DSA buffer. The vectors come from
  `scripts/spdm/spdm_ref.py`, and every signature is verified with ML-DSA
  Verify (`make -f Makefile.SPDM vec`). Icarus mis-evaluated a conditional
  expression in the ML-DSA op port connection (the engine finished at
  once with unknown outputs); the op is now a plain signal.
- SPDM 2.0 adds SPDM 1.4 next to 1.2, for post-quantum session keys:
  - KEY_EXCHANGE with ML-KEM-512, -768 or -1024 (an ML_KEM_top
    Encaps; the requester's key streams in, so a request may be up to
    2047 bytes), signed with ML-DSA;
  - FINISH and END_SESSION;
  - the HKDF-SHA3-384 key schedule;
  - DSP0277 secured messages with AES-256-GCM;
  - IDE_KM key programming for the PCIe / CXL IDE engine.

  The 1.4 model is `scripts/spdm/spdm14_ref.py`, with its key schedule
  and record layer taken from libspdm. The checker
  (`tb/cov/SPDM_sva.sv`) has its own SHA-3 and HMAC, and shadows of the
  ML-KEM and ML-DSA buffers. It predicts every plaintext response byte,
  including KEY_EXCHANGE_RSP and its ResponderVerifyData. Secured records
  are opaque to the checker: the testbench compares them byte for byte
  with the reference model. The APB wrapper test found a test deadlock: a
  KEY_EXCHANGE response starts before the signing randomness is taken,
  so the test now gives random words while it reads the response.
- CNSA 2.0 block upgrades (2.0 of each; the register maps gain fields, so
  the ID major version changes):
  - CSE 2.0 adds AES-192 and AES-256 (CTRL.key_len, KEY0..KEY7) to
    AES-128, checked with the FIPS-197 appendix C and SP 800-38A vectors;
  - Crypto (Security Engine) 2.0 adds SHA-384 and SHA-512, with HMAC, to
    SHA-256 (CTRL.alg), and messages up to 128 bytes, checked with 45
    FIPS 180-4 / RFC 4231 vectors and Python `hashlib` / `hmac`;
  - SHA-3 2.0 adds cSHAKE128 and cSHAKE256 (SP 800-185; modes 6 and 7,
    reserved modes now 8-15). KMAC, TupleHash and ParallelHash are cSHAKE
    with input the host frames. The vectors come from a Python SP 800-185
    model that `gen_vec.py` checks against `hashlib` and the NIST sample
    values each time.
- TRNG 1.0 is new: an SP 800-90B noise source with repetition count and
  adaptive proportion tests, a start-up test and SHA-256 conditioning, to
  seed the Root of Trust and a DRBG later. Mutation testing (Icarus flow:
  the testbench alone; Verilator 5.052 could not be built in this session,
  so the checker-backed `--flow cov` run is left to CI's weekly job) found
  three test gaps, now closed: no test started the core with en held high
  through reset, no test looked at the outputs during reset, and no test
  compared the raw samples with the ring oscillator inputs (the testbench
  now checks every one against the synchronized XOR three clocks earlier).
- LMS / HSS verifier 1.0 is new (RFC 8554 / SP 800-208, post-quantum
  firmware signatures, as CNSA 2.0 asks for firmware signing), and Root of
  Trust 1.1 uses it for a post-quantum secure boot. The vectors come from
  RFC 8554's two test cases, the pyhsslms reference implementation and an
  independent Python model (scripts/lms/lms_model.py, cross-checked with
  pyhsslms); the checker has its own SystemVerilog model. The APB wrapper
  test found a bug the core test had missed: a bad public key after a
  failure at a lower level reported the previous run's `err_lvl`; fixed,
  and the core test now runs that order. No formal proof yet: its
  properties would be about the hash chains, which a SAT solver does not
  reach in a useful depth.
- Root of Trust 1.0 is new. Mutation testing found a read-strobe register
  that only repeated `otp_req`: removed, the OTP handshake now uses
  `otp_req` / `otp_ack` directly. It also found two test gaps, now closed:
  the oversized-image test was refused by its digest alone, so a core that
  let the word counter wrap would have passed it (the OTP now holds the
  digest a wrapped counter gives, `IMG_WRAP_DIG`); and the rejected-digest
  cases now flip a bit in the first, the last and a middle digest word.
- PCIe / CXL IDE 1.0 is new: IDE for PCIe TLPs, CXL.io and CXL.cachemem
  on two AES-GCM engines (one per direction, AES-256, 96-bit MACs), with
  two key sets of three sub-stream keys per stream and direction, IV
  invocation counters, IDE_KM-style key commands, TLP prefixes and
  cachemem MAC epochs (truncated when another message needs the engine).
  The field layouts are our own (the specifications are member-only).
  Formal found the unkeyed sub-stream hole above. Synthesis of the first
  version did not finish in 15 minutes: the slot writes were variable
  part-selects of the 6144-bit key stores; they are now one constant-index
  write per slot, and the slot reads are muxes (about 4 minutes). The bound
  checker had to learn that an engine clr on a terminating error drops the
  blocks still inside the engine (found at 10% output ready). `run_formal.sh`
  takes `FILES` in `formal/<P>.cfg` for cores that instantiate other IPs. Mutation
  testing (three samples of 40 as equivalents were listed) killed every
  mutant that changes behaviour; the 7 survivors were reset or clear values
  of flags that are always reloaded before they are read.
- ML-DSA: mutation testing found three test gaps, now closed: no Sign case
  had ||c t0|| exactly gamma2 (a crafted private key now gives one), no
  Verify case repeated a hint index while decoding to the same hints (only
  the order check can reject it), and the checker did not require the z
  norm check in Verify's decode of z or a started step for each polynomial
  unit done (two assertions added).
- Ethernet PCS: mutation testing showed no test had a marker group with
  only its first block damaged (the lock compares all eight); one was added.

- ML-KEM 1.1: the polynomial unit is an 8-stage pipeline. An issue stage
  walks the step and issues one token per clock (up to six reads, a value,
  up to two writes or an Encode byte); the polynomial store has registered
  reads; products, the Barrett quotient and the remainder are separate
  stages, and all tokens write back from the last stage in order. A step
  ends 8 clocks after its last token. The NTT layer boundaries were checked
  for read-after-write hazards: the last 8 butterflies of a layer and the
  first 8 of the next touch disjoint coefficients, in both directions and
  into the scaling pass. The step parameters are registered at the start of
  a step, so the program decode is off the datapath. The deepest path went
  from 176 to 53 gate levels; clock counts grew by about 1%. The PPA flow now
  splits registered RAM reads out of the RAM cell (memory_nordff) and does
  not share resources across pipeline stages (-noshare); this also moved the
  Ethernet RS-FEC figures to 366.9 kGE and 3661 flip-flops (the read
  registers are now counted), with the same depth.

- UCIe: the 528-bit CRC-16 was a 528-step serial loop (292 gate levels after
  synthesis); it is now a parallel XOR network built at elaboration (44
  levels for the whole design).
- PCIe: each replay-buffer slot keeps its TLP's credit type and data credits
  as the TLP is written, instead of decoding them from the buffer when the
  TLP is scheduled (70 to 65 levels). Credits held are derived from received
  minus allocated counters, which fixed a lost count when a TLP arrived and
  another was read out on the same clock. Mutation testing found three
  statements with no effect (an Ack-timer reset already done elsewhere and
  a request flag cleared on a path where it is never read): removed. It
  also showed that L1 could be entered with an Ack, Nak or UpdateFC still
  owed, only to leave it again on the next clock: L1 is now entered (on a
  PM_Request_Ack or a request from the far side) only with nothing owed,
  and a test sends a TLP right before the PM_Request_Ack to check it.

## Still open for a production sign-off

These need tools, data or documents this repository does not have:

- **CXL.** The flit and message layouts are our own simplified encoding of
  the CXL 3.x 256-byte flit (no 68-byte or latency-optimised flit); there
  is no link-layer retry (a bad flit is dropped and reported), no FEC
  correction, no IDE inside the core (PCIe_CXL_IDE is a separate IP that
  sits between the link layer and the transaction layer), no CXL.cache, no PBR or
  multi-headed devices; CXL.io carries the payload to an external
  transaction layer. Device memory is 16 lines of flip-flops.
- **Ethernet PCS.** The PCS works on the aggregate 640-bit stream (two
  interleaved codewords per 17 beats); distribution over the 8 or 16 PMA
  lanes, per-lane alignment-marker lock and deskew are not built yet. The
  marker period is a parameter (4096 pairs, the 400G value; tests use 3).
  200GBASE-R (8 lanes) needs its own marker table.
- **SPDM.** SPDM 1.2 has no ML-DSA algorithm code. Under 1.2 the key is
  offered as an ExtAsym entry whose ID is a configuration register, so
  1.2 is not claimed to interoperate with other requesters. SPDM 1.4
  uses the ML-DSA and ML-KEM code points (PQCAsymAlgo, KEMAlg). The 1.4
  code points, the key schedule and the secured-message layout follow
  DMTF libspdm. No interoperability run against libspdm / spdm-emu was
  made, and there are no DMTF compliance vectors. Not built:
  - slots 1 to 7;
  - PSK_EXCHANGE, HEARTBEAT, KEY_UPDATE, mutual authentication
    (encapsulated requests) and handshake in the clear;
  - one session at a time;
  - chunking, RESPOND_IF_READY, SPDM 1.0, 1.1 and 1.3;
  - raw bit-stream measurements.

  IDE_KM covers QUERY, KEY_PROG, K_SET_GO and K_SET_STOP inside the
  session. A KEY_PROG key goes out on a key port that drives the IDE
  engine's key interface.

  The certificate chain is stored as given: no X.509 parsing, and the
  chain must carry the ML-DSA public key the host reads out. Requests are
  at most 128 bytes. The ML-DSA timing caveats below apply to the signing
  time.
- **AES-GCM.** No masking or other power / EM side-channel
  countermeasure and no fault-injection detection (the public repository
  carries the functional baseline); only 96-bit IVs; 11 / 15 clocks per
  block, so a multi-Gbit/s link needs a pipelined (unrolled) AES and an
  aggregated GHASH with powers of H; no CAVP validation.
- **PCIe / CXL IDE.** The prefix, MAC placement and epoch framing are our
  own layouts, not checked against PCIe 6.x / CXL 3.x (member-only), and
  there are no compliance vectors; no IDE_KM transport (DOE / SPDM), no
  CXL.cachemem containment or skid mode, no key refresh by the link
  partner's K-bit timing rules beyond the switch on a received K; the
  engines run 15 clocks per block, far from link rate; no side-channel or
  fault countermeasures. Formal covers one stream at depth 10.
- **LMS / HSS verifier.** Verification only (signing stays off chip, as
  SP 800-208 requires for stateful keys); SHAKE parameter sets (SP 800-208
  types 15-24) are not supported; one SHA-256 core of 65 clocks a block, so
  a W=8 level with n = 32 takes up to about 4.4 million clocks (265 chains
  of up to 255 hashes), about half that on average.
- **Root of Trust.** The OTP is a model, with no ECC; there is no
  entropy source, attestation signature (the key is for a crypto engine
  on the sideload port), glitch or clock monitor, or masking of the
  SHA-256; the RAW-exit token hash is fixed in the netlist.
- **Specification compliance.** ML-KEM and ML-DSA are checked bit-exact
  against FIPS 203 and FIPS 204 (NIST ACVP vectors), but have not been
  through CAVP / CMVP validation. ML-DSA implements the internal
  functions (ML-DSA.Sign_internal and Verify_internal on M' or on an
  external mu); the host forms M' (pure or HashML-DSA prefix and context)
  and supplies the 32-byte rnd (hedged) or zeros (deterministic). The UCIe, PCIe and CXL specifications are
  member-only. Field layouts, message codes and CRCs follow the structure of
  the specifications as we read them but have not been checked against them,
  against another implementation, or with compliance tests or commercial VIP.
- **Timing closure.** No foundry standard-cell library, no STA with
  constraints and corners. The deepest paths (Ethernet RS-FEC 82 levels in
  the Berlekamp-Massey step; CXL 82; PCIe 64 in the transmit scheduler; ML-KEM 53 in
  the compress stage; ML-DSA 59; Root of Trust 74 in the SHA-256 round; LMS / HSS verifier 76 in the SHA-256 round and the byte feeder; AES-GCM 56; SPDM 75 in the request decoder; UCIe 44) would need pipelining for a GHz-class clock in a
  modern node.
- **Memories.** The replay and receive buffers are flip-flop arrays (most of
  the flip-flops counted above); a product would use SRAM macros, with BIST.
  ML-KEM's buffer and polynomial store are behavioural arrays. The
  polynomial store has registered reads (since v1.1) but six read ports and
  two write ports (base-case multiplication reads six coefficients per
  clock, the NTT reads and writes two); mapping it to SRAM needs banking
  (by coefficient index per NTT layer) or a slower schedule. The 8 KiB
  buffer still has asynchronous reads. ML-DSA is built the same way: a
  32 KiB byte buffer with asynchronous reads and a 43-slot polynomial
  store with three registered read ports and two write ports.
- **Side channels (ML-KEM, ML-DSA).** ML-KEM's operation sequence and clock
  count depend only on the parameter set and the public seed rho, and the
  Decaps rejection is not visible. ML-DSA's Sign time depends on the number
  of rejected attempts (reported in STATUS.tries), which FIPS 204 allows,
  and its samplers reject on public or per-attempt data. Neither core has
  masking against power or EM analysis or fault-attack protection, which a certified product
  (FIPS 140-3 / CC) would need, along with a validated random source.
- **CDC / RDC.** Each core has one clock and one asynchronous active-low
  reset, so it has no clock crossings; reset deassertion must be synchronised
  by the integrator (no reset synchroniser inside the core), and no RDC tool
  has been run.
- **DFT, power intent, gate level.** No scan insertion or ATPG, no UPF, no
  equivalence check of a netlist; gate-level simulation only for AES-GCM
  (generic yosys gates, no timing).
- **Formal depth.** The bounded proofs use shrunken parameters (see
  `formal/<P>.cfg`) and do not close by induction; they show the properties
  hold for every input sequence up to that depth, not forever.
- **Methodology.** The testbenches are SystemVerilog with an independent
  reference model and SVA, not UVM.
