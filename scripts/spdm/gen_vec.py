#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Test vectors for SPDM_top from the reference model (spdm14_ref.py: SPDM 1.2
and 1.4 with ML-KEM sessions, secured messages and IDE_KM).

  python3 scripts/spdm/gen_vec.py tb/SPDM_vec.hex [--check]
  python3 scripts/spdm/gen_vec.py tb/SPDM_apb_vec.hex --apb [--check]

--apb writes the shorter scenario that tb/apb/SPDM_apb_func.svh runs through
the APB registers.

The file is a list of 32-bit words (hex, one per line) holding records
{op[31:24], arg[23:0]} followed by their data:
  0x01 CFG     ct_exp, asym_id, pset, cc_len, m_en, m_tcb, m_type, kem_en, ide_sid,
               ide_q (4 words)
  0x02 STORE   arg = {sel[16], n[15:0]}: word address, n data words
  0x03 KEYGEN  arg = {pset[13:12], err[8], clr[4], sel[0]}: 8 seed words (seed, or the
               sideload port when sel); err: refused with cmd_err; clr: clr
               is pulsed while KeyGen runs (no key afterwards)
  0x04 PK      arg = n: the n public-key words expected (arg bit 23: pk_open
               is refused with cmd_err, no words)
  0x05 REQ     arg = {clr_at[23:20], sec[19], drop[18], req_len[15:0]}, then {nrn[31:24],
               rsp_len[23:0]}, the nrn random words to supply, the request
               bytes and the expected response bytes (little-endian packed);
               clr_at 1: clr after half the request, 2: while the ML-DSA
               signature is computed, 3: after the first response byte (the
               response is then not checked, the model is cleared), 4: while
               ML-KEM Encaps runs (KEY_EXCHANGE); sec: the
               request is a secured message (rq_sec), the response must be one
               (rs_sec); drop: no response, rsp_drop
  0x06 CLR
  0x07 SLV     arg = sl_valid level for the next KEYGEN records
  0x08 KM      arg = {kind[9:8] (1 prog, 2 go, 3 stop), dir[6], sid[5:4], ks[3], sub[1:0]}
               (dir as the IDE_KM KeyDirection: 1 TX), then 8 key words for prog:
               the next IDE key port pulse
  0x09 SES     arg = session state (0 none, 1 handshake, 2 established), then the
               session ID
  0x00 END
--check verifies every signed response with ML-DSA Verify against the public
key and the transcript (slow).
"""
import copy, hashlib, hmac, os, random, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import spdm_ref as sr  # noqa: E402
import spdm14_ref as s4  # noqa: E402

ASYM_ID = 0x0A01_0004          # the ExtAsym entry programmed into asym_id


class Gen:
    def __init__(self, rnd, check):
        self.r = rnd
        self.check = check
        self.m = s4.Responder14()
        self.w = []
        self.ncase = 0
        self.sl_valid = 0
        self.asym = ASYM_ID

    def words(self, b):
        b = bytes(b) + bytes(-len(b) % 4)
        return [int.from_bytes(b[i:i + 4], "little") for i in range(0, len(b), 4)]

    def cfg(self, ct_exp=12, pset=0, cc_len=None, m_en=None, m_tcb=None, m_type=None, asym=None,
            kem_en=None, ide_ids=None, ide_regs=None):
        m = self.m
        if kem_en is not None:
            m.kem_en = kem_en
        if ide_ids is not None:
            m.ide_ids = list(ide_ids)
        if ide_regs is not None:
            m.ide_regs = list(ide_regs)
        m.ct_exp = ct_exp
        if asym is not None:
            self.asym = asym
        m.asym_id = self.asym
        if m_en is not None:
            m.m_en = m_en
        if m_tcb is not None:
            m.m_tcb = m_tcb
        if m_type is not None:
            m.m_type = list(m_type)
        cc = len(m.cc) if cc_len is None else cc_len
        self.cc_len = cc
        self.pset = pset
        self.w += [0x01 << 24, ct_exp, self.asym, pset, cc, m.m_en, m.m_tcb,
                   sum(t << (8 * i) for i, t in enumerate(m.m_type)), m.kem_en,
                   sum(t << (8 * i) for i, t in enumerate(m.ide_ids))] + list(m.ide_regs)

    def store_cc(self, cc, addr=0):
        ws = self.words(cc)
        self.w += [0x02 << 24 | len(ws), addr] + ws

    def set_cc(self, cc):
        self.cc_full = bytes(cc)
        self.store_cc(cc)

    def set_cc_len(self, n):
        self.m.cc = self.cc_full[:n]
        self.cfg(ct_exp=self.m.ct_exp, pset=self.pset, cc_len=n)

    def ses(self):
        s = self.m.ses
        self.w += [0x09 << 24 | (0 if s is None else 2 if s.established else 1), 0 if s is None else s.sid]

    def store_meas(self, i, val):
        self.m.m_val[i] = bytes(val)
        self.w += [0x02 << 24 | 1 << 16 | 12, 16 * i] + self.words(val)

    def keygen(self, pset, sel=0, clr=False, err=False, seed=None):
        seed = bytes(self.r.getrandbits(8) for _ in range(32)) if seed is None else seed
        self.w += [0x03 << 24 | (pset << 12) | (err << 8) | (clr << 4) | sel] + self.words(seed)
        if err or clr:
            if clr:
                self.m.clear()
            return
        pk = self.m.keygen(pset, seed)
        self.pk = pk
        ws = self.words(pk)
        self.w += [0x04 << 24 | len(ws)] + ws

    def slv(self, v):
        self.w += [0x07 << 24 | v]

    def clr(self):
        self.m.clear()
        self.w += [0x06 << 24]

    def req(self, q, clr_at=0, sec=False, rn_set=None):
        q = bytes(q)
        rn = []

        def nxt():
            v = self.r.getrandbits(32)
            v = (rn_set or {}).get(len(rn), v)           # a chosen random word (by index)
            rn.append(v)
            return v
        before = (self.m.vca, self.m.tm, self.m.tl)
        ev0 = len(self.m.events)
        if clr_at:
            # the model never answers: the random words it would use are given anyway
            m2 = s4.Responder14()
            m2.__dict__.update({k: v for k, v in self.m.__dict__.items()})
            m2.events = []
            try:
                m2.handle(q, nxt, sec)
            except Exception:
                pass
            self.m.clear()
            r = b""
            if clr_at == 1:
                rn = []
        else:
            r = self.m.handle(q, nxt, sec)
            if self.check and r and len(r) > 1000 and r[1] in (0x03, 0x60) and r[0] == 0x12:
                vca, tm, tl = before
                t = vca + (tm if r[1] == 0x03 else tl)
                ctx = sr.CTX_CHAL if r[1] == 0x03 else sr.CTX_MEAS
                assert sr.verify_challenge_auth(self.m.key[1], self.m.key[0], t, q, r, ctx), "signature check"
        drop = r is None
        r = r or b""
        self.w += [0x05 << 24 | clr_at << 20 | sec << 19 | drop << 18 | len(q), len(rn) << 24 | len(r)] + rn \
            + self.words(q) + self.words(r)
        for e in self.m.events[ev0:]:
            kind = {"prog": 1, "go": 2, "stop": 3}[e[0]]
            _, st, dirn, ks, sub = e[:5]
            self.w += [0x08 << 24 | kind << 8 | dirn << 6 | st << 4 | ks << 3 | sub]
            if kind == 1:
                self.w += self.words(e[5])
        self.ncase += 1
        return r

    # ---------------- secured messages (the requester side) ----------------
    def sec(self, msg, seq_d=0, sid=None, tamper=None, raw=None):
        """Send msg in a secured message with the session's request key (tamper: flip a byte)."""
        s = self.m.ses
        if raw is not None:
            rec = raw
        elif s is None:
            rec = s4.seal(bytes(32), bytes(12), 0, 0x12345678 if sid is None else sid, bytes(msg))
        else:
            sid_v = s.sid if sid is None else sid
            rec = bytearray(s4.seal(s.req_key, s.req_iv, s.req_seq + seq_d, sid_v, bytes(msg)))
            if tamper is not None:
                rec[tamper] ^= 0x01
            rec = bytes(rec)
        return self.req(rec, sec=True)

    def finish(self, bad=False, opaque=b"", hdr=None):
        s = self.m.ses
        f = (bytes([0x14, 0xE5, 0, 0]) if hdr is None else hdr) + sr.u16(len(opaque)) + opaque
        vd = hmac.new(s.req_fin, sr.sha3(self.m.vca + self.m.th + f), hashlib.sha3_384).digest()
        if bad:
            vd = bytes([vd[0] ^ 0x80]) + vd[1:]
        out = self.sec(f + vd)
        if self.m.ses is not None and self.m.ses.established:     # master secret bits seen so far
            self.ms_or = getattr(self, "ms_or", 0) | int.from_bytes(self.m.ses.ms, "little")
        return out

    def vca(self, dts=0x2000, ext=None, base_hash=sr.BASE_HASH_SHA3_384, meas_spec=1):
        ext = (self.asym,) if ext is None else ext
        self.req(sr.get_version())
        self.req(sr.get_capabilities(dts=dts))
        self.req(sr.negotiate_algorithms(ext_asym=ext, base_hash=base_hash, meas_spec=meas_spec))

