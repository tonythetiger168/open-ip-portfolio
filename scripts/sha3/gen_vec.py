#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Test vectors for SHA3_top: SHA-3 and SHAKE from Python's hashlib (FIPS 202);
cSHAKE and KMAC (SP 800-185) from the Keccak model below, which is checked
against hashlib and against the SP 800-185 sample values at start.

  python3 scripts/sha3/gen_vec.py tb/SHA3_vec.hex [seed]

Each case is a header word {mode[63:56], out_words[55:40], msg_bytes[31:0]},
then ceil(msg_bytes / 8) message words, then out_words expected output words,
all 64-bit little-endian lanes. The file ends with a zero header word of
mode 0xFF.
"""
import hashlib, random, sys

RATE = [144, 136, 104, 72, 168, 136, 168, 136]          # bytes
DIG = [28, 32, 48, 64]
FN = [hashlib.sha3_224, hashlib.sha3_256, hashlib.sha3_384, hashlib.sha3_512]


# ---- SP 800-185 reference (Keccak-f[1600] with any domain byte) ----
RC=[0x0000000000000001,0x0000000000008082,0x800000000000808A,0x8000000080008000,0x000000000000808B,0x0000000080000001,0x8000000080008081,0x8000000000008009,0x000000000000008A,0x0000000000000088,0x0000000080008009,0x000000008000000A,0x000000008000808B,0x800000000000008B,0x8000000000008089,0x8000000000008003,0x8000000000008002,0x8000000000000080,0x000000000000800A,0x800000008000000A,0x8000000080008081,0x8000000000008080,0x0000000080000001,0x8000000080008008]
ROT=[[0,36,3,41,18],[1,44,10,45,2],[62,6,43,15,61],[28,55,25,21,56],[27,20,39,8,14]]
M=(1<<64)-1
def rol(v,n): return ((v<<n)|(v>>(64-n)))&M if n else v
def f(A):
    for rc in RC:
        C=[A[x][0]^A[x][1]^A[x][2]^A[x][3]^A[x][4] for x in range(5)]
        D=[C[(x-1)%5]^rol(C[(x+1)%5],1) for x in range(5)]
        A=[[A[x][y]^D[x] for y in range(5)] for x in range(5)]
        B=[[0]*5 for _ in range(5)]
        for x in range(5):
            for y in range(5): B[y][(2*x+3*y)%5]=rol(A[x][y],ROT[x][y])
        A=[[B[x][y]^((~B[(x+1)%5][y])&B[(x+2)%5][y]) for y in range(5)] for x in range(5)]
        A[0][0]^=rc
    return A
def keccak(rate,msg,dsb,outlen):
    p=bytearray(msg); p.append(dsb)
    while len(p)%rate: p.append(0)
    p[-1]|=0x80
    A=[[0]*5 for _ in range(5)]
    for o in range(0,len(p),rate):
        for i in range(rate//8):
            A[i%5][i//5]^=int.from_bytes(p[o+8*i:o+8*i+8],'little')
        A=f(A)
    out=b''
    while len(out)<outlen:
        out+=b''.join(A[i%5][i//5].to_bytes(8,'little') for i in range(rate//8))
        if len(out)<outlen: A=f(A)
    return out[:outlen]
def left_encode(x):
    n=max(1,(x.bit_length()+7)//8); return bytes([n])+x.to_bytes(n,'big')
def right_encode(x):
    n=max(1,(x.bit_length()+7)//8); return x.to_bytes(n,'big')+bytes([n])
def encode_string(s): return left_encode(8*len(s))+s
def bytepad(x,w):
    z=left_encode(w)+x
    return z+bytes(-len(z)%w)
def cshake_prefix(rate,N,S): return bytepad(encode_string(N)+encode_string(S),rate)
def cshake(sec,X,L,N=b"",S=b""):
    rate=168 if sec==128 else 136
    if not N and not S: return keccak(rate,X,0x1F,L)
    return keccak(rate,cshake_prefix(rate,N,S)+X,0x04,L)
def kmac(sec,K,X,L,S=b""):
    rate=168 if sec==128 else 136
    newX=bytepad(encode_string(K),rate)+X+right_encode(8*L)
    return cshake(sec,newX,L,b"KMAC",S)


def self_check():
    m = bytes(range(200))
    assert keccak(136, m, 0x06, 32) == hashlib.sha3_256(m).digest()
    assert keccak(168, m, 0x1F, 300) == hashlib.shake_128(m).digest(300)
    # SP 800-185 samples: cSHAKE128 #1, KMAC128 #1 and #2, KMAC256 #5
    k = bytes(range(0x40, 0x60))
    assert cshake(128, bytes([0, 1, 2, 3]), 32, b"", b"Email Signature").hex().startswith("c1c36925b640")
    assert kmac(128, k, bytes([0, 1, 2, 3]), 32).hex().startswith("e5780b0d3ea6")
    assert kmac(128, k, bytes([0, 1, 2, 3]), 32, b"My Tagged Application").hex().startswith("3b1fba963cd8")
    assert kmac(256, k, bytes(range(200)), 64, b"My Tagged Application").hex().startswith("b58618f71f92")


def lanes(b):
    b = b + bytes(-len(b) % 8)
    return [int.from_bytes(b[i:i + 8], "little") for i in range(0, len(b), 8)]


def main():
    out = sys.argv[1]
    rnd = random.Random(int(sys.argv[2]) if len(sys.argv) > 2 else 1)
    self_check()
    cases = []
    for m in range(6):
        r = RATE[m]
        lens = sorted({0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, r - 9, r - 8, r - 7, r - 1, r, r + 1, r + 8,
                       2 * r - 1, 2 * r, 2 * r + 7, 3 * r + 5, 200, 511}
                      | {rnd.randrange(0, 4 * r) for _ in range(6)})
        for n in lens:
            msg = bytes(rnd.randrange(256) for _ in range(n))
            if m < 4:
                d = FN[m](msg).digest()
                ow = (len(d) + 7) // 8
            else:
                ow = rnd.choice([1, 2, r // 8 - 1, r // 8, r // 8 + 1, 2 * (r // 8) + 3])
                f = hashlib.shake_128 if m == 4 else hashlib.shake_256
                d = f(msg).digest(8 * ow)
            cases.append((m, msg, lanes(d)[:ow]))
    # cSHAKE128 / cSHAKE256: the message is the encoded N and S, padded to the
    # rate, then X; KMAC is cSHAKE with N = "KMAC" and its framed X
    for m, sec in ((6, 128), (7, 256)):
        r = RATE[m]
        def add(msg, ow, ref):
            assert ref == keccak(r, msg, 0x04, 8 * ow)
            cases.append((m, msg, lanes(ref)[:ow]))
        for n in sorted({0, r - 1, r, r + 1, 2 * r + 3} | set(range(1, 17)) | {rnd.randrange(0, 3 * r) for _ in range(4)}):
            N = bytes(rnd.randrange(256) for _ in range(rnd.choice([0, 3, 9])))
            S = bytes(rnd.randrange(256) for _ in range(rnd.choice([1, 15, 40, 200])))
            X = bytes(rnd.randrange(256) for _ in range(n))
            ow = rnd.choice([1, 4, r // 8, r // 8 + 2])
            add(cshake_prefix(r, N, S) + X, ow, cshake(sec, X, 8 * ow, N, S))
        for n in (0, 4, 200, r + 5):
            K = bytes(rnd.randrange(256) for _ in range(rnd.choice([16, 32, 64])))
            X = bytes(rnd.randrange(256) for _ in range(n))
            S = rnd.choice([b"", b"My Tagged Application"])
            L = 8 * rnd.choice([4, 8])                    # KMAC output length in bytes
            newx = bytepad(encode_string(K), r) + X + right_encode(8 * L)
            add(cshake_prefix(r, b"KMAC", S) + newx, L // 8, kmac(sec, K, X, L, S))
    rnd.shuffle(cases)
    with open(out, "w") as fh:
        fh.write("// SPDX-License-Identifier: Apache-2.0\n// generated by scripts/sha3/gen_vec.py (hashlib)\n")
        for m, msg, d in cases:
            fh.write(f"{(m << 56) | (len(d) << 40) | len(msg):016x}\n")
            for w in lanes(msg):
                fh.write(f"{w:016x}\n")
            for w in d:
                fh.write(f"{w:016x}\n")
        fh.write(f"{0xFF << 56:016x}\n")
    print(f"{len(cases)} cases -> {out}")


if __name__ == "__main__":
    main()
