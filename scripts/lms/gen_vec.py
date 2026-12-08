# SPDX-License-Identifier: Apache-2.0
"""Test vectors for LMS_Verify_top (tb/LMS_Verify_vec.hex).

Sources: the two RFC 8554 appendix F test cases (rfc8554_vectors.txt, from
the RFC via cisco/hash-sigs test_testvector.c), real HSS signatures made by
pyhsslms when it is installed, and synthetic valid signatures for every
parameter set (lms_model.synth), plus corrupted and malformed signatures for
every error code. Expected results come from lms_model.hw_verify, whose
accept / reject agrees with lms_model.verify (checked here on every case).

Record: NS, NM, expect = ok << 8 | code << 4 | lvl, pk_L, pk_lms, pk_ots,
I (4 words), T (8 words, top aligned), NS signature words, NM message
entries of two words (data, last << 4 | nb). The file ends with FFFFFFFF.
"""
import os, random, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lms_model as M

QUICK = '--quick' in sys.argv
random.seed(8554)
rb = lambda k: bytes(random.getrandbits(8) for _ in range(k))
cases = []


def add(pk, stream, mwords, name, check_ref=None):
    exp = M.hw_verify(pk, stream, mwords)
    if check_ref is not None:
        assert bool(exp[0]) == check_ref, (name, exp)
    cases.append((pk, stream, mwords, exp, name))


def add_sig(pub, sig, msg, name, mutate=None):
    pk = M.pk_dict(pub)
    st = M.to_stream(pub, sig)
    mw = M.msg_words(msg)
    if mutate:
        mutate(pk, st, mw)
    ref = None if mutate else M.verify(pub, sig, msg)
    add(pk, st, mw, name, ref)


# RFC 8554 test cases
here = os.path.dirname(os.path.abspath(__file__))
for k, ln in enumerate(open(os.path.join(here, 'rfc8554_vectors.txt'))):
    p, m, s = [bytes.fromhex(x) for x in ln.split()]
    add_sig(p, s, m, 'rfc8554 test case %d' % (k + 1))

# real signatures from pyhsslms
try:
    import pyhsslms as P
    for lt, ot, L in [(5, 3, 1), (10, 7, 2), (5, 1, 1), (10, 6, 1)]:
        k = P.HssPrivateKey(levels=L, lms_type=M.u32(lt), lmots_type=M.u32(ot), SEED=rb(M.OTS[ot][0]))
        pub = k.publicKey().serialize()
        for t in range(2):
            msg = rb(random.randint(0, 70))
            add_sig(pub, k.sign(msg), msg, 'pyhsslms %d/%d L%d' % (lt, ot, L))
except ImportError:
    print('pyhsslms not installed: skipping its signatures')

synth = lambda lv, **kw: M.synth(lv, rnd=rb, **kw)
# every LMS type and every LM-OTS type at least once (w = 8 is slow in simulation)
combos = [(5, 1), (6, 2), (7, 3), (8, 1), (9, 2), (10, 5), (11, 6), (12, 7), (13, 5), (14, 6), (5, 4), (10, 8)]
if QUICK:
    combos = [(5, 2), (10, 6), (9, 1)]