# ---------------- SPDM 1.4 request builders ----------------
F14 = 0x0000F6C6                       # requester flags: ENCRYPT, MAC and KEY_EX among them
TABS = ((3, 0x20, 0x0002), (5, 0x20, 0x0001), (7, 0x20, 0x0007))


def cap14(dts=0x4000, msz=None, flags=F14, ct=0):
    return sr.get_capabilities(dts=dts, msz=msz, ct=ct, flags=flags, ver=0x14)


def neg14(tabs=TABS, pqc=0x7, base_hash=sr.BASE_HASH_SHA3_384, meas_spec=1, other=2, ext_asym=(),
          ext_hash=(), length=None, nt=None, extra=b""):
    body = bytes([meas_spec, other]) + sr.u32(0x80) + sr.u32(base_hash) + sr.u32(pqc) + bytes(8)
    body += bytes([len(ext_asym), len(ext_hash), 0, 0])
    body += b"".join(sr.u32(x) for x in ext_asym) + b"".join(sr.u32(x) for x in ext_hash)
    for t in tabs:
        body += bytes([t[0], t[1]]) + sr.u16(t[2]) + b"".join(sr.u32(x) for x in t[3:])
    body += extra
    n = 6 + len(body)
    return bytes([0x14, 0xE3, len(tabs) if nt is None else nt, 0]) + sr.u16(n if length is None else length) + body


def opq(versions=(0x1000, 0x1100, 0x1200), pre=(), post=(), n_el=None, sm_ver=1, sm_id=1, cnt=None):
    """Opaque data, format 1: elements (id, vendor, data); the secured message versions element."""
    def el(eid, vendor, data):
        e = bytes([eid, len(vendor)]) + vendor + sr.u16(len(data)) + data
        return e + bytes(-len(e) % 4)
    sm = bytes([sm_ver, sm_id, len(versions) if cnt is None else cnt]) + b"".join(sr.u16(v) for v in versions)
    els = [el(*e) for e in pre] + [el(0, b"", sm)] + [el(*e) for e in post]
    return bytes([len(els) if n_el is None else n_el, 0, 0, 0]) + b"".join(els)


def kex(ek, p1=0, p2=0, req_id=0x1234, op=None, on=None, policy=0, rand=bytes(range(32))):
    op = opq() if op is None else op
    return bytes([0x14, 0xE4, p1, p2]) + sr.u16(req_id) + bytes([policy, 0]) + rand + ek \
        + sr.u16(len(op) if on is None else on) + op


def vdm(obj, std=3, vlen=2, vid=1, plen=None, proto=0, p1=0):
    pl = bytes([proto]) + obj
    return bytes([0x14, 0xFE, p1, 0]) + sr.u16(std) + bytes([vlen]) + sr.u16(vid) \
        + sr.u16(len(pl) if plen is None else plen) + pl


def kprog(sid, kss, port=0, key=None, ln=None):
    key = bytes(range(32)) if key is None else key
    o = bytes([0x02, 0, 0, sid, 0, kss, port]) + key + bytes(range(0xA0, 0xA8))
    return o if ln is None else o[:ln]


def kgo(sid, kss, port=0, stop=False):
    return bytes([0x05 if stop else 0x04, 0, 0, sid, 0, kss, port])


def kem_keys(r, ks):
    p = s4.kem.PARAMS[s4.KEM_SETS[ks]]
    d = bytes(r.getrandbits(8) for _ in range(32))
    z = bytes(r.getrandbits(8) for _ in range(32))
    return s4.kem.keygen(d, z, p)


def kex_at(g, ek, res, rand, p1s=(0, 1)):
    """KEY_EXCHANGE whose session transcript up to the signature (VCA, Hash(chain), the request,
    the response before the signature) is res bytes past a 104-byte SHA3-384 block: the opaque
    data is padded, with or without the measurement summary."""
    ctn = s4.KEM_CT[g.m.kem_set()]
    for p1 in p1s:
        for base in (opq(versions=(0x1200,)), opq()):
            n = len(g.m.vca) + 48 + 42 + len(ek) + len(base) + 40 + ctn + (48 if p1 else 0) + 14
            pad = (res - n) % 104
            if len(base) + pad <= 86:
                return kex(ek, p1=p1, op=base + bytes(pad), rand=rand)
    raise AssertionError("no padding fits")


