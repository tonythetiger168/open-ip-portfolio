#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""SPDM 1.4 session reference model for SPDM_top v2 (DMTF DSP0274 1.4, DSP0277).

Extends the SPDM 1.2 model (spdm_ref.Responder) with the 1.4 connection:

  - VERSION offers 1.2 and 1.4; a GET_CAPABILITIES at 1.4 selects 1.4.
  - 1.4 ALGORITHMS: the ML-DSA key through PQCAsymAlgo (no ExtAsym), the
    algorithm structure tables answered one for one: AEAD AES-256-GCM, key
    schedule SPDM, KEM ML-KEM (kem_en: bit 0 ML-KEM-512, 1 -768, 2 -1024;
    the largest common set wins), DHE / requester asymmetric none.
  - 1.3 / 1.4 changes to attestation: DIGESTS param1 = supported slot mask,
    the 8-byte RequesterContext of CHALLENGE / GET_MEASUREMENTS echoed before
    the signature, the "dmtf-spdm-v1.4.*" signing prefix.
  - KEY_EXCHANGE with ML-KEM (FIPS 203): the request carries the
    requester's encapsulation key, the response the ciphertext; the shared
    secret goes into the SPDM key schedule (HKDF over HMAC-SHA3-384).
    KEY_EXCHANGE_RSP is signed (ML-DSA, context "responder-key_exchange_rsp
    signing") and carries ResponderVerifyData. Opaque data: format 1, secured
    message version selection (DSP0277 1.0 .. 1.2 offered, the highest wins).
  - The handshake is encrypted (no HANDSHAKE_IN_THE_CLEAR): FINISH and
    FINISH_RSP travel as secured messages with the handshake keys; then the
    application keys. Secured message (DSP0277, PCI DOE binding: no sequence
    number in the record, no random padding): SessionID (4) | Length (2) |
    AES-256-GCM( AppDataLength (2) | SPDM message ) | MAC (16); AAD = the
    first 6 bytes; IV = salt XOR the 64-bit little-endian sequence number.
  - In the session: END_SESSION, and VENDOR_DEFINED_REQUEST with the PCI-SIG
    IDE_KM protocol (QUERY, KEY_PROG, K_SET_GO, K_SET_STOP), whose key
    commands are returned as events for the IDE key port.

Written from the message layouts in DMTF libspdm (include/industry_standard)
and its responder (library/spdm_responder_lib, spdm_secured_message_lib),
used only as a reading reference.
"""
import hashlib, hmac, os, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "mlkem"))
import spdm_ref as s12  # noqa: E402
from spdm_ref import u16, u32, sha3  # noqa: E402
import mlkem_ref as kem  # noqa: E402
from cryptography.hazmat.primitives.ciphers.aead import AESGCM  # noqa: E402

KEY_EXCHANGE, FINISH, END_SESSION, VENDOR_DEFINED = 0xE4, 0xE5, 0xEC, 0xFE
UNSPECIFIED, DECRYPT_ERROR, SESSION_LIMIT, SESSION_REQUIRED = 0x05, 0x06, 0x0A, 0x0B
H = 48                                   # SHA3-384
KEM_SETS = ["ML-KEM-512", "ML-KEM-768", "ML-KEM-1024"]
KEM_EK = [800, 1184, 1568]
KEM_CT = [768, 1088, 1568]
# CAPABILITIES 1.4: CERT, CHAL, MEAS (signed), ENCRYPT, MAC, KEY_EX
RSP_FLAGS14 = (1 << 1) | (1 << 2) | (2 << 3) | (1 << 6) | (1 << 7) | (1 << 9)
AEAD_AES_256_GCM = 0x0002
KEY_SCHEDULE_SPDM = 0x0001
CTX_KEX = b"responder-key_exchange_rsp signing"
SM_VERSIONS = (0x1000, 0x1100, 0x1200)   # DSP0277 versions supported (little-endian sequence number)
PCI_STD_ID, PCI_VENDOR, IDE_KM = 3, 0x0001, 0x00
REC_MAX = 6 + 2 + 128 + 16              # the longest record taken (a 128-byte message)


def hkdf_extract(salt, ikm):
    return hmac.new(salt, ikm, hashlib.sha3_384).digest()


def hkdf_expand(prk, info, n):
    out, t, i = b"", b"", 1
    while len(out) < n:
        t = hmac.new(prk, t + info + bytes([i]), hashlib.sha3_384).digest()
        out += t
        i += 1
    return out[:n]


def bin_concat(label, length, context=None, ver=0x14):
    return u16(length) + b"spdm%d.%d " % (ver >> 4, ver & 0xF) + label + (context or b"")


def signing_input14(ctx, digest):
    prefix = b"dmtf-spdm-v1.4.*" * 4
    return prefix + bytes(36 - len(ctx)) + ctx + digest


class Session:
    """Secrets and sequence numbers of one session."""

    def __init__(self, sid, shared, th1):
        self.sid = sid
        self.hs = hkdf_extract(bytes(H), shared)
        self.req_hs = hkdf_expand(self.hs, bin_concat(b"req hs data", H, th1), H)
        self.rsp_hs = hkdf_expand(self.hs, bin_concat(b"rsp hs data", H, th1), H)
        self.req_fin = hkdf_expand(self.req_hs, bin_concat(b"finished", H), H)
        self.rsp_fin = hkdf_expand(self.rsp_hs, bin_concat(b"finished", H), H)
        self.req_key, self.req_iv = self.key_iv(self.req_hs)
        self.rsp_key, self.rsp_iv = self.key_iv(self.rsp_hs)
        self.req_seq = self.rsp_seq = 0
        self.established = False

    @staticmethod
    def key_iv(secret):
        return (hkdf_expand(secret, bin_concat(b"key", 32), 32),
                hkdf_expand(secret, bin_concat(b"iv", 12), 12))

    def data_keys(self, th2):
        salt1 = hkdf_expand(self.hs, bin_concat(b"derived", H), H)
        self.ms = hkdf_extract(salt1, bytes(H))
        req = hkdf_expand(self.ms, bin_concat(b"req app data", H, th2), H)
        rsp = hkdf_expand(self.ms, bin_concat(b"rsp app data", H, th2), H)
        self.req_key, self.req_iv = self.key_iv(req)
        self.rsp_key, self.rsp_iv = self.key_iv(rsp)
        self.req_seq = self.rsp_seq = 0
        self.established = True


def iv_of(iv, seq):
    return bytes(b ^ s for b, s in zip(iv, seq.to_bytes(8, "little") + bytes(4)))


def seal(key, iv, seq, sid, msg):
    """A secured message record (DOE binding)."""
    hdr = u32(sid) + u16(2 + len(msg) + 16)
    ct = AESGCM(key).encrypt(iv_of(iv, seq), u16(len(msg)) + msg, hdr)
    return hdr + ct


def unseal(key, iv, seq, rec):
    """The SPDM message in a record, or None when the MAC or a length is wrong."""
    if len(rec) < 6 + 2 + 16 or int.from_bytes(rec[4:6], "little") != len(rec) - 6:
        return None
    try:
        pt = AESGCM(key).decrypt(iv_of(iv, seq), rec[6:], rec[:6])
    except Exception:
        return None
    n = int.from_bytes(pt[:2], "little")
    return pt[2:2 + n] if n <= len(pt) - 2 else None


def opaque_versions(op):
    """Secured message versions offered in an opaque data block (format 1), or None."""
    if len(op) < 4:
        return None
    n, p = op[0], 4
    for _ in range(n):
        if p + 4 > len(op):
            return None
        eid, vl = op[p], op[p + 1]
        p += 2 + vl
        if p + 2 > len(op):
            return None
        ln = int.from_bytes(op[p:p + 2], "little")
        p += 2
        d = op[p:p + ln]
        if len(d) != ln:
            return None
        p += ln
        p += (-(2 + vl + 2 + ln)) % 4
        if eid == 0 and vl == 0 and ln >= 3 and d[0] == 1 and d[1] == 1 and ln == 3 + 2 * d[2]:
            return [int.from_bytes(d[3 + 2 * i:5 + 2 * i], "little") for i in range(d[2])]
    return None


def opaque_selection(v):
    return bytes([1, 0, 0, 0]) + bytes([0, 0]) + u16(4) + bytes([1, 0]) + u16(v)


class Responder14(s12.Responder):
    """SPDM 1.2 + 1.4 responder. handle(q, rn, sec): sec marks a secured-message
    transport object (a DOE Secured SPDM object), q is then the whole record."""

    def __init__(self, nm=4, kem_en=0b110):
        self.kem_en = kem_en
        super().__init__(nm)
        self.dts_max = max(self.dts_max, 40 + 1568 + 48 + 2 + 12 + 4627 + H)
        self.events = []                 # IDE key port commands from IDE_KM
        self.ide_regs = [0] * 4          # QUERY_RESP register block
        self.ide_ids = [0, 1, 2, 3]      # IDE stream ID of each stream index

    def reset_conn(self):
        super().reset_conn()
        self.ver = 0x12
        self.req_flags = 0
        self.aead = self.ks = self.kemsel = 0
        self.fmt1 = False
        self.tabs = []
        self.ses = None
        self.th = b""                    # session transcript Ct || K || F (after VCA)

    # ---------------- helpers ----------------
    def kem_set(self):
        return {1: 0, 2: 1, 4: 2}.get(self.kemsel)

    def kex_ok(self):
        """A session can be set up (the KEY_EXCHANGE preconditions after the connection checks)."""
        return (self.kemsel != 0 and self.aead == AEAD_AES_256_GCM and self.ks == KEY_SCHEDULE_SPDM
                and self.fmt1 and self.req_flags >> 9 & 1 and self.req_flags >> 6 & 1
                and self.req_flags >> 7 & 1)

    def kex_stream(self, q):
        """KEY_EXCHANGE whose encapsulation key is streamed past the request buffer (bytes 40 ..)."""
        return (len(q) > 40 and q[0] == 0x14 and q[1] == KEY_EXCHANGE and self.conn == 3
                and self.ver == 0x14 and self.kemsel != 0)

    def sign14(self, ctx, transcript, rnd):
        pset, _, sk = self.key
        p = s12.ml.PARAMS[s12.PSETS[pset]]
        msg = s12.ml.format_msg(signing_input14(ctx, sha3(transcript)), b"", None)
        return s12.ml.sign(sk, msg, bytes(rnd), p)

    def error(self, req, code, data=0):
        n = len(req)
        if self.conn == 0 or n < 2 or req[1] == s12.GET_VERSION:
            ver = 0x10
        elif self.conn == 1 and req[0] in (0x12, 0x14):
            ver = req[0]
        else:
            ver = self.ver
        return bytes([ver, 0x7F, code, data])

    def parse_alg14(self, q):
        """The 1.4 algorithm structure tables: [(type, supported)] or None (malformed)."""
        n, a, e, nt = len(q), q[28], q[29], q[2]
        p, prev, ext_tot, tabs = 32 + 4 * (a + e), 0, a + e, []
        for i in range(nt):
            if p + 4 > n:
                return None
            t, cnt, sup = q[p], q[p + 1], int.from_bytes(q[p + 2:p + 4], "little")
            if t < 2 or t > 7 or (i and t <= prev) or cnt >> 4 != 2:
                return None
            prev = t
            ext_tot += cnt & 0xF
            p += 4 + 4 * (cnt & 0xF)
            if p > n:
                return None
            tabs.append((t, sup))
        if int.from_bytes(q[4:6], "little") != n or p != n or ext_tot > 20:
            return None
        return tabs

    # ---------------- plain requests ----------------
    def check14(self, q):
        """(ERROR code, data) for a plain request, or None."""
        n = len(q)
        # past the request buffer: only a streamed KEY_EXCHANGE, whose bytes after the encapsulation
        # key (OpaqueDataLength, opaque data) still fit behind its first 40 bytes
        if n < 4 or n > s12.RQ_MAX and not (self.kex_stream(q) and n - KEM_EK[self.kem_set()] <= s12.RQ_MAX):
            return s12.INVALID_REQUEST, 0
        ver, code, p1, p2 = q[0], q[1], q[2], q[3]
        if code == s12.GET_VERSION:
            return (s12.VERSION_MISMATCH, 0) if ver != 0x10 else (s12.INVALID_REQUEST, 0) if n != 4 else None
        if code not in s12.KNOWN | {KEY_EXCHANGE, FINISH, END_SESSION, VENDOR_DEFINED}:
            return s12.UNSUPPORTED_REQUEST, code
        if self.conn == 0:
            return s12.UNEXPECTED_REQUEST, 0
        if (ver not in (0x12, 0x14)) if self.conn == 1 else ver != self.ver:
            return s12.VERSION_MISMATCH, 0
        if code in (KEY_EXCHANGE, FINISH, END_SESSION, VENDOR_DEFINED) and ver == 0x12:
            return s12.UNSUPPORTED_REQUEST, code
        INV = (s12.INVALID_REQUEST, 0)
        if code == s12.GET_CAPABILITIES:
            if self.conn != 1:
                return s12.UNEXPECTED_REQUEST, 0
            if n != 20:
                return INV
            dts = int.from_bytes(q[12:16], "little")
            msz = int.from_bytes(q[16:20], "little")
            flags = int.from_bytes(q[8:12], "little")
            if dts < 42 or msz < dts or ver == 0x14 and msz != dts and not flags >> 17 & 1:
                return INV
            return None
        if code == s12.NEGOTIATE_ALGORITHMS:
            if self.conn != 2:
                return s12.UNEXPECTED_REQUEST, 0
            if n < 32:
                return INV
            length, a, e = int.from_bytes(q[4:6], "little"), q[28], q[29]
            if ver == 0x12:
                return INV if length != n or a + e > 20 or length < 32 + 4 * (a + e) else None
            return INV if self.parse_alg14(q) is None else None
        if code in (FINISH, END_SESSION, VENDOR_DEFINED):
            return (s12.UNEXPECTED_REQUEST, 0) if self.conn != 3 else (SESSION_REQUIRED, 0)
        if not (self.conn == 3 and self.hash_ok and self.asym_ok):
            return s12.UNEXPECTED_REQUEST, 0
        slot = self.slot_ok()
        sl = self.sig_len()
        if code == s12.GET_DIGESTS:
            return INV if n != 4 else (s12.RESPONSE_TOO_LARGE, 0) if slot and self.dts < 52 else None
        if code == s12.GET_CERTIFICATE:
            off = int.from_bytes(q[4:6], "little")
            bad = p1 & 0xFF if ver == 0x14 else p1 & 0xF
            return INV if n != 8 or bad or not slot or off >= len(self.cc) else None
        v14 = ver == 0x14
        if code == s12.CHALLENGE:
            if n != (44 if v14 else 36) or p1 != 0 or not slot or p2 not in (0, 1, 0xFF):
                return INV
            ln = (94 if v14 else 86) + (48 if p2 else 0) + sl
            return (s12.RESPONSE_TOO_LARGE, 0) if ln > self.dts else None
        if code == s12.GET_MEASUREMENTS:
            if not self.meas_ok:
                return s12.UNSUPPORTED_REQUEST, code
            sig = p1 & 1
            if n != (37 if sig else 4) + (8 if v14 else 0):
                return INV
            if p2 not in (0, 0xFF) and not (p2 <= self.nm and self.m_en >> (p2 - 1) & 1):
                return INV
            if sig and (q[36] != 0 or not slot):
                return INV
            nb = 0 if p2 == 0 else bin(self.m_en).count("1") if p2 == 0xFF else 1
            ln = (50 if v14 else 42) + 55 * nb + (sl if sig else 0)
            return (s12.RESPONSE_TOO_LARGE, 0) if ln > self.dts else None
        # KEY_EXCHANGE
        if not self.kex_ok():
            return s12.UNSUPPORTED_REQUEST, code
        if self.ses is not None:
            return SESSION_LIMIT, 0
        ks = self.kem_set()
        ekn = KEM_EK[ks]
        if n < 42 + ekn:
            return INV
        on = int.from_bytes(q[40 + ekn:42 + ekn], "little")
        if n != 42 + ekn + on or p1 not in (0, 1, 0xFF) or p2 != 0 or not slot or p1 and not self.meas_ok:
            return INV
        if self.sm_version(q[42 + ekn:]) is None:
            return INV
        ln = 40 + KEM_CT[ks] + (H if p1 else 0) + 2 + 12 + sl + H
        if ln > self.dts:
            return s12.RESPONSE_TOO_LARGE, 0
        if not kem.ek_check(q[40:40 + ekn], kem.PARAMS[KEM_SETS[ks]]):
            return UNSPECIFIED, 0
        return None

    @staticmethod
    def sm_version(op):
        """The secured message version chosen from the requester's opaque data, or None."""
        vers = opaque_versions(op)
        common = [v for v in (vers or []) if v in SM_VERSIONS]
        return max(common) if common else None

    def handle(self, q, rn, sec=False):
        q = bytes(q)
        if sec:
            return self.secured(q, rn)
        e = self.check14(q)
        if e:
            return self.error(q, *e)
        ver, code, p1, p2 = q[0], q[1], q[2], q[3]
        n = len(q)
        if code == s12.GET_VERSION:
            self.reset_conn()
            r = bytes([0x10, 0x04, 0, 0, 0, 2]) + u16(0x1200) + u16(0x1400)
            self.conn = 1
            self.vca = q + r
            return r
        if code == s12.GET_CAPABILITIES:
            self.ver = ver
            self.req_flags = int.from_bytes(q[8:12], "little") if ver == 0x14 else 0
            self.dts = min(int.from_bytes(q[12:16], "little"), self.dts_max)
            fl = RSP_FLAGS14 if ver == 0x14 else s12.RSP_FLAGS
            r = bytes([ver, 0x61, 0, 0, 0, self.ct_exp, 0, 0]) + u32(fl) + u32(self.dts_max) * 2
            self.conn = 2
            self.vca += q + r
            return r
        if code == s12.NEGOTIATE_ALGORITHMS:
            r = self.algorithms12(q) if ver == 0x12 else self.algorithms14(q)
            self.conn = 3
            self.vca += q + r
            return r
        if code == KEY_EXCHANGE:
            return self.key_exchange(q, rn)
        return self.attest(q, rn)

    def algorithms12(self, q):
        a = q[28]
        ext = [int.from_bytes(q[32 + 4 * i:36 + 4 * i], "little") for i in range(a)]
        self.hash_ok = bool(int.from_bytes(q[12:16], "little") & s12.BASE_HASH_SHA3_384)
        self.asym_ok = self.asym_id in ext
        self.meas_ok = bool(q[6] & 1)
        r = bytes([0x12, 0x63, 0, 0]) + u16(40 if self.asym_ok else 36)
        r += bytes([1 if self.meas_ok else 0, 0]) + u32(s12.MEAS_HASH_SHA3_384 if self.meas_ok else 0)
        r += u32(0) + u32(s12.BASE_HASH_SHA3_384 if self.hash_ok else 0) + bytes(12)
        r += bytes([1 if self.asym_ok else 0, 0, 0, 0])
        if self.asym_ok:
            r += u32(self.asym_id)
        return r

    def algorithms14(self, q):
        tabs = self.parse_alg14(q)
        self.hash_ok = bool(int.from_bytes(q[12:16], "little") & s12.BASE_HASH_SHA3_384)
        pqc = int.from_bytes(q[16:20], "little")
        kp = self.key[0] if self.key else 0
        self.asym_ok = bool(pqc >> kp & 1) and self.key is not None
        self.meas_ok = bool(q[6] & 1)
        self.fmt1 = bool(q[7] & 2)
        self.aead = self.ks = self.kemsel = 0
        out = b""
        for t, sup in tabs:
            sel = 0
            if t == 3:
                sel = self.aead = sup & AEAD_AES_256_GCM
            elif t == 5:
                sel = self.ks = sup & KEY_SCHEDULE_SPDM
            elif t == 7:
                c = sup & self.kem_en
                sel = self.kemsel = 4 if c & 4 else 2 if c & 2 else c & 1
            out += bytes([t, 0x20]) + u16(sel)
        r = bytes([0x14, 0x63, len(tabs), 0]) + u16(36 + len(out))
        r += bytes([1 if self.meas_ok else 0, 2 if self.fmt1 else 0])
        r += u32(s12.MEAS_HASH_SHA3_384 if self.meas_ok else 0) + u32(0)
        r += u32(s12.BASE_HASH_SHA3_384 if self.hash_ok else 0)
        r += u32(1 << kp if self.asym_ok else 0) + bytes(12) + out
        return r

    def attest(self, q, rn):
        n, ver, code, p1, p2 = len(q), q[0], q[1], q[2], q[3]
        v14 = ver == 0x14
        slot = self.slot_ok()
        if code == s12.GET_DIGESTS:
            r = bytes([ver, 0x01, 1 if v14 else 0, 1 if slot else 0])
            if slot:
                r += sha3(self.cc)
            self.tm += q + r
            return r
        if code == s12.GET_CERTIFICATE:
            off = int.from_bytes(q[4:6], "little")
            ln = int.from_bytes(q[6:8], "little")
            if v14 and p2 & 1:
                por, rem = 0, len(self.cc)
            else:
                por = min(ln, len(self.cc) - off, self.dts - 8)
                rem = len(self.cc) - off - por
            r = bytes([ver, 0x02, 0, 0]) + u16(por) + u16(rem) + self.cc[off:off + por]
            self.tm += q + r
            return r
        nonce = b"".join(u32(rn()) for _ in range(8))
        rc = q[n - 8:] if v14 else b""
        sign = self.sign14 if v14 else self.sign
        if code == s12.CHALLENGE:
            rnd = b"".join(u32(rn()) for _ in range(8))
            r = bytes([ver, 0x03, 0, 1]) + sha3(self.cc) + nonce
            if p2:
                sel = [i for i in range(self.nm) if self.m_en >> i & 1 and (p2 == 0xFF or self.m_tcb >> i & 1)]
                r += sha3(b"".join(self.block(i) for i in sel))
            r += u16(0) + rc
            r += sign(s12.CTX_CHAL, self.vca + self.tm + q + r, rnd)
            self.tm = b""
            return r
        # GET_MEASUREMENTS
        sig = p1 & 1
        rnd = b"".join(u32(rn()) for _ in range(8)) if sig else None
        en = [i for i in range(self.nm) if self.m_en >> i & 1]
        sel = [] if p2 == 0 else en if p2 == 0xFF else [p2 - 1]
        rec = b"".join(self.block(i) for i in sel)
        r = bytes([ver, 0x60, len(en) if p2 == 0 else 0, 0, len(sel)]) + len(rec).to_bytes(3, "little")
        r += rec + nonce + u16(0) + rc
        if sig:
            r += sign(s12.CTX_MEAS, self.vca + self.tl + q + r, rnd)
            self.tl = b""
        else:
            self.tl += q + r
        return r

    # ---------------- KEY_EXCHANGE ----------------
    def key_exchange(self, q, rn):
        p1 = q[2]
        ks = self.kem_set()
        ekn = KEM_EK[ks]
        ek = q[40:40 + ekn]
        # random words: Random (8), ML-DSA rnd (8), ML-KEM m (8), RspSessionID (low half of one word)
        rand = b"".join(u32(rn()) for _ in range(8))
        rnd = b"".join(u32(rn()) for _ in range(8))
        m = b"".join(u32(rn()) for _ in range(8))
        rsp_id = rn() & 0xFFFF
        p = kem.PARAMS[KEM_SETS[ks]]
        shared, ct = kem.encaps(ek, m, p)
        r = bytes([0x14, 0x64, 0, 0]) + u16(rsp_id) + bytes([0, 0]) + rand + ct
        if p1:
            sel = [i for i in range(self.nm) if self.m_en >> i & 1 and (p1 == 0xFF or self.m_tcb >> i & 1)]
            r += sha3(b"".join(self.block(i) for i in sel))
        r += u16(12) + opaque_selection(self.sm_version(q[42 + ekn:]))
        ct_hash = sha3(self.cc)
        sig = self.sign14(CTX_KEX, self.vca + ct_hash + q + r, rnd)
        th1 = sha3(self.vca + ct_hash + q + r + sig)
        sid = rsp_id << 16 | int.from_bytes(q[4:6], "little")
        self.ses = Session(sid, shared, th1)
        vd = hmac.new(self.ses.rsp_fin, th1, hashlib.sha3_384).digest()
        r += sig + vd
        self.th = ct_hash + q + r
        self.ses.shared = shared
        return r

    # ---------------- secured messages ----------------
    def end_session(self):
        self.ses = None
        self.th = b""

    def secured(self, rec, rn):
        """A secured message record: the sealed response, or None (not this session: dropped)."""
        s = self.ses
        if s is None or int.from_bytes((rec[:4] + bytes(4))[:4], "little") != s.sid:
            return None
        msg = unseal(s.req_key, s.req_iv, s.req_seq, rec) if len(rec) <= REC_MAX else None
        if not msg:
            # a record that does not authenticate (or carries no message) ends the session; the
            # ERROR DecryptError still goes out in the session (as libspdm does), then the keys go
            out = seal(s.rsp_key, s.rsp_iv, s.rsp_seq, s.sid, bytes([0x14, 0x7F, DECRYPT_ERROR, 0]))
            self.end_session()
            return out
        s.req_seq += 1
        rsp, after = self.in_session(msg, rn)
        out = seal(s.rsp_key, s.rsp_iv, s.rsp_seq, s.sid, rsp)
        s.rsp_seq += 1
        if after:
            after()
        return out

    def in_session(self, q, rn):
        s = self.ses
        n = len(q)
        if n < 4:
            return bytes([0x14, 0x7F, s12.INVALID_REQUEST, 0]), None
        if q[0] != 0x14:
            return bytes([0x14, 0x7F, s12.VERSION_MISMATCH, 0]), None
        code = q[1]
        if not s.established:
            if code != FINISH:
                return bytes([0x14, 0x7F, s12.UNEXPECTED_REQUEST, 0]), None
            if n < 6:
                return bytes([0x14, 0x7F, s12.INVALID_REQUEST, 0]), None
            on = int.from_bytes(q[4:6], "little")
            if q[2] != 0 or q[3] != 0 or n != 6 + on + H:
                return bytes([0x14, 0x7F, s12.INVALID_REQUEST, 0]), None
            exp = hmac.new(s.req_fin, sha3(self.vca + self.th + q[:n - H]), hashlib.sha3_384).digest()
            if exp != q[n - H:]:
                return bytes([0x14, 0x7F, DECRYPT_ERROR, 0]), self.end_session
            r = bytes([0x14, 0x65, 0, 0]) + u16(0)
            th2 = sha3(self.vca + self.th + q + r)
            return r, lambda: s.data_keys(th2)
        if code == END_SESSION:
            if n != 4:
                return bytes([0x14, 0x7F, s12.INVALID_REQUEST, 0]), None
            return bytes([0x14, 0x6C, 0, 0]), self.end_session
        if code == VENDOR_DEFINED:
            return self.vendor(q), None
        if code in (KEY_EXCHANGE, FINISH):
            return bytes([0x14, 0x7F, s12.UNEXPECTED_REQUEST, 0]), None
        return bytes([0x14, 0x7F, s12.UNSUPPORTED_REQUEST, code]), None

    # ---------------- IDE_KM ----------------
    def vendor(self, q):
        n = len(q)
        if n < 11 or int.from_bytes(q[4:6], "little") != PCI_STD_ID or q[6] != 2 \
                or int.from_bytes(q[7:9], "little") != PCI_VENDOR \
                or int.from_bytes(q[9:11], "little") != n - 11 or q[2] & 0x80:
            return bytes([0x14, 0x7F, s12.INVALID_REQUEST, 0])
        pl = q[11:]
        if len(pl) < 2 or pl[0] != IDE_KM:
            return bytes([0x14, 0x7F, s12.INVALID_REQUEST, 0])
        rsp = self.ide_km(pl[1:])
        if rsp is None:
            return bytes([0x14, 0x7F, s12.INVALID_REQUEST, 0])
        body = bytes([IDE_KM]) + rsp
        return bytes([0x14, 0x7E, 0, 0]) + u16(PCI_STD_ID) + bytes([2]) + u16(PCI_VENDOR) + u16(len(body)) + body

    def ide_km(self, m):
        oid = m[0]
        if oid == 0x00:                  # QUERY
            if len(m) != 3 or m[2] != 0:
                return None
            return bytes([0x01, 0x01, 0, 0, 0, 0, 0]) + b"".join(u32(w) for w in self.ide_regs)
        if oid in (0x02, 0x04, 0x05):
            ln = 7 + 40 if oid == 0x02 else 7
            if len(m) != ln:
                return None
            sid, kss, port = m[3], m[5], m[6]
            st = self.ide_stream(sid)
            ks, dirn, sub = kss & 1, kss >> 1 & 1, kss >> 4 & 7
            if oid == 0x02:
                status = 2 if port != 0 else 3 if st is None or sub > 2 or kss & 0x8C else 0
                if status == 0:
                    key = m[7:39]
                    self.events.append(("prog", st, dirn, ks, sub, key))
                return bytes([0x03, 0, 0, sid, status, kss, port])
            if port == 0 and st is not None and sub <= 2 and not kss & 0x8C:
                self.events.append(("go" if oid == 0x04 else "stop", st, dirn, ks, sub))
            return bytes([0x06, 0, 0, sid, 0, kss, port])
        return None

    ide_regs = [0] * 4
    ide_ids = [0, 1, 2, 3]

    def ide_stream(self, sid):
        return self.ide_ids.index(sid) if sid in self.ide_ids else None
