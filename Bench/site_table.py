"""The site's "Every figure" table bodies from a published run: python3 site_table.py Results/published-<date>
Reads table.json and averages.json (build_table.py); a lead needs more than 5 %, as in the tally."""
import json, os, sys
run = sys.argv[1]
T = json.load(open(os.path.join(run, "table.json"))); A = json.load(open(os.path.join(run, "averages.json")))
fix = lambda d: {("FFWD" if k == "Flick" else k): v for k, v in d.items()}   # tables from before the rename say Flick
T = {c: fix(ps) for c, ps in T.items()}; A = fix(A)
P = ["FFWD", "IINA", "VLC"]
ROWS = [("click_first_ms", "Click the seek bar: new picture on screen", "ms", True),
        ("click_missed", "Clicks with no new picture before the next click", "", True),
        ("drag_pps", "Drag the playhead: new positions shown per second", "", False),
        ("drag_freeze_ms", "Drag the playhead: longest freeze", "ms", True),
        ("play1_cpu_pct", "Play at 1×: CPU, app and its video decoder", "%", True),
        ("play1_power_w", "Play at 1×: power added, CPU and GPU", "W", True),
        ("play4_speed", "Play at 4×: speed the video actually kept", "×", False),
        ("play4_dropped_pct", "Play at 4×: frames skipped", "%s", True),
        ("play4_cpu_pct", "Play at 4×: CPU, app and its video decoder", "%", True),
        ("play4_power_w", "Play at 4×: power added, CPU and GPU", "W", True),
        ("mem_none_mb", "Memory: opened, paused*", "MB", True),
        ("mem_drag_mb", "Memory: 6 s after a drag*", "MB", True)]
CLIPS = [("DJI_0894-mp4", "Sunrise coast", "H.264, 4K30, 93 Mb/s"), ("DJI_0705-mp4", "Cliffs", "H.264, 4K30, 93 Mb/s"),
         ("DJI_0840-h265-mp4", "Snowy sunset", "HEVC, 4K30, 43 Mb/s")]
def fmt(v, u):
    if u == "ms" or u == "MB": return f"{v:,.0f} {u}"
    if u == "%": return f"{v:.1f} %"
    if u == "%s": return f"{v:.1f} %" if v >= 1 or v == 0 else f"{v:.2f} %"
    if u == "J": return f"{v:.2f} J"
    if u == "W": return f"{v:.2f} W"
    if u == "×": return f"{v:.2f}×"
    return f"{v:.0f}" if (v >= 100 or v == int(v)) else f"{v:.1f}"
def body(src, head, note):
    out = [f'<tbody><tr class="clip"><th colspan="5" scope="rowgroup">{head} <span>{note}</span></th></tr>']
    for k, label, u, low in ROWS:
        vals = {p: src[p].get(k) for p in P}
        if any(v is None for v in vals.values()): continue
        order = sorted(P, key=lambda p: vals[p], reverse=not low)
        a, b = vals[order[0]], vals[order[1]]
        ahead = max(abs(a), abs(b)) > 0 and abs(a - b) > 0.05 * max(abs(a), abs(b))
        tds = "".join(f'<td class="best">{fmt(vals[p], u)}</td>' if ahead and p == order[0] else f"<td>{fmt(vals[p], u)}</td>" for p in P)
        out.append(f'<tr><th scope="row">{label}</th>{tds}<td class="v">{order[0] if ahead else "Within 5 %"}</td></tr>')
    return "\n".join(out + ["</tbody>"])
print(body(A, "Average of the three clips", "mean of the clip medians; memory: two clips; missed clicks: total of 108"))
for c, head, note in CLIPS: print(body(T[c], head, note))