def scenario14(g, cc):
    """SPDM 1.4: negotiation, attestation changes, ML-KEM sessions, secured messages, IDE_KM."""
    r = g.r
    nonce = lambda: bytes(r.getrandbits(8) for _ in range(32))
    rc = lambda: bytes(r.getrandbits(8) for _ in range(8))
    g.slv(0)
    g.cfg(ct_exp=7, pset=1, m_en=0b1011, m_tcb=0b0011, m_type=[0x00, 0x01, 0x02, 0x83], kem_en=0b111,
          ide_ids=[0x10, 0x22, 0x33, 0x10], ide_regs=[0x11223344, 0x55667788, 0x99AABBCC, 0xDDEEFF00])
    g.keygen(1)
    g.set_cc(cc)
    g.set_cc_len(len(cc))
    ek768, _ = kem_keys(r, 1)
    # ---- before the connection ----
    g.req(kex(ek768)[:100])                            # KEY_EXCHANGE: unexpected (conn 0)
    g.req(bytes([0x14, 0xEC, 0, 0]))                    # END_SESSION: unexpected
    g.req(sr.get_version())
    g.req(bytes([0x14, 0xE5, 0, 0]))                    # FINISH at conn 1: unexpected
    g.req(bytes([0x12, 0xE4, 0, 0]))                    # KEY_EXCHANGE at 1.2: unsupported
    g.req(bytes([0x12, 0xE5, 0, 0]))                    # FINISH at 1.2: unsupported
    g.req(bytes([0x14, 0x81, 0, 0]) + bytes(2100))      # over 2047 bytes: the byte count saturates
    g.req(bytes([0x13, 0xE1, 0, 0]))                    # 1.3: version mismatch
    # ---- GET_CAPABILITIES 1.4 ----
    g.req(cap14(dts=0x4000, msz=0x8000))                # MaxSPDMmsgSize != DataTransferSize, no CHUNK_CAP
    g.req(cap14(dts=0x4000, msz=0x3FFF))
    g.req(cap14()[:16])
    g.req(cap14(dts=0x4000, msz=0x8000, flags=F14 | 1 << 17))   # CHUNK_CAP: accepted
    g.req(sr.get_capabilities())                        # 1.2 request on a 1.4 connection
    g.req(bytes([0x12, 0xE4, 0, 0]))                    # 1.2 KEY_EXCHANGE on 1.4: version mismatch
    # ---- NEGOTIATE_ALGORITHMS 1.4: malformed ----
    g.req(neg14()[:30])
    g.req(neg14(length=60))
    g.req(neg14(tabs=((1, 0x20, 1),)))                  # type below 2
    g.req(neg14(tabs=((8, 0x20, 1),)))                  # type above 7
    g.req(neg14(tabs=((5, 0x20, 1), (3, 0x20, 2))))     # not ascending
    g.req(neg14(tabs=((3, 0x20, 2), (3, 0x20, 2))))     # repeated
    g.req(neg14(tabs=((3, 0x10, 2),)))                  # fixed algorithm count 1
    g.req(neg14(tabs=((3, 0x30, 2),)))
    g.req(neg14(nt=4))                                  # one table more than sent
    g.req(neg14(tabs=((3, 0x22, 2, 7, 8), (7, 0x20, 2)), extra=b""))   # external entries in a table
    g.req(neg14(tabs=((3, 0x2F, 2) + tuple(range(15)), (7, 0x2F, 2) + tuple(range(15)))))  # over 20 external
    g.req(neg14(tabs=((3, 0x21, 2),)))                  # external entry missing
    g.req(neg14(extra=bytes(4)))                        # bytes after the tables
    g.req(neg14(ext_asym=(1,) * 10, ext_hash=(2,) * 10, tabs=((3, 0x21, 2, 9),)))   # 21 entries
    g.req(neg14(ext_asym=(1,) * 21, tabs=()))
    g.req(neg14(tabs=((2, 0x20, 0x10), (3, 0x20, 2), (4, 0x20, 0x80), (5, 0x20, 1), (6, 0x20, 4), (7, 0x20, 7))) + bytes(1))
    g.req(sr.get_version())
    g.req(cap14(dts=4700, msz=4700))
    g.req(neg14(tabs=(), base_hash=0, pqc=0))           # no tables, no SHA3-384, no ML-DSA
    g.req(sr.get_digests(ver=0x14))                     # unexpected: no hash
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(tabs=((2, 0x20, 0), (3, 0x20, 2), (4, 0x20, 0), (6, 0x20, 0), (7, 0x20, 2))))
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(tabs=((2, 0x20, 0x10), (3, 0x20, 2), (4, 0x20, 0x80), (5, 0x20, 1), (6, 0x20, 4), (7, 0x20, 7))))
    g.req(sr.get_version())
    g.req(cap14())
    # ---- 1.4 connection without a session (no KEM table) ----
    g.req(neg14(tabs=((3, 0x20, 2), (5, 0x20, 1)), pqc=0b010, other=0))
    g.req(neg14())                                      # unexpected now
    g.req(kex(ek768))                                   # no KEM: over 128 bytes, InvalidRequest
    g.req(kex(ek768)[:60])                              # no KEM: unsupported
    g.req(bytes([0x14, 0xE5, 0, 0]))                    # FINISH plain: SessionRequired
    g.req(bytes([0x14, 0xEC, 0, 0]))
    g.req(vdm(bytes([0, 0, 0])))
    # attestation at 1.4
    g.req(sr.get_digests(ver=0x14))
    g.req(sr.get_digests(ver=0x12))                     # version mismatch
    g.req(sr.get_certificate(0, 200, ver=0x14))
    g.req(bytes([0x14, 0x82, 0, 1]) + sr.u16(0) + sr.u16(100))    # SlotSizeRequested
    g.req(bytes([0x14, 0x82, 0x80, 0]) + sr.u16(0) + sr.u16(100))  # LargeCertChain: invalid
    g.req(sr.get_certificate(0, 4, slot=1, ver=0x14))
    g.req(sr.challenge(nonce(), mtype=0xFF, ver=0x14) + rc())
    g.req(sr.challenge(nonce(), mtype=1, ver=0x14) + rc())
    g.req(sr.challenge(nonce(), ver=0x14))              # RequesterContext missing
    g.req(sr.get_measurements(0, ver=0x14) + rc())
    g.req(sr.get_measurements(0xFF, ver=0x14) + rc())
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce(), ver=0x14) + rc())
    g.req(sr.get_measurements(1, sig=True, nonce=nonce(), ver=0x14))    # RequesterContext missing
    g.req(sr.get_measurements(2, ver=0x14))
    # ---- with sessions: CAP without KEY_EX_CAP, then with ----
    g.req(sr.get_version())
    g.req(cap14(flags=F14 & ~(1 << 9)))
    g.req(neg14())
    g.req(kex(ek768))                                   # requester has no KEY_EX_CAP: unsupported
    for fl in (F14 & ~(1 << 6), F14 & ~(1 << 7)):
        g.req(sr.get_version())
        g.req(cap14(flags=fl))
        g.req(neg14())
        g.req(kex(ek768)[:80])
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(other=0))                               # no opaque format 1
    g.req(kex(ek768)[:80])
    for tabs in (((3, 0x20, 1), (5, 0x20, 1), (7, 0x20, 2)), ((3, 0x20, 2), (5, 0x20, 2), (7, 0x20, 2)),
                 ((3, 0x20, 2), (5, 0x20, 1), (7, 0x20, 0x38)), ((3, 0x20, 2), (7, 0x20, 2))):
        g.req(sr.get_version())
        g.req(cap14())
        g.req(neg14(tabs=tabs))
        g.req(kex(ek768)[:80])
    # KEM choice: the largest common set
    for en, sup in ((0b111, 0b001), (0b111, 0b011), (0b001, 0b110), (0b110, 0b011)):
        g.cfg(ct_exp=7, pset=1, kem_en=en)
        g.req(sr.get_version())
        g.req(cap14())
        g.req(neg14(tabs=((3, 0x20, 2), (5, 0x20, 1), (7, 0x20, sup))))
    # ---- KEY_EXCHANGE errors (ML-KEM-768) ----
    def kx(q):
        g.req(q)
        if g.m.ses is not None:                         # a valid variant: start again without the session
            g.req(sr.get_version())
            g.req(cap14())
            g.req(neg14())
    g.cfg(ct_exp=7, pset=1, kem_en=0b010)
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14())
    ek = ek768
    kx(kex(ek)[:40])                                 # no key: short
    kx(kex(ek)[:41])
    kx(kex(ek)[:900])
    kx(kex(ek, on=40))                               # OpaqueDataLength wrong
    kx(kex(ek) + bytes(1))
    kx(kex(ek, p1=2))
    kx(kex(ek, p2=1))
    kx(kex(ek, op=opq()[:3]))                        # opaque data too short
    kx(kex(ek, op=bytes(4)))                         # no element
    kx(kex(ek, op=opq(versions=(0x1300, 0x0F00))))   # no common version
    kx(kex(ek, op=opq(sm_ver=2)))
    kx(kex(ek, op=opq(sm_id=0)))
    kx(kex(ek, op=opq(cnt=4)))                       # count does not match the length
    kx(kex(ek, op=opq(cnt=0, versions=())))
    kx(kex(ek, op=opq(n_el=0)))                      # no elements claimed
    kx(kex(ek, op=opq()[:-5]))                       # truncated element
    kx(kex(ek, op=opq(pre=((1, b"", b"\x01\x02\x03"),))))     # another element first
    kx(kex(ek, op=opq(pre=((0, b"\x05\x06", bytes(3)),))))     # vendor ID present
    kx(kex(ek, op=opq(pre=((0, b"", bytes([1, 1])),))))         # too short to be the element
    kx(kex(ek, op=opq(pre=((0, b"", bytes(9)),), post=((7, b"", bytes(5)),))))
    kx(kex(ek, op=opq(pre=((1, b"", bytes(30)),))))     # the versions element at byte 40
    kx(kex(ek, op=opq(pre=((1, b"", bytes(60)),))))     # ... at byte 68
    kx(kex(ek, op=opq(versions=(0x1240, 0x1000, 0x1001, 0x1100, 0x1200))))
    kx(kex(ek, op=opq(versions=(0x1000,) * 16 + (0x1200,))))
    kx(kex(ek, op=opq(versions=(0x1000,) * 8 + (0x1100,))))
    kx(kex(ek, op=bytes([1, 0, 0, 0, 0, 0xFF]) + bytes(4)))   # vendor length 255
    kx(kex(ek) + bytes(1000))                        # over 2047 bytes while the key streams
    kx(kex(ek, op=bytes([3, 0, 0, 0, 0, 0, 0xFF, 0])))   # element length past the end
    kx(kex(ek, op=bytes([1, 0, 0, 0, 0, 0xF0])))     # vendor length past the end
    kx(kex(ek, op=bytes([1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])))
    kx(kex(ek, op=opq(versions=tuple(range(0x2000, 0x2028)))))  # long version list: tail overflow
    kx(kex(ek, op=opq(versions=(0x1000,) * 33 + (0x1100,))))
    bad = bytearray(ek)
    bad[0], bad[1] = 0xFF, 0x0F                         # coefficient 4095
    kx(kex(bytes(bad)))                              # Unspecified
    bad = bytearray(ek)
    bad[1151], bad[1150] = 0xD0, 0x10                   # last coefficient 3329 (high nibble of byte 1150)
    kx(kex(bytes(bad)))
    g.set_cc_len(0)
    g.req(kex(ek))                                      # no certificate chain
    g.set_cc_len(len(cc))
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(meas_spec=0))
    g.req(kex(ek, p1=1))                                # measurement summary without measurements
    g.req(sr.get_version())
    g.req(cap14(dts=4500))
    g.req(neg14())
    g.req(kex(ek, p1=0xFF))                             # 4547 > 4500: too large
    # ---- a session: ML-KEM-768, ML-DSA-65 ----
    g.req(kex(ek, op=opq(versions=(0x1100, 0x1000))))   # fits without the summary (DSP0277 1.1)
    g.ses()
    g.req(kex(ek))                                      # one session at a time
    g.req(bytes([0x14, 0xE5, 0, 0]))                    # FINISH plain
    g.sec(bytes([0x14, 0xEC, 0, 0]))                    # handshake: END_SESSION unexpected
    g.sec(bytes([0x12, 0xE5, 0, 0]))                    # version mismatch
    g.sec(bytes([0x14, 0xE5]))                          # short
    g.sec(bytes([0x14, 0xE5, 0, 0, 0]))
    g.sec(bytes([0x14, 0xE5, 1, 0]) + bytes(50))        # FINISH Param1 (signature requested)
    g.sec(bytes([0x14, 0xE5, 0, 1]) + bytes(50))
    g.sec(bytes([0x14, 0xE5, 0, 0, 4, 0]) + bytes(48))  # OpaqueDataLength wrong
    g.sec(bytes([0x14, 0xE5, 0, 0, 0xFF, 0xFF]) + bytes(48))
    g.sec(bytes([0x14, 0xE5, 0, 0]), sid=0x5555AAAA)     # another session: dropped
    g.finish(opaque=bytes(8))                           # handshake keys, FINISH with opaque data
    g.ses()
    g.sec(bytes([0x14, 0xE5, 0, 0]))                    # FINISH again: unexpected
    g.sec(bytes([0x14, 0xE4, 0, 0]))                    # KEY_EXCHANGE in the session
    g.sec(bytes([0x14, 0x81, 0, 0]))                    # attestation in the session: unsupported
    g.sec(bytes([0x14, 0x60, 0, 0]))
    g.sec(bytes([0x13, 0xEC, 0, 0]))
    g.sec(bytes([0x14, 0xEC]))                          # short
    g.sec(bytes([0x14, 0xEC, 0, 0, 0]))                 # END_SESSION length
    # IDE_KM
    g.sec(vdm(bytes([0x00, 0x00, 0x00])))               # QUERY
    g.sec(vdm(bytes([0x00, 0x00, 0x01])))               # port 1
    g.sec(vdm(bytes([0x00, 0x00])))
    g.sec(vdm(kprog(0x22, 0x02)))                       # stream 1, TX, key set 0, PR
    g.sec(vdm(kprog(0x33, 0x23, key=bytes(range(0xFF, 0xDF, -1)))))   # stream 2, TX, key set 1, CPL
    g.sec(vdm(kprog(0x10, 0x11)))                       # stream 0 (first of two), RX, key set 1, NPR
    g.sec(vdm(kprog(0x10, 0x02, port=1)))               # port: status 2
    g.sec(vdm(kprog(0x44, 0x02)))                       # no such stream: status 3
    g.sec(vdm(kprog(0x22, 0x32)))                       # sub-stream 3
    g.sec(vdm(kprog(0x22, 0x06)))                       # reserved bits
    g.sec(vdm(kprog(0x22, 0x82)))
    g.sec(vdm(kprog(0x22, 0x0A)))
    g.sec(vdm(kprog(0x22, 0x02, ln=46)))                # short object
    g.sec(vdm(kgo(0x22, 0x02)))
    g.sec(vdm(kgo(0x33, 0x21, stop=True)))
    g.sec(vdm(kgo(0x10, 0x10)))
    g.sec(vdm(kgo(0x22, 0x02, port=2)))                 # acknowledged, nothing done
    g.sec(vdm(kgo(0x44, 0x02, stop=True)))
    g.sec(vdm(kgo(0x22, 0x42)))
    g.sec(vdm(kgo(0x22, 0x8E, stop=True)))
    g.sec(vdm(kgo(0x22, 0x02)[:6]))
    g.sec(vdm(bytes([0x01, 0, 0])))                     # a response object
    g.sec(vdm(bytes([0x07]) + bytes(6)))
    g.sec(vdm(bytes([0, 0, 0]), std=4))
    g.sec(vdm(bytes([0, 0, 0]), vlen=1))
    g.sec(vdm(bytes([0, 0, 0]), vid=2))
    g.sec(vdm(bytes([0, 0, 0]), plen=3))
    g.sec(vdm(bytes([0, 0, 0]), proto=1))
    g.sec(vdm(bytes([0, 0, 0]), p1=0x80))
    g.sec(vdm(b"")[:12])
    g.sec(vdm(b"")[:10])
    # records that fail: the session ends with DecryptError
    g.sec(bytes([0x14, 0xEC, 0, 0]), seq_d=1)           # wrong sequence number
    g.ses()
    g.sec(bytes([0x14, 0xEC, 0, 0]))                    # no session: dropped
    # ---- ML-KEM-1024, measurement summary, DSP0277 1.2, ML-DSA-87 ----
    g.cfg(ct_exp=7, pset=2, kem_en=0b111)
    g.keygen(2)
    g.req(sr.get_version())
    g.req(cap14(dts=0xFFFF))
    g.req(neg14(pqc=0b100))
    ek1024, _ = kem_keys(r, 2)
    g.req(kex(ek1024, p1=0xFF, req_id=0xFFFF, policy=1, rand=nonce()))
    g.ses()
    g.sec(bytes([0x14, 0xEC, 0, 0]), tamper=5)          # header changed: MAC fails
    g.ses()
    g.req(kex(ek1024, p1=1, req_id=0x0001, op=opq(versions=(0x1200, 0x1100, 0x1000)), rand=nonce()))
    g.finish(bad=True)                                  # RequesterVerifyData wrong
    g.ses()
    g.req(kex(ek1024, p1=0, req_id=0xA5A5, rand=nonce()))
    g.sec(b"", raw=s4.seal(g.m.ses.req_key, g.m.ses.req_iv, 0, g.m.ses.sid, b"")[:4])   # 4 bytes
    g.ses()
    g.req(kex(ek1024, rand=nonce()))
    g.sec(b"", raw=s4.seal(g.m.ses.req_key, g.m.ses.req_iv, 0, g.m.ses.sid, bytes(130)))  # 154 bytes
    g.req(kex(ek1024, rand=nonce()))
    s = g.m.ses
    rec = bytearray(s4.seal(s.req_key, s.req_iv, 0, s.sid, bytes([0x14, 0xEC, 0, 0])))
    g.sec(b"", raw=bytes(rec[:4]) + sr.u16(len(rec) - 5) + bytes(rec[6:]))   # Length field wrong
    g.req(kex(ek1024, rand=nonce()))
    pt = sr.u16(0) + bytes(4)                           # AppDataLength 0
    s = g.m.ses
    hdr = sr.u32(s.sid) + sr.u16(len(pt) + 16)
    g.sec(b"", raw=hdr + s4.AESGCM(s.req_key).encrypt(s4.iv_of(s.req_iv, 0), pt, hdr))
    g.req(kex(ek1024, rand=nonce()))
    pt = sr.u16(4) + bytes([0x14, 0xE5, 0, 0]) + bytes(3)   # padding after the message
    s = g.m.ses
    hdr = sr.u32(s.sid) + sr.u16(len(pt) + 16)
    g.sec(b"", raw=hdr + s4.AESGCM(s.req_key).encrypt(s4.iv_of(s.req_iv, 0), pt, hdr))
    g.finish()
    g.sec(vdm(kprog(0x10, 0x00, key=bytes([0xFF] * 32))))
    g.sec(vdm(bytes([0x00, 0x00, 0x00])))
    g.req(sr.get_version())                             # GET_VERSION ends the session
    g.ses()
    g.sec(bytes([0x14, 0xEC, 0, 0]), raw=bytes(30))     # dropped
    g.cfg(ct_exp=7, pset=2, ide_ids=[0xFF] * 4)
    # ---- ML-KEM-512, ML-DSA-44, END_SESSION ----
    g.cfg(ct_exp=7, pset=0, kem_en=0b001, ide_ids=[1, 2, 3, 4], ide_regs=[0xFFFFFFFF] * 4)
    g.keygen(0)
    g.req(cap14())
    g.req(neg14(pqc=0b001))
    ek512, _ = kem_keys(r, 0)
    g.req(kex(ek512, p1=1, op=opq(versions=(0x1000,)), rand=nonce()))
    g.finish()
    g.sec(vdm(bytes([0x00, 0x00, 0x00])))
    g.sec(vdm(kprog(4, 0x21)))
    g.sec(vdm(kgo(4, 0x21, stop=True)))
    g.sec(bytes([0x14, 0xEC, 1, 0]))                    # END_SESSION
    g.ses()
    # sessions whose transcript reaches a SHA3 block (104 bytes) end at a handshake step:
    # A after the bytes before the signature, then before RequesterVerifyData;
    # B after the signature, then inside a 128-byte FINISH
    g.req(kex_at(g, ek512, 0, nonce()))
    t = len(g.m.vca) + len(g.m.th)
    on = -(t + 6) % 104
    assert on <= 74, on
    g.finish(opaque=bytes(range(on)))
    g.ses()
    g.sec(bytes([0x14, 0xEC, 0, 0]))
    g.ses()
    g.req(kex_at(g, ek512, -2420 % 104, nonce()))      # ML-DSA-44: 2420-byte signature
    t = len(g.m.vca) + len(g.m.th)
    assert 0 < -t % 104 < 80, t % 104
    g.finish(opaque=bytes(range(74)))                   # a 128-byte message: a 152-byte record
    g.ses()
    g.sec(bytes([0x14, 0xEC, 0, 0]))
    g.ses()
    # C: a block ends inside RequesterVerifyData; its key is picked so that every
    # master secret bit the earlier sessions left at 0 is 1 here (toggle coverage)
    rc = nonce()
    g2, mk, enc = copy.deepcopy(g), [], s4.kem.encaps
    s4.kem.encaps = lambda ek, m, p: (mk.append(m), enc(ek, m, p))[1]
    g2.req(kex(ek512, rand=rc))                          # only to learn the Encaps randomness m
    s4.kem.encaps = enc
    for i in range(1 << 16):
        ekc, _ = kem_keys(random.Random(70000 + i), 0)
        ss = s4.kem.G(mk[0] + s4.kem.H(ekc))[0]
        hs = s4.hkdf_extract(bytes(s4.H), ss)
        salt1 = s4.hkdf_expand(hs, s4.bin_concat(b"derived", s4.H), s4.H)
        if (int.from_bytes(s4.hkdf_extract(salt1, bytes(s4.H)), "little") | g.ms_or) == (1 << 384) - 1:
            break
    else:
        raise SystemExit("no key found for session C")
    g.req(kex(ekc, rand=rc))
    t = len(g.m.vca) + len(g.m.th)
    on = next(o for o in range(75) if 57 <= (t + 6 + o) % 104 <= 100)
    g.finish(opaque=bytes(on))
    assert g.ms_or == (1 << 384) - 1
    g.ses()
    g.req(kex(ek512, rand=nonce()))                     # still one session
    g.clr()                                             # clr ends it
    g.ses()
    g.keygen(0)
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(pqc=0b001))
    g.req(kex(ek512, rand=nonce()), clr_at=2)            # clr while the signature is computed
    g.ses()
    g.keygen(0)
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(pqc=0b001))
    g.req(kex(ek512, rand=nonce()), clr_at=1)            # clr while the key streams in
    g.ses()
    g.keygen(0)
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(pqc=0b001))
    g.req(kex(ek512, rand=nonce()), clr_at=4)            # clr while ML-KEM Encaps runs
    g.ses()