def raw_cksm(pub, sig, msg):
    """the checksum sum of level 0 before the shift (the 13-bit counter of the core)"""
    I = pub[12:28]
    q, ot = struct.unpack('>II', sig[4:12])
    n, w, p, ls = M.OTS[ot]
    Q = M.H(I + M.u32(q) + M.D_MESG + sig[12:12 + n] + msg, n)
    return sum((1 << w) - 1 - M.coef(Q, i, w) for i in range(n * 8 // w))


for lt, ot in combos:
    if (lt, ot) == (5, 4):
        # w = 8, n = 32: a checksum sum of 4096 or more (the counter's top bit)
        while True:
            pub, sig, msg = synth([(lt, ot)], msg=rb(6))
            if raw_cksm(pub, sig, msg) >= 4096:
                break
        add_sig(pub, sig, msg, 'synth %d/%d, checksum >= 4096' % (lt, ot))
        continue
    # h = 25: all-ones leaf index and a 0101 pattern, so every index bit rises and falls
    qs = {9: [(1 << 25) - 1], 14: [0x0AAAAAA]}.get(lt)
    pub, sig, msg = synth([(lt, ot)], msg=rb(random.randint(0, 9)), qs=qs)
    add_sig(pub, sig, msg, 'synth %d/%d' % (lt, ot))
# leaf index extremes, message lengths 0..9 and a few blocks
pub, sig, msg = synth([(5, 2)], qs=[31]); add_sig(pub, sig, msg, 'q = 2^h - 1')
pub, sig, msg = synth([(5, 2)], qs=[0]); add_sig(pub, sig, msg, 'q = 0')
for ml in ([0, 1, 2, 3, 4, 5, 55, 56, 64, 200] if not QUICK else [0, 3]):
    pub, sig, msg = synth([(5, 2)], msg=rb(ml)); add_sig(pub, sig, msg, 'msg len %d' % ml)
# HSS: mixed types and n per level, the deepest hierarchy
pub, sig, msg = synth([(6, 2), (10, 5), (7, 3)]); add_sig(pub, sig, msg, 'HSS L3 mixed n')
if not QUICK:
    pub, sig, msg = synth([(5, 1), (10, 5), (5, 2), (10, 6), (5, 1), (10, 5), (5, 2), (10, 6)])
    add_sig(pub, sig, msg, 'HSS L8')
    pub, sig, msg = synth([(10, 5), (5, 1)]); add_sig(pub, sig, msg, 'HSS L2 24 -> 32')
    for k in range(2):
        pub, sig, msg = synth([(5, 1), (5, 2)]); add_sig(pub, sig, msg, 'HSS L2 32 -> 32')

# rejections
base = synth([(5, 2), (10, 6)])


def mut(name, f, b=base):
    add_sig(*b, name, mutate=f)


def flip(st, i, bit=0):
    st[i] ^= 1 << bit


ns = lambda st: len(st)
lv1 = 1 + 2 + 8 + 12 + 133 * 8 + 1 + 5 * 8           # first word of level 1 (its key has n = 24)
mut('message bit', lambda pk, st, mw: mw.__setitem__(0, (mw[0][0] ^ 1, mw[0][1], mw[0][2])))
mut('C bit', lambda pk, st, mw: flip(st, 3, 7))
mut('y bit lvl0', lambda pk, st, mw: flip(st, 1 + 2 + 8 + 12 + 40, 31))
mut('path bit lvl0', lambda pk, st, mw: flip(st, lv1 - 3, 5))
mut('signed key T bit', lambda pk, st, mw: flip(st, 1 + 2 + 8 + 10, 0))
mut('q bit lvl1', lambda pk, st, mw: flip(st, lv1, 0))
mut('root bit', lambda pk, st, mw: pk.__setitem__('T', bytes([pk['T'][0] ^ 0x80]) + pk['T'][1:]))
mut('Nspk', lambda pk, st, mw: st.__setitem__(0, 0))
mut('Nspk high', lambda pk, st, mw: st.__setitem__(0, 0x80000001))
mut('ots type lvl0', lambda pk, st, mw: st.__setitem__(2, 3))
mut('ots type lvl1', lambda pk, st, mw: st.__setitem__(lv1 + 1, 5))
mut('lms type lvl0', lambda pk, st, mw: st.__setitem__(lv1 - 41, 6))
mut('q >= 2^h', lambda pk, st, mw: st.__setitem__(1, 32))
mut('q high bit', lambda pk, st, mw: st.__setitem__(1, 0x80000000))
mut('spk lms type', lambda pk, st, mw: st.__setitem__(11, 15))
mut('spk ots type', lambda pk, st, mw: st.__setitem__(12, 0))
mut('spk ots type 9', lambda pk, st, mw: st.__setitem__(12, 9))
mut('spk mixed n', lambda pk, st, mw: st.__setitem__(12, 2))
mut('spk lms type 4', lambda pk, st, mw: st.__setitem__(11, 4))
mut('pk L 0', lambda pk, st, mw: pk.__setitem__('L', 0))
mut('pk L 5, Nspk 1', lambda pk, st, mw: pk.__setitem__('L', 5))
mut('pk types high bits', lambda pk, st, mw: (pk.__setitem__('lms', 0xFFFFFFF5), pk.__setitem__('ots', 0xFFFFFFF3)))
mut('pk L 9', lambda pk, st, mw: pk.__setitem__('L', 9))
mut('pk lms bad', lambda pk, st, mw: pk.__setitem__('lms', 0x105))
mut('pk ots bad', lambda pk, st, mw: pk.__setitem__('ots', 0x102))
mut('pk mixed n', lambda pk, st, mw: pk.__setitem__('ots', 6))
mut('message length', lambda pk, st, mw: mw.__setitem__(-1, (mw[-1][0], 1, mw[-1][2] - 1 if mw[-1][2] else 1)))
mut('m_nb 7', lambda pk, st, mw: mw.__setitem__(-1, (mw[-1][0], 1, 7)))

with open(sys.argv[1] if len(sys.argv) > 1 and not sys.argv[1].startswith('--') else 'tb/LMS_Verify_vec.hex', 'w') as f:
    for pk, st, mw, exp, name in cases:
        ok, code, lvl, used = exp
        T = pk['T'].ljust(32, b'\0')
        rec = [len(st), len(mw), ok << 8 | code << 4 | lvl, pk['L'], pk['lms'], pk['ots']]
        rec += M.words(pk['I']) + M.words(T) + st
        for d, last, nb in mw:
            rec += [d, last << 4 | nb]
        f.write('// %s\n' % name)
        f.write('\n'.join('%08x' % x for x in rec) + '\n')
    f.write('ffffffff\n')
print('%d cases, %d valid' % (len(cases), sum(c[3][0] for c in cases)))
