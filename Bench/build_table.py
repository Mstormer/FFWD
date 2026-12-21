"""The published comparison from barcoded runs, in the shape of the earlier table.json / averages.json:
    python3 build_table.py OUTDIR SEEK_RUN [PLAY_RUN] [DRAG_RUN] [POWER_RUN]
Click and drag (and memory.tsv) come from SEEK_RUN; play 1x/4x from PLAY_RUN (default SEEK_RUN); with DRAG_RUN, drag comes
from its hand-like drags (draghand: bursts with short holds, as a hand moves) instead of SEEK_RUN's steady drag. Every figure is
read off the barcode on screen (analyze.py). Per clip and player: click = median of all answered clicks of all runs,
missed = clicks with no new picture before the next click, summed over runs; the rest = median of the runs.
Memory = app + the decoders it started, settled, from memory.tsv (one pass, two clips). Writes OUTDIR/table.json,
averages.json (mean of the clips; memory over its two clips; missed = total) and tally.json (a lead needs > 5 %).
With POWER_RUN (power.sh + power.py: powermetrics, CPU and GPU), playN_power_w = the whole Mac's power while playing minus
the quiet-Mac reading of the same round, median of the rounds, in W (below zero reads as 0); it replaces CPU-only energy."""
import glob, json, os, statistics, sys
PLAYERS = tuple(__import__("os").environ.get("TABLE_PLAYERS", "FFWD IINA VLC").split())   # TABLE_PLAYERS="FFWD Movist"
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from analyze import summarise
FFWD = lambda p: "FFWD" if p == "Flick" else p   # results from before the rename say Flick

out, seek = sys.argv[1], sys.argv[2]
play = sys.argv[3] if len(sys.argv) > 3 else seek
drag = sys.argv[4] if len(sys.argv) > 4 and sys.argv[4] != "-" else None
power = sys.argv[5] if len(sys.argv) > 5 else None
os.makedirs(out, exist_ok=True)
CLIP = lambda v: v.replace("-bar", "").replace(".", "-")      # DJI_0894-bar.mp4 -> DJI_0894-mp4
acc = {}
def put(v, p, k, x): acc.setdefault(CLIP(v), {}).setdefault(p, {}).setdefault(k, []).append(x)

files = [f for f in glob.glob(os.path.join(seek, "raw", "*-[0-9].json")) if "-click-" in f or (not drag and "-drag-" in f)]
if drag: files += [f for f in glob.glob(os.path.join(drag, "raw", "*-[0-9].json")) if "-draghand-" in f]
files += [f for f in glob.glob(os.path.join(play, "raw", "*-[0-9].json")) if "-play1-" in f or "-play4-" in f]
for f in sorted(files):
    r = summarise(json.load(open(f))); v, p, sc = r["video"], FFWD(r["player"]), r["scenario"]
    if sc == "click":
        for x in r["first_each_ms"]: put(v, p, "click_first_ms", x)
        put(v, p, "click_missed", r["clicks"] - r["responded"]); put(v, p, "clicks", r["clicks"])
    elif sc in ("drag", "draghand"):
        put(v, p, "drag_pps", r["updates_per_s"]); put(v, p, "drag_freeze_ms", r["max_moving_freeze_ms"] if sc == "draghand" else r["max_freeze_ms"])
    else:
        put(v, p, sc + "_cpu_pct", r["cpu_pct"]); put(v, p, sc + "_joules", r["energy_j_per_10s"])
        put(v, p, sc + "_dropped_pct", r["dropped_pct"] or 0.0)
        put(v, p, sc + "_speed", r["speed_ratio"] * r["rate"])
if power:
    P = json.load(open(os.path.join(power, "power.json")))
    quiet = {r["rep"]: r for r in P.get("idle", [])}
    for key, runs in P.items():
        if key == "idle": continue
        p, rest = key.split("-", 1); v, sc = rest.rsplit("-", 1)            # FFWD-DJI_0705-bar-play1
        for r in runs:
            q = quiet.get(r["rep"]) or min(quiet.values(), key=lambda x: abs(x["rep"] - r["rep"]))
            put(v + ".mp4", FFWD(p), sc + "_power_w", max(0.0, (r["comb"] - q["comb"]) / 1000))
mem = os.path.join(seek, "memory.tsv")
if os.path.exists(mem):
    for line in open(mem).read().splitlines()[1:]:
        p, v, ph, ba, bv, sa, sv = line.split("\t")
        if ph in ("none", "drag"): put(v, FFWD(p), "mem_" + ph + "_mb", int(sa) + int(sv))

T = {}
for clip, ps in sorted(acc.items()):
    for p, m in ps.items():
        row = {k: (sum(x) if k in ("click_missed", "clicks") else round(statistics.median(x), 2)) for k, x in m.items()}
        row["n"] = {k: len(x) for k, x in m.items()}
        T.setdefault(clip, {})[p] = row
A = {}
for p in PLAYERS:
    keys = {k for c in T.values() for k in c.get(p, {}) if k != "n"}
    A[p] = {k: (sum(T[c][p][k] for c in T if k in T[c][p]) if k in ("click_missed", "clicks") else
                round(statistics.mean(T[c][p][k] for c in T if k in T[c][p]), 2)) for k in sorted(keys)}
LOW = {"click_first_ms", "click_missed", "drag_freeze_ms", "play1_cpu_pct", "play4_cpu_pct",
       "play4_dropped_pct", "mem_none_mb", "mem_drag_mb"} | ({"play1_power_w", "play4_power_w"} if power else {"play1_joules", "play4_joules"})
HIGH = {"drag_pps", "play4_speed"}
tally = {"FFWD": 0, "IINA": 0, "VLC": 0, "even": 0}
for c in list(T) + ["avg"]:
    src = A if c == "avg" else T[c]
    for k in LOW | HIGH:
        vals = {p: src[p].get(k) for p in src if src[p].get(k) is not None}
        if len(vals) < 3: continue
        order = sorted(vals, key=lambda p: vals[p], reverse=k in HIGH)
        a, b = vals[order[0]], vals[order[1]]
        ahead = abs(a - b) > 0.05 * max(abs(a), abs(b)) if max(abs(a), abs(b)) else False
        if c != "avg": tally[order[0] if ahead else "even"] += 1
json.dump(T, open(os.path.join(out, "table.json"), "w"), indent=1)
json.dump(A, open(os.path.join(out, "averages.json"), "w"), indent=1)
json.dump(tally, open(os.path.join(out, "tally.json"), "w"), indent=1)
for c, ps in list(T.items()) + [("average", A)]:
    print(f"\n{c}")
    keys = sorted({k for v in ps.values() for k in v if k != "n"})
    for k in keys: print(k.ljust(20) + "".join(str(ps[p].get(k, "-")).rjust(10) for p in PLAYERS))
print("\ntally (per clip, lead > 5 %):", tally)
