"""Summarise BENCH_NOBAR runs (the owner's own footage, no barcode):
    python3 analyze_nobar.py Results/<run> [Results/<run with memory.tsv>]
Each capture carries a 16x9 thumbnail; nobar_match.py tells which frame of the clip it shows. Counting raw picture
changes is not used: dithering and control animations change pictures too. So:
  click   first capture after the press whose top rows differ from the picture before by more than 5 (a jump to a new
          place in the clip; noise stays under 3)
  drag    while the playhead sweeps 5%→95% in 3 s: new positions per second (matched frame moves by 3+ frames) and the
          longest wait between them
  play    how far the video really moved per second of clock (matched frames), with CPU and energy
Prints a table per clip and writes <run>/table.json.
"""
import json, glob, os, statistics, sys
import numpy as np
sys.path.insert(0, os.path.dirname(__file__))
import nobar_match as M

run = sys.argv[1]; memrun = sys.argv[2] if len(sys.argv) > 2 else run
rows = {}
def put(video, p, k, v): rows.setdefault((video, p), {}).setdefault(k, []).append(v)

def top(th): return np.array(th, float).reshape(9, 16)[1:6].ravel()

for path in sorted(glob.glob(os.path.join(run, "raw", "*.json"))):
    d = json.load(open(path))
    if "thumbs" not in d: continue
    p, sc = d["player"], d["scenario"]
    video = os.path.basename(path)[len(p) + 1:].rsplit("-", 2)[0]
    ref = video.rsplit("-", 1)[0]                       # DJI_0894-MP4 -> DJI_0894
    th = [(t, top(x)) for t, x in d["thumbs"]]
    ins = d["inputs"]
    if sc == "click":
        downs = [e["t"] for e in ins if e["kind"] == "down"]
        for i, t in enumerate(downs):
            before = [x for tt, x in th if tt < t]
            if not before: continue
            b = before[-1]; end = downs[i + 1] - 0.2 if i + 1 < len(downs) else t + 1.5
            hit = next((tt for tt, x in th if t <= tt <= end and np.abs(x - b).mean() > 5), None)
            if hit is None: put(video, p, "click_missed", 1)
            else: put(video, p, "click_first_ms", (hit - t) * 1000)
    elif sc == "drag":
        t0 = next(e["t"] for e in ins if e["kind"] == "dragStart"); t1 = next(e["t"] for e in ins if e["kind"] == "dragRest")
        pos = [x for x in M.positions(d, ref) if t0 <= x[0] <= t1]
        ups, last = [], None
        for t, i, c in pos:
            if last is None or abs(i - last) >= 3: ups.append(t); last = i
        put(video, p, "drag_pps", len(ups) / (t1 - t0))
        pts = [t0] + ups + [t1]
        put(video, p, "drag_freeze_ms", max(b - a for a, b in zip(pts, pts[1:])) * 1000)
    elif sc.startswith("play"):
        pb = d["playback"]
        t0 = next(e["t"] for e in ins if e["kind"] == "measureStart"); t1 = next(e["t"] for e in ins if e["kind"] == "measureEnd")
        pos = [x for x in M.positions(d, ref) if t0 <= x[0] <= t1]
        if len(pos) > 1:
            put(video, p, sc + "_speed", (pos[-1][1] - pos[0][1]) / 29.97 / (pos[-1][0] - pos[0][0]))
        put(video, p, sc + "_cpu_pct", (pb["appCPU"] + pb["vtCPU"]) / pb["seconds"] * 100)
        put(video, p, sc + "_joules", pb["appJoules"] + pb["vtJoules"])

mem = os.path.join(memrun, "memory.tsv")
if os.path.exists(mem):
    for line in open(mem).read().splitlines()[1:]:
        p, v, ph, ba, bv, sa, sv = line.split("\t")
        put(v.replace(".", "-"), p, "mem_" + ph + "_mb", int(sa) + int(sv))

out = {}
for (video, p), m in sorted(rows.items()):
    out.setdefault(video, {})[p] = {k: (round(statistics.median(v), 2) if k != "click_missed" else len(v)) for k, v in m.items()}
    out[video][p]["n"] = {k: len(v) for k, v in m.items()}
json.dump(out, open(os.path.join(run, "table.json"), "w"), indent=1)
for video, ps in out.items():
    print(f"\n{video}")
    keys = sorted({k for v in ps.values() for k in v if k != "n"})
    print("metric".ljust(18) + "".join(p.rjust(10) for p in ps))
    for k in keys:
        print(k.ljust(18) + "".join(str(ps[p].get(k, "-")).rjust(10) for p in ps))
