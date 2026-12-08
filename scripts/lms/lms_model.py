# SPDX-License-Identifier: Apache-2.0
"""LMS / HSS signature verification model (RFC 8554, NIST SP 800-208), the
SHA-256 parameter sets only (n = 32: SHA-256, n = 24: SHA-256/192).

Written from the RFC, independent of pyhsslms, which is used only as a
cross-check (check_pyhsslms.py). Also builds the LMS_Verify stream format:
each level of an HSS signature is reordered as

    q, LM-OTS type, C, <signed message>, y[0..p-1], LMS type, path[0..h-1]

with the signed message of level l < L-1 (the public key of level l+1) on the
signature stream and the message of the last level on the message port.
"""
import hashlib, os, struct

D_PBLC, D_MESG, D_LEAF, D_INTR = b'\x80\x80', b'\x81\x81', b'\x82\x82', b'\x83\x83'

# LM-OTS type -> (n, w, p, ls)
OTS = {1: (32, 1, 265, 7), 2: (32, 2, 133, 6), 3: (32, 4, 67, 4), 4: (32, 8, 34, 0),
       5: (24, 1, 200, 8), 6: (24, 2, 101, 6), 7: (24, 4, 51, 4), 8: (24, 8, 26, 0)}
# LMS type -> (n, h)
LMS = {5: (32, 5), 6: (32, 10), 7: (32, 15), 8: (32, 20), 9: (32, 25),
       10: (24, 5), 11: (24, 10), 12: (24, 15), 13: (24, 20), 14: (24, 25)}

u32 = lambda x: struct.pack('>I', x)
u16 = lambda x: struct.pack('>H', x)
u8 = lambda x: struct.pack('>B', x)


def H(data, n):
    return hashlib.sha256(data).digest()[:n]


