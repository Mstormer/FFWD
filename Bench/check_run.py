# exit 1 if a run looks broken (player never responded or barcode unreadable most of the time)
import json, sys, os
d = json.load(open(sys.argv[1]))
fr = d["frames"]
if os.environ.get("BENCH_NOBAR"):   # pictures numbered by change: the player responded if they changed after the start
    t0 = next((e["t"] for e in d["inputs"] if e["kind"] == "start"), 0)
    after = [f for t, f in fr if t >= t0]
    n = (after[-1] - after[0]) if after else 0
    print(f"  check: {n} picture changes after the start")
    sys.exit(0 if n > 3 else 1)
import analyze
valid = sum(1 for _, f in fr if f >= 0) / max(1, len(fr))
r = analyze.summarise(d)
resp = r.get("updates_per_s") or r.get("responded") or r.get("shown_per_s") or 0
print(f"  check: valid={valid:.2f} response={resp}")
# A player that shows no new picture while dragging but lands on the drop point at release is a real 0 (VLC on the
# 93 Mbit/s 4K H.264 clip, 2026-12-10), not a broken run: pass a drag whose picture moved after the input started.
t0 = next((e["t"] for e in d["inputs"] if e["kind"] == "start"), 0)
moved = len({f for t, f in fr if t >= t0 and f >= 0}) > 1
sys.exit(0 if valid > 0.3 and (resp > 0 or (d.get("scenario") in ("drag", "draghand") and moved)) else 1)