def main_apb(out, check):
    g = Gen(random.Random(20261101), check)
    r = g.r
    nonce = lambda: bytes(r.getrandbits(8) for _ in range(32))
    body = bytes(r.getrandbits(8) for _ in range(250))
    cc = sr.u16(4 + 48 + len(body)) + bytes(2) + sr.sha3(body) + body
    g.cfg(ct_exp=0x5A, pset=0, cc_len=0, m_en=0b1111, m_tcb=0b0101, m_type=[0xA5, 0x5A, 0xFF, 0x00], asym=0xFFFF_FFFF)
    g.set_cc(cc)
    for i in range(4):
        g.store_meas(i, bytes(r.getrandbits(8) for _ in range(48)))
    g.m.cc = b""
    g.keygen(3, err=True)
    g.keygen(0)
    g.set_cc_len(len(cc))
    g.req(sr.get_digests())                            # UnexpectedRequest
    g.req(sr.get_version(0x11))                        # VersionMismatch
    g.vca()
    g.req(bytes([0x12, 0xFF, 0, 0]))                   # UnsupportedRequest
    g.req(sr.get_digests())
    g.req(sr.get_certificate(0, 100))
    g.req(sr.get_certificate(100, 1000))
    g.req(sr.challenge(nonce(), mtype=0xFF))
    g.req(sr.get_measurements(0))
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce()))
    g.vca(dts=42)
    g.req(sr.get_digests())                            # ResponseTooLarge
    g.slv(1)
    g.keygen(0, sel=1, seed=bytes([0xFF] * 32))       # every sideload seed bit
    g.cfg(ct_exp=0xA5, pset=2, asym=0)
    g.keygen(2, sel=1)
    g.cfg(ct_exp=0xA5, pset=1)
    g.keygen(1)
    g.slv(0)
    big = bytes(r.getrandbits(8) for _ in range(16384))
    g.set_cc(big)
    g.set_cc_len(16384)
    g.vca()
    g.req(sr.get_digests())
    # SPDM 1.4: an ML-KEM-1024 session with ML-DSA-65, IDE_KM, END_SESSION, a dropped record
    g.cfg(ct_exp=0xA5, pset=1, kem_en=0b101, ide_ids=[0x5A, 0xA5, 0xFF, 0x00],
          ide_regs=[0xFFFFFFFF, 0x00000000, 0xA5A5A5A5, 0x5A5A5A5A])
    g.req(sr.get_version())
    g.req(cap14())
    g.req(neg14(pqc=0b010))
    ek, _ = kem_keys(r, 2)
    g.req(kex(ek, p1=0xFF, rand=nonce()))
    g.ses()
    g.finish()
    g.ses()
    g.sec(vdm(bytes([0x00, 0x00, 0x00])))
    key = nonce()
    g.sec(vdm(kprog(0xA5, 0x13, key=key)))
    g.sec(vdm(kprog(0xA5, 0x13, key=bytes(b ^ 0xFF for b in key))))   # every key bit both ways
    g.sec(vdm(kprog(0xA5, 0x13, key=bytes(32))))
    g.sec(vdm(kgo(0xA5, 0x13)))
    g.sec(vdm(kgo(0xFF, 0x00, stop=True)))
    sid1 = g.m.ses.sid
    g.sec(bytes([0x14, 0xEC, 0, 0]))
    g.ses()
    g.sec(bytes([0x14, 0xEC, 0, 0]))                    # no session: dropped
    # a second session whose ID has every bit the first one left clear
    g.req(kex(ek, p1=0, req_id=~sid1 & 0xFFFF, rand=nonce()), rn_set={24: ~sid1 >> 16 & 0xFFFF})
    assert g.m.ses.sid == ~sid1 & 0xFFFFFFFF, hex(g.m.ses.sid)
    g.ses()
    g.finish()
    g.ses()
    g.clr()
    g.m.cc = b""
    g.cfg(ct_exp=0, pset=0, cc_len=0, m_en=0, m_tcb=0, m_type=[0, 0, 0, 0], asym=0, kem_en=0,
          ide_ids=[0, 0, 0, 0], ide_regs=[0, 0, 0, 0])
    g.w += [0]
    with open(out, "w") as f:
        f.write("\n".join(f"{x & 0xFFFFFFFF:08x}" for x in g.w) + "\n")
    print(f"{g.ncase} requests, {len(g.w)} words -> {out}")


