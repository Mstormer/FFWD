"""The site's "Every figure" table bodies from a published run: python3 site_table.py Results/published-<date>
Reads table.json (build_table.py) and power.json (power.py, for whole mW); a lead needs more than 5 %, as in the tally,
which is counted here again from the unrounded figures. With --json, prints every figure instead."""
import json, os, statistics, sys
run = sys.argv[1]
T = json.load(open(os.path.join(run, "table.json"))); PW = json.load(open(os.path.join(run, "power.json")))
P = [p for p in ("FFWD", "Movist", "IINA", "VLC") if p in next(iter(T.values()))]
NAME = {"Movist": "Movist Pro"}
quiet = {r["rep"]: r["comb"] for r in PW["idle"]}
for c, ps in T.items():
    for p in ps:
        for s in ("play1", "play4"):
            runs = PW[f"{p}-{c[:-4]}-bar-{s}"]
            ps[p][s + "_mw"] = statistics.median(r["comb"] - quiet[r["rep"]] for r in runs)
ROWS = [("click_first_ms", "Click the seek bar: new picture on screen", "ms", True),
        ("click_missed", "Clicks with no new picture before the next click", "", True),
        ("drag_pps", "Drag the playhead: new positions shown per second", "", False),
        ("drag_freeze_ms", "Drag the playhead: longest freeze", "ms", True),
        ("play1_cpu_pct", "Play at 1×: CPU, app and its video decoder", "%", True),
        ("play1_mw", "Play at 1×: CPU and GPU power over the idle desktop, full screen", "mW", True),
        ("play4_speed", "Play at 4×: speed the video actually kept", "×", False),
        ("play4_dropped_pct", "Play at 4×: frames skipped", "%s", True),
        ("play4_cpu_pct", "Play at 4×: CPU, app and its video decoder", "%", True),
        ("play4_mw", "Play at 4×: CPU and GPU power over the idle desktop, full screen", "mW", True),
        ("mem_none_mb", "Memory: opened, paused*", "MB", True),
        ("mem_drag_mb", "Memory: 6 s after a drag*", "MB", True)]
A = {p: {k: (sum if k == "click_missed" else statistics.mean)([T[c][p][k] for c in T if k in T[c][p]]) for k, *_ in ROWS} for p in P}
CLIPS = [("DJI_0894-mp4", "Sunrise coast", "MP4, H.264, 4K30, 93 Mb/s"), ("DJI_0705-mp4", "Cliffs", "MP4, H.264, 4K30, 93 Mb/s"),
         ("DJI_0840-h265-mp4", "Snowy sunset", "MP4, HEVC (H.265), 4K30, 43 Mb/s")]
def fmt(v, u):
    if u in ("ms", "MB", "mW"): return f"{v:,.0f} {u}"
    if u == "%": return f"{v:.1f} %"
    if u == "%s": return f"{v:.1f} %" if v >= 1 or v == 0 else f"{v:.2f} %"
    if u == "×": return f"{v:.2f}×"
    return f"{v:.0f}" if (v >= 100 or v == int(v)) else f"{v:.1f}"
def lead(src, k, low):
    order = sorted(P, key=lambda p: src[p][k], reverse=not low)
    a, b = src[order[0]][k], src[order[1]][k]
    return order[0] if max(abs(a), abs(b)) > 0 and abs(a - b) > 0.05 * max(abs(a), abs(b)) else None
def body(src, head, note):
    out = [f'<tbody><tr class="clip"><th colspan="{len(P) + 2}" scope="rowgroup">{head} <span>{note}</span></th></tr>']
    for k, label, u, low in ROWS:
        if any(k not in src[p] for p in P): continue
        w = lead(src, k, low)
        tds = "".join(f'<td class="best">{fmt(src[p][k], u)}</td>' if p == w else f"<td>{fmt(src[p][k], u)}</td>" for p in P)
        out.append(f'<tr><th scope="row">{label}</th>{tds}<td class="v">{NAME.get(w, w) if w else "Within 5 %"}</td></tr>')
    return "\n".join(out + ["</tbody>"])
if "--json" in sys.argv:
    tally = {}
    for c, *_ in CLIPS:
        for k, _, _, low in ROWS:
            if k in T[c][P[0]]: w = lead(T[c], k, low) or "even"; tally[w] = tally.get(w, 0) + 1
    print(json.dumps({"clips": {n: {p: {k: T[c][p].get(k) for k, *_ in ROWS} for p in P} for c, n, _ in CLIPS}, "average": A, "tally": tally}))
else:
    print(body(A, "Average of the three clips", "mean of the clip medians; memory: two clips; missed clicks: total of 108"))
    for c, head, note in CLIPS: print(body(T[c], head, note))
