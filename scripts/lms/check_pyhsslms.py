# SPDX-License-Identifier: Apache-2.0
"""Cross-check lms_model.verify against pyhsslms (pip install pyhsslms):
real key pairs and signatures for every SHA-256 LM-OTS type with small trees,
plus corrupted signatures; synthetic vectors checked with pyhsslms too."""
import os, random, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lms_model as M
import pyhsslms as P

bad = 0
for lt in (5, 10):
    for ot in ([1, 2, 3, 4] if lt == 5 else [5, 6, 7, 8]):
        for L in (1, 2):
            k = P.HssPrivateKey(levels=L, lms_type=M.u32(lt), lmots_type=M.u32(ot))
            pub = k.publicKey().serialize()
            for t in range(2):
                msg = os.urandom(random.randint(0, 80))
                sig = k.sign(msg)
                ok = M.verify(pub, sig, msg)
                ref = k.publicKey().verify(msg, sig)
                s2 = bytearray(sig); s2[random.randrange(len(sig))] ^= 1 << random.randrange(8)
                ok2 = M.verify(pub, bytes(s2), msg)
                ref2 = k.publicKey().verify(msg, bytes(s2))
                if not (ok and ref) or ok2 != ref2:
                    bad += 1
                    print('MISMATCH', lt, ot, L, ok, ref, ok2, ref2)
# synthetic vectors accepted by pyhsslms (same types at every level there)
for lt, ot in [(5, 4), (6, 3), (7, 4), (10, 8), (11, 7), (9, 4), (14, 8)]:
    pub, sig, msg = M.synth([(lt, ot)] * 2)
    ok = M.verify(pub, sig, msg)
    ref = P.HssPublicKey.deserialize(pub).verify(msg, sig)
    if not (ok and ref):
        bad += 1
        print('SYNTH MISMATCH', lt, ot, ok, ref)
print('pyhsslms cross-check', 'PASS' if bad == 0 else 'FAIL %d' % bad)
sys.exit(bad != 0)
