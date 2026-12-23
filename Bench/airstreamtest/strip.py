#!/usr/bin/env python3
"""strip.py IN.mkv OUT.mkv: the audio track stored the way older mkvmerge versions did it, with the bytes every frame starts with
(0B 77 for AC-3) taken off and named once in the track's ContentEncodings. No lacing, one audio track."""
import sys
d = open(sys.argv[1], 'rb').read()
def ident(o):
    n = 1
    while not d[o] & 0x80 >> n - 1: n += 1
    return d[o:o + n], o + n
def size(o):
    n = 1
    while not d[o] & 0x80 >> n - 1: n += 1
    v = int.from_bytes(d[o:o + n], 'big') & (1 << 7 * n) - 1
    return (None if v == (1 << 7 * n) - 1 else v), o + n
def kids(a, b):
    while a < b:
        i, p = ident(a); n, p = size(p); e = b if n is None else p + n
        yield i.hex(), p, e
        a = e
def el(i, body): return bytes.fromhex(i) + (1 << 56 | len(body)).to_bytes(8, 'big') + body
strip, audio = b'\x0b\x77', None
enc = el('6d80', el('6240', el('5031', b'\0') + el('5032', b'\1') + el('5033', b'\0') + el('5034', el('4254', b'\3') + el('4255', strip))))
def block(b):
    n = b[0] & 0x7f
    if n != audio: return b
    assert b[4:6] == strip and not b[3] & 6
    return b[:4] + b[6:]
out = b''
for i, a, b in kids(0, len(d)):
    if i != '18538067': out += el(i, d[a:b]); continue
    seg = b''
    for i, a, b in kids(a, b):
        if i == '1654ae6b':
            t = b''
            for j, p, e in kids(a, b):
                if j == 'ae':
                    f = {k: d[x:y] for k, x, y in kids(p, e)}
                    if f['83'] == b'\2': audio = f['d7'][-1]; t += el(j, d[p:e] + enc); continue
                t += el(j, d[p:e])
            seg += el(i, t)
        elif i == '1f43b675':
            c = b''
            for j, p, e in kids(a, b):
                if j == 'a3': c += el(j, block(d[p:e]))
                elif j == 'a0': c += el(j, b''.join(el(k, block(d[x:y]) if k == 'a1' else d[x:y]) for k, x, y in kids(p, e)))
                else: c += el(j, d[p:e])
            seg += el(i, c)
        elif i == '1549a966': seg += el(i, d[a:b])
    out += el('18538067', seg)
open(sys.argv[2], 'wb').write(out)