def coef(S, i, w):
    return (S[(i * w) // 8] >> (8 - (w * (i % (8 // w)) + w))) & ((1 << w) - 1)


def cksm(Q, n, w, ls):
    s = 0
    for i in range(n * 8 // w):
        s += (1 << w) - 1 - coef(Q, i, w)
    return (s << ls) & 0xffff


def ots_pk_from_sig(ots_type, I, q, C, y, msg):
    """Kc of RFC 8554 algorithm 4b; y is the list of p chain values."""
    n, w, p, ls = OTS[ots_type]
    Q = H(I + u32(q) + D_MESG + C + msg, n)
    S = Q + u16(cksm(Q, n, w, ls))
    z = []
    for i in range(p):
        a = coef(S, i, w)
        t = y[i]
        for j in range(a, (1 << w) - 1):
            t = H(I + u32(q) + u16(i) + u8(j) + t, n)
        z.append(t)
    return H(I + u32(q) + D_PBLC + b''.join(z), n)


def lms_root(lms_type, I, q, Kc, path):
    n, h = LMS[lms_type]
    node = (1 << h) + q
    t = H(I + u32(node) + D_LEAF + Kc, n)
    for i in range(h):
        if node & 1:
            t = H(I + u32(node >> 1) + D_INTR + path[i] + t, n)
        else:
            t = H(I + u32(node >> 1) + D_INTR + t + path[i], n)
        node >>= 1
    return t


class Bad(Exception):
    pass


def parse_lms_pub(b):
    if len(b) < 8:
        raise Bad('short')
    lt, ot = struct.unpack('>II', b[:8])
    if lt not in LMS or ot not in OTS or LMS[lt][0] != OTS[ot][0]:
        raise Bad('type')
    n = LMS[lt][0]
    return dict(lms=lt, ots=ot, I=b[8:24], T=b[24:24 + n]), 24 + n


def parse_lms_sig(b, pub):
    """Parse one LMS signature of the public key pub; returns (fields, length)."""
    q, ot = struct.unpack('>II', b[:8])
    if ot != pub['ots']:
        raise Bad('ots')
    n, w, p, ls = OTS[ot]
    o = 8
    C = b[o:o + n]; o += n
    y = [b[o + i * n:o + (i + 1) * n] for i in range(p)]; o += p * n
    lt = struct.unpack('>I', b[o:o + 4])[0]; o += 4
    if lt != pub['lms']:
        raise Bad('lms')
    h = LMS[lt][1]
    if q >= (1 << h):
        raise Bad('q')
    path = [b[o + i * n:o + (i + 1) * n] for i in range(h)]; o += h * n
    return dict(q=q, C=C, y=y, path=path), o


def verify(pub, sig, msg):
    """HSS verify (L = 1 is plain LMS in HSS form). True / False."""
    try:
        L = struct.unpack('>I', pub[:4])[0]
        pk, _ = parse_lms_pub(pub[4:])
        nspk = struct.unpack('>I', sig[:4])[0]
        if not 1 <= L <= 8 or nspk != L - 1:
            return False
        o = 4
        for l in range(L):
            s, ln = parse_lms_sig(sig[o:], pk); o += ln
            if l < L - 1:
                nxt, ln = parse_lms_pub(sig[o:]); m = sig[o:o + ln]; o += ln
            else:
                m = msg
            Kc = ots_pk_from_sig(pk['ots'], pk['I'], s['q'], s['C'], s['y'], m)
            if lms_root(pk['lms'], pk['I'], s['q'], Kc, s['path']) != pk['T']:
                return False
            if l < L - 1:
                pk = nxt
        return o == len(sig)
    except (Bad, struct.error, KeyError):
        return False


def words(b):
    assert len(b) % 4 == 0
    return [struct.unpack('>I', b[i:i + 4])[0] for i in range(0, len(b), 4)]


def to_stream(pub, sig):
    """Reorder a well-formed HSS signature into the LMS_Verify signature
    stream (list of 32-bit words). Parses by the types in the signature
    itself, so it also works for signatures that fail verification."""
    out = [struct.unpack('>I', sig[:4])[0]]
    L = out[0] + 1
    pk, _ = parse_lms_pub(pub[4:])
    o = 4
    for l in range(L):
        q, ot = struct.unpack('>II', sig[o:o + 8])
        n, w, p, ls = OTS[ot]
        C = sig[o + 8:o + 8 + n]
        yb = sig[o + 8 + n:o + 8 + n + p * n]
        o2 = o + 8 + n + p * n
        lt = struct.unpack('>I', sig[o2:o2 + 4])[0]
        h = LMS[lt][1]
        pb = sig[o2 + 4:o2 + 4 + h * n]
        o = o2 + 4 + h * n
        out += words(u32(q) + u32(ot) + C)
        if l < L - 1:
            nxt, ln = parse_lms_pub(sig[o:])
            out += words(sig[o:o + ln]); o += ln
        out += words(yb) + words(u32(lt) + pb)
    return out


def msg_words(msg):
    """Message port words: big-endian, last word with its byte count (1..4,
    0 for an empty message)."""
    if not msg:
        return [(0, 1, 0)]
    r = []
    for i in range(0, len(msg), 4):
        c = msg[i:i + 4]
        r.append((int.from_bytes(c.ljust(4, b'\0'), 'big'), int(i + 4 >= len(msg)), len(c)))
    return r


def synth(levels, rnd=os.urandom, msg=None, qs=None):
    """A valid HSS (pub, sig, msg) for arbitrary parameters without a private
    key: random chain values and paths, the root computed from them.
    levels = list of (lms_type, ots_type)."""
    msg = rnd(37) if msg is None else msg
    L = len(levels)
    pubs, sigs = [], []
    # build bottom-up: the signed message of level l is pub[l+1]
    m = msg
    for l in reversed(range(L)):
        lt, ot = levels[l]
        n, w, p, ls = OTS[ot]
        h = LMS[lt][1]
        I = rnd(16)
        q = (int.from_bytes(rnd(4), 'big') % (1 << h)) if qs is None else qs[l]
        C = rnd(n)
        y = [rnd(n) for _ in range(p)]
        path = [rnd(n) for _ in range(h)]
        Kc = ots_pk_from_sig(ot, I, q, C, y, m)
        T = lms_root(lt, I, q, Kc, path)
        pubb = u32(lt) + u32(ot) + I + T
        sigb = u32(q) + u32(ot) + C + b''.join(y) + u32(lt) + b''.join(path)
        pubs.insert(0, pubb); sigs.insert(0, sigb)
        m = pubb
    sig = u32(L - 1)
    for l in range(L):
        sig += sigs[l]
        if l < L - 1:
            sig += pubs[l + 1]
    return u32(L) + pubs[0], sig, msg


def hw_verify(pk, stream, mwords):
    """What LMS_Verify_top reports for a public key (dict L, lms, ots, I, T),
    a signature stream and message port words: (ok, err_code, err_lvl,
    signature words taken)."""
    s = list(stream)
    pos = [0]

    def take():
        if pos[0] >= len(s):
            raise Bad('stream ran out')
        pos[0] += 1
        return s[pos[0] - 1]

    def val(n):
        b = b''.join(u32(take()) for _ in range(n // 4))
        return b
    L, lt, ot, I, T = pk['L'], pk['lms'], pk['ots'], pk['I'], pk['T']
    if not 1 <= L <= 8 or lt not in LMS or ot not in OTS or LMS[lt][0] != OTS[ot][0]:
        return 0, 1, 0, 0
    if take() != L - 1:
        return 0, 2, 0, pos[0]
    for l in range(L):
        n, h = LMS[lt]
        _, w, p, ls = OTS[ot]
        q = take()
        if q >> h:
            return 0, 5, l, pos[0]
        if take() != ot:
            return 0, 3, l, pos[0]
        C = val(n)
        if l < L - 1:
            a = take(); b = take()
            if a not in LMS or b not in OTS or LMS[a][0] != OTS[b][0]:
                return 0, 6, l, pos[0]
            n2 = LMS[a][0]
            xI = val(16); xT = val(n2)
            m = u32(a) + u32(b) + xI + xT
        else:
            m = b''
            for d, last, nb in mwords:
                m += u32(d)[:(min(nb, 4) if last else 4)]
                if last:
                    break
        y = [val(n) for _ in range(p)]
        Kc = ots_pk_from_sig(ot, I, q, C, y, m)
        if take() != lt:
            return 0, 4, l, pos[0]
        path = [val(n) for _ in range(h)]
        if lms_root(lt, I, q, Kc, path) != T[:n]:
            return 0, 7, l, pos[0]
        if l < L - 1:
            lt, ot, I, T = a, b, xI, xT
    return 1, 0, L - 1, pos[0]


def pk_dict(pub):
    L = struct.unpack('>I', pub[:4])[0]
    lt, ot = struct.unpack('>II', pub[4:12])
    n = LMS[lt][0] if lt in LMS else 32
    return dict(L=L, lms=lt, ots=ot, I=pub[12:28], T=pub[28:28 + n])