def main():
    out = sys.argv[1]
    check = "--check" in sys.argv
    if "--apb" in sys.argv:
        return main_apb(out, check)
    g = Gen(random.Random(20261031), check)
    r = g.r
    nonce = lambda: bytes(r.getrandbits(8) for _ in range(32))
    # chain: Length, Reserved, RootHash (48), then DER-looking bytes
    body = bytes([0x30, 0x82]) + bytes(r.getrandbits(8) for _ in range(1100))
    root = sr.sha3(body[:400])
    cc = sr.u16(4 + 48 + len(body)) + bytes(2) + root + body
    g.cfg(ct_exp=12, pset=0, cc_len=0, m_en=0b1011, m_tcb=0b0011, m_type=[0x00, 0x01, 0x02, 0x83])
    g.set_cc(cc)
    for i in range(4):
        g.store_meas(i, bytes(r.getrandbits(8) for _ in range(48)))
    g.m.cc = b""

    # ---- before GET_VERSION ----
    g.req(sr.get_capabilities())                       # UnexpectedRequest (version 1.0 ERROR)
    g.req(bytes([0x12, 0xE1]))                         # too short
    g.req(bytes([0x12]))
    g.req(bytes([0x12, 0x99, 0, 0]))                   # unsupported code
    g.req(bytes([0x12, 0x04, 0, 0]))                   # a response code
    g.req(bytes([0x12, 0xE4]) + bytes(40))             # KEY_EXCHANGE: unsupported
    g.req(bytes([0x12, 0x84]) + bytes(200))            # over 128 bytes
    g.req(bytes([0x12, 0xE3]) + bytes(298))            # over 255 bytes
    g.req(bytes([0x00, 0xE1, 0, 0]))
    g.req(bytes([0xFF, 0x84, 0, 0]))
    g.req(get_v := sr.get_version(0x11))               # version mismatch
    g.req(sr.get_version(0x12))
    g.req(sr.get_version() + b"\x00")                  # bad length
    g.req(sr.get_version())
    g.req(sr.get_version())                            # again: restarts VCA
    # ---- GET_CAPABILITIES ----
    g.req(sr.get_capabilities(ver=0x11))
    g.req(sr.get_capabilities(ver=0xFF))
    g.req(sr.get_capabilities(ver=0x00))
    g.req(sr.negotiate_algorithms(ext_asym=[ASYM_ID]))  # out of order
    g.req(sr.get_digests())
    g.req(sr.get_capabilities()[:12])                  # 1.1 length
    g.req(sr.get_capabilities(dts=41))
    g.req(sr.get_capabilities(dts=0x1000, msz=0x0FFF))
    g.req(sr.get_capabilities(dts=0x20000))            # clamped to our size
    g.req(sr.get_capabilities())                       # again: unexpected
    # ---- NEGOTIATE_ALGORITHMS ----
    g.req(sr.get_digests())
    g.req(sr.negotiate_algorithms(ext_asym=[ASYM_ID], length=50))
    g.req(sr.negotiate_algorithms(ext_asym=[1] * 12, ext_hash=[2] * 9))
    g.req(sr.negotiate_algorithms()[:30])
    na = bytearray(sr.negotiate_algorithms(ext_asym=[ASYM_ID, 7]))
    na[28] = 3                                          # claims 3 entries, has 2
    g.req(bytes(na))
    structs = bytes([2, 0x20, 0x10, 0x00, 3, 0x20, 0x02, 0x00, 4, 0x20, 0x80, 0x00, 5, 0x20, 0x01, 0x00])
    g.req(sr.negotiate_algorithms(ext_asym=[0x0004_0007, 0x1234_5678, ASYM_ID] + [r.getrandbits(32) for _ in range(5)],
                                  ext_hash=[0x0004_0099], structs=structs))
    g.req(sr.negotiate_algorithms(ext_asym=[ASYM_ID]))  # unexpected now
    # ---- no key, empty slot ----
    g.req(sr.get_digests())
    g.req(sr.get_certificate(0, 64))
    g.req(sr.challenge(nonce()))
    g.req(sr.get_measurements(0))
    g.req(sr.get_measurements(0xFF))
    g.req(sr.get_measurements(2))
    g.req(sr.get_measurements(3))                      # index 3 not present
    g.req(sr.get_measurements(5))
    g.req(sr.get_measurements(0xFE))
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce()))   # no key
    g.req(sr.get_measurements(1) + b"\x00")            # bad length
    g.req(sr.get_measurements(0xFF, ver=0x11))
    g.req(bytes([0x12, 0x81, 0, 0, 0]))                # GET_DIGESTS bad length
    # ---- refused key commands ----
    g.keygen(3, err=True)                              # reserved parameter set
    g.keygen(0, sel=1, err=True)                       # sideload not valid
    g.w += [0x04 << 24 | 0x800000]                     # PK without a key: cmd_err
    # ---- ML-DSA-44 key, slot 0 ----
    g.keygen(0)
    g.set_cc_len(len(cc))
    g.req(sr.get_digests())
    g.req(sr.get_certificate(0, 256))
    g.req(sr.get_measurements(0xFF))                   # L1 interleaved with M1
    g.req(sr.get_certificate(256, 4000))
    g.req(sr.get_certificate(len(cc) - 5, 64))
    g.req(sr.get_certificate(17, 0))
    g.req(sr.get_certificate(len(cc), 4))              # offset past the end
    g.req(sr.get_certificate(0, 4, slot=1))
    g.req(sr.get_certificate(0, 4) + b"\x00")
    g.req(sr.challenge(nonce(), mtype=2))
    g.req(sr.challenge(nonce(), slot=1))
    g.req(sr.challenge(nonce(), slot=0xFF))
    g.req(bytes([0x12, 0xE0, 0xFE, 0xFF]))             # GET_MEASUREMENTS, reserved Param1 bits set
    g.req(sr.challenge(nonce()) + b"\x00")
    g.req(sr.challenge(nonce(), mtype=0))
    g.req(sr.challenge(nonce(), mtype=1))              # M1 restarted from VCA
    g.req(sr.get_digests())
    g.req(sr.challenge(nonce(), mtype=0xFF))
    g.req(sr.get_measurements(1, sig=True, nonce=nonce()))
    g.req(sr.get_measurements(0))
    g.req(sr.get_measurements(4))
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce()))
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce(), slot=1))
    g.req(sr.get_measurements(0, sig=True, nonce=nonce()))
    # ---- small DataTransferSize ----
    g.vca(dts=42)
    g.req(sr.get_digests())                            # ResponseTooLarge
    g.req(sr.get_certificate(100, 200))                # portion clamped to 34
    g.req(sr.challenge(nonce()))
    g.req(sr.get_measurements(0))                      # 42 bytes: fits
    g.req(sr.get_measurements(2))
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce()))
    g.vca(dts=2500)
    g.req(sr.challenge(nonce(), mtype=0xFF))           # 134 + 2420 bytes: fits
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce()))   # 207 + 2420: too large
    g.req(sr.get_measurements(1, sig=True, nonce=nonce()))      # 97 + 2420: fits
    # ---- negotiation without a common algorithm ----
    g.vca(ext=(0x1111_2222,))
    g.req(sr.get_digests())
    g.req(sr.get_certificate(0, 4))
    g.req(sr.get_measurements(0))
    g.vca(base_hash=1 << 1)                            # SHA-384 only
    g.req(sr.challenge(nonce()))
    g.vca(meas_spec=0)
    g.req(sr.get_measurements(0))                      # no measurement spec
    g.req(sr.challenge(nonce(), mtype=0xFF))
    g.vca()
    # empty TCB summary
    g.cfg(ct_exp=3, pset=1, m_tcb=0b0100)
    g.req(sr.challenge(nonce(), mtype=1))
    g.cfg(ct_exp=3, pset=1, m_en=0b0000, m_tcb=0)
    g.req(sr.get_measurements(0xFF))
    g.req(sr.get_measurements(0))
    g.req(sr.challenge(nonce(), mtype=0xFF))
    g.cfg(ct_exp=255, pset=1, m_en=0b1111, m_tcb=0b1010, m_type=[0x04, 0x05, 0x06, 0x07])
    # ---- clr in the middle of things ----
    g.req(sr.get_digests(), clr_at=1)
    g.keygen(1)
    g.vca()
    g.req(sr.challenge(nonce()), clr_at=2)
    g.slv(1)
    g.keygen(1, sel=1)
    g.vca()
    g.req(sr.get_certificate(0, 1000), clr_at=3)
    g.req(sr.get_version())                            # conn none again ... fine
    g.req(sr.get_digests())
    g.keygen(1, clr=True)
    g.keygen(1)
    g.vca(dts=0xFFFF)
    g.req(sr.challenge(nonce(), mtype=1))              # ML-DSA-65
    g.req(sr.get_measurements(3, sig=True, nonce=nonce()))
    # ---- ML-DSA-87 ----
    g.slv(0)
    g.cfg(ct_exp=20, pset=2)
    g.keygen(2)
    g.vca()
    g.req(sr.get_digests())
    g.req(sr.get_certificate(0, 0xFFFF))
    g.req(sr.challenge(nonce(), mtype=0xFF))
    g.req(sr.get_measurements(0xFF, sig=True, nonce=nonce()))
    # ---- the whole 16 KiB chain store, other chain lengths, another ExtAsym value ----
    big = bytes(r.getrandbits(8) for _ in range(16384))
    g.set_cc(big)
    for n in (1, 777, 2112, 3000, 4095, 5000, 9999, 12345, 16384):
        g.set_cc_len(n)
        g.req(sr.get_digests())
    g.req(sr.get_certificate(12000, 0xFFFF))
    g.req(sr.get_certificate(16000, 0x7FFF))
    g.req(sr.get_certificate(8191, 1))
    g.req(sr.challenge(nonce(), mtype=0xFF))
    g.cfg(ct_exp=20, pset=0, m_type=[0xFF, 0xFF, 0xFF, 0xFF])
    g.req(sr.get_measurements(0xFF))
    g.cfg(ct_exp=20, pset=0, asym=~ASYM_ID & 0xFFFFFFFF, m_type=[0x00, 0x7F, 0x80, 0x01])
    g.keygen(0, seed=b"\xff" * 32)
    g.vca(dts=1100)
    g.req(sr.get_certificate(5, 2000))
    g.req(sr.get_measurements(0xFF))
    g.vca(dts=0x2000)
    g.req(sr.challenge(nonce(), mtype=0xFF))
    g.keygen(0, seed=bytes(32))
    g.clr()
    g.req(sr.get_digests())
    scenario14(g, cc)
    g.cfg(ct_exp=0, pset=0, kem_en=0, ide_ids=[0, 0, 0, 0], ide_regs=[0, 0, 0, 0])
    # configuration back to zero
    g.store_cc(bytes(4))
    g.m.cc = b""
    g.cfg(ct_exp=0, pset=0, cc_len=0, m_en=0, m_tcb=0, m_type=[0, 0, 0, 0], asym=0)
    g.w += [0]
    with open(out, "w") as f:
        f.write("\n".join(f"{x & 0xFFFFFFFF:08x}" for x in g.w) + "\n")
    print(f"{g.ncase} requests, {len(g.w)} words -> {out}")


if __name__ == "__main__":
    main()
