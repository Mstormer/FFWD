#!/usr/bin/env python3
"""merge.py IN.ts OUT.ts: the H.264 stream (PID 256) with each picture's SEI messages merged into one unit, as some encoders write them; times kept."""
import re, sys
d = open(sys.argv[1], "rb").read(); out = bytearray(); pes = None; tables = []; count = 0
def units(b):
    p = [m.start() for m in re.finditer(b"\0\0\1", b)]
    return [b[a + 3:c].rstrip(b"\0") for a, c in zip(p, p[1:] + [len(b)])]
def write(p):
    global count
    h = 9 + p[8]; new = b""; sei = b""
    for u in units(p[h:]):
        if u[0] & 31 == 6:
            if u[1] != 5: sei += u[1:-1]                       # (each ends in one 0x80 of its own)
            continue
        if u[0] & 31 in (1, 5) and sei: new += b"\0\0\0\1\6" + sei + b"\x80"; sei = b""
        new += b"\0\0\0\1" + u
    b = p[:4] + b"\0\0" + p[6:h] + new; first = True
    while b:
        n = min(184, len(b)); pad = 184 - n
        af = b"" if pad == 0 else b"\0" if pad == 1 else bytes([pad - 1, 0]) + b"\xff" * (pad - 2)
        out.extend(bytes([0x47, (0x40 if first else 0) | 1, 0, (0x30 if af else 0x10) | count & 15]) + af + b[:n]); b = b[n:]; count += 1; first = False
for i in range(0, len(d) - 187, 188):
    p = d[i:i + 188]
    if (p[1] & 31) << 8 | p[2] != 256: out += p; continue
    if not p[3] & 0x10: continue
    o = 4 + (1 + p[4] if p[3] & 0x20 else 0)
    if p[1] & 0x40:
        if pes: write(pes)
        pes = b""
    if pes is not None: pes += p[o:]
write(pes); open(sys.argv[2], "wb").write(out)
