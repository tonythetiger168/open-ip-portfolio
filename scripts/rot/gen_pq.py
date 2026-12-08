#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Post-quantum boot cases for tb/Root_of_Trust_tb.sv (tb/Root_of_Trust_pq.hex):
  python3 scripts/rot/gen_pq.py tb/Root_of_Trust_pq.hex
Each case: an image (version word, then a xorshift32 stream as in gen_vec.py),
an LMS / HSS public key for OTP words 36-50 and a signature over the image's
SHA-256 digest in the LMS_Verify_top stream format, from pyhsslms (a real key
pair) when installed and from scripts/lms/lms_model.py synth otherwise, the
expected boot result, pq_err and key (HMAC-SHA256(UDS, digest || lifecycle)).
Record: lcw, arb, policy, UDS (8 words), OTP 36-50 (15 words), version,
image words, seed, signature words NS, expect = ok << 8 | pq_err, key (8
words), NS signature words. The file ends with FFFFFFFF.
"""
import hashlib, hmac, os, random, struct, sys
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(here, '..', 'lms'))
sys.path.insert(0, here)
import lms_model as M

LC = {'DEV': 0xFFFF, 'PROD': 0xFF00FF}
rng = random.Random(35)
rb = lambda k: bytes(rng.getrandbits(8) for _ in range(k))


def xs32(x):
    x ^= (x << 13) & 0xFFFFFFFF
    x ^= x >> 17
    x ^= (x << 5) & 0xFFFFFFFF
    return x


def image(ver, n, seed):
    w, x = [ver], seed
    for _ in range(n - 1):
        x = xs32(x)
        w.append(x)
    return b''.join(v.to_bytes(4, 'big') for v in w)


def sign(levels, dig, real=False):
    if real:
        try:
            import pyhsslms as P
            lt, ot = levels[0]
            k = P.HssPrivateKey(levels=len(levels), lms_type=M.u32(lt), lmots_type=M.u32(ot), SEED=rb(M.OTS[ot][0]))
            return k.publicKey().serialize(), k.sign(dig)
        except ImportError:
            pass
    pub, sig, _ = M.synth(levels, rnd=rb, msg=dig)
    return pub, sig


cases = []
# (lifecycle, arb, version, image words, levels, kind)
spec = [('PROD', 0x3, 2, 20, [(5, 3)], 'good', True),
        ('DEV', 0x1, 5, 33, [(6, 2), (10, 7)], 'good', False),
        ('PROD', 0x0, 0, 7, [(10, 6)], 'good', False),
        ('DEV', 0x7, 3, 16, [(5, 3)], 'tamper', False),       # signature over another image
        ('PROD', 0xF, 3, 9, [(5, 3)], 'rollback', False),     # good signature, version < 4
        ('DEV', 0x0, 1, 5, [(5, 3)], 'badL', False),          # OTP word 36 = 0xFFFFFFFF
        ('PROD', 0x0, 1, 5, [(5, 3)], 'badtype', False),      # OTP LMS / LM-OTS type words 0xFFFFFFFF
        ('DEV', 0x0, 1, 5, [(5, 3), (5, 3)], 'nspk', False),  # OTP says L = 1, the signature has 2 levels
        ('PROD', 0x1, 1, 12, [(5, 3)], 'badsig', False),      # a flipped y bit
        ('DEV', 0x0, 0, 1 << 14, [(5, 3)], 'ovf', False)]     # a good signature, but too long an image
for st, arb, ver, n, levels, kind, real in spec:
    seed = rng.getrandbits(32) | 1
    uds = rb(32)
    img = image(ver, n, seed)
    dig = hashlib.sha256(img).digest()
    signed = dig if kind != 'tamper' else hashlib.sha256(image(ver, n, seed ^ 2)).digest()
    pub, sig = sign(levels, signed, real)
    pk = M.pk_dict(pub)
    stream = M.to_stream(pub, sig)
    otp = [pk['L'], pk['lms'], pk['ots']] + M.words(pk['I']) + M.words(pk['T'].ljust(32, b'\0'))
    if kind == 'badL':                                    # every bit of the L word and of I word 0 set
        otp[0] = 0xFFFFFFFF
        otp[3] = 0xFFFFFFFF
    if kind == 'badtype':                                 # every bit of the type words set, I word 0 clear
        otp[1] = 0xFFFFFFFF
        otp[2] = 0xFFFFFFFF
        otp[3] = 0
    if kind == 'nspk':
        otp[0] = 1
    if kind == 'badsig':
        stream[40] ^= 1 << 9
    pkd = dict(L=otp[0] if otp[0] <= 8 else 0, lms=otp[1], ots=otp[2], I=pk['I'], T=pk['T'])
    okv, code, lvl, used = M.hw_verify(pkd, stream, M.msg_words(dig))
    ok = okv and ver >= bin(arb).count('1') and n < (1 << 14)
    lcw = LC[st]
    key = hmac.new(uds, dig + lcw.to_bytes(4, 'big'), hashlib.sha256).digest() if ok else bytes(32)
    exp_code = code
    assert (kind == 'good') == ok, (kind, okv, code)
    pol = 0x80000000 if kind == 'badsig' else 1          # any nonzero policy word selects post-quantum boot
    rec = [lcw, arb, pol] + M.words(uds) + otp + [ver, n, seed, len(stream), int(ok) << 8 | exp_code] + M.words(key) + stream
    cases.append(('%s %s %s' % (st, kind, levels), rec))
with open(sys.argv[1] if len(sys.argv) > 1 else 'tb/Root_of_Trust_pq.hex', 'w') as f:
    for name, rec in cases:
        f.write('// %s\n' % name + '\n'.join('%08x' % x for x in rec) + '\n')
    f.write('ffffffff\n')
print(len(cases), 'post-quantum boot cases')
