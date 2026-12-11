"""Comparison page for a BENCH_NOBAR run: python3 make_report.py Results/<run> [note.json]
Reads <run>/table.json (analyze_nobar.py) and writes <run>/report.html, a tall dark page in the style of the
October FFWD-vs-Leah report (FFWD was then called Flick); render it to PNG with headless Chrome (see the end of this file).
note.json (optional): {"speed": {"FFWD": 4.0, "IINA": 2.8, "VLC": 4.0}, "versions": "...", "machine": "..."}
"""
import json, os, sys, html

run = sys.argv[1]
T = {c: {("FFWD" if k == "Flick" else k): v for k, v in ps.items()} for c, ps in json.load(open(os.path.join(run, "table.json"))).items()}   # old tables say Flick
note = json.load(open(sys.argv[2])) if len(sys.argv) > 2 else {}
PLAYERS = ["FFWD", "IINA", "VLC"]
COL = {"FFWD": "#8b6cf6", "IINA": "#5aa9f0", "VLC": "#f0913c"}
METRICS = [  # key, label, unit, lower is better
    ("click_first_ms", "Click the seek bar: new picture on screen", "ms", True),
    ("click_missed", "Clicks with no new picture within 1.4 s (of 36)", "", True),
    ("drag_pps", "Drag the playhead: new positions shown per second", "", False),
    ("drag_freeze_ms", "Drag the playhead: longest freeze", "ms", True),
    ("play1_cpu_pct", "Play at 1×: CPU, app + its video decoder", "%", True),
    ("play1_joules", "Play at 1×: CPU energy per 10 s", "J", True),
    ("play4_speed", "Play at 4×: speed the video actually kept", "×", False),
    ("play4_cpu_pct", "Play at 4×: CPU, app + its video decoder", "%", True),
    ("play4_joules", "Play at 4×: CPU energy per 10 s", "J", True),
    ("mem_none_mb", "Memory: opened, paused", "MB", True),
    ("mem_drag_mb", "Memory: 6 s after a drag", "MB", True),
]
CLIPS = {"DJI_0894-MP4": "H.264 4K30, 93 Mb/s (DJI drone, sunrise coast)",
         "DJI_0705-MP4": "H.264 4K30, 93 Mb/s (DJI drone, cliffs)",
         "DJI_0840-h265-mp4": "HEVC 4K30, 43 Mb/s (DJI drone footage, snowy sunset)"}

def fmt(v, unit):
    if v is None: return "–"
    s = f"{v:.0f}" if v >= 100 or unit in ("ms", "MB") or (v == int(v) and unit != "×") else (f"{v:.2f}" if unit in ("J", "×") else f"{v:.1f}")
    return s + ({"ms": " ms", "MB": " MB", "J": " J", "%": "%", "×": "×"}.get(unit, ""))

wins = {p: 0 for p in PLAYERS}; total = 0
tiles = []
sections = []
for clip, ps in T.items():
    rows = []
    for key, label, unit, low in METRICS:
        vals = {p: ps.get(p, {}).get(key, 0 if key == "click_missed" and p in ps else None) for p in PLAYERS}
        have = {p: v for p, v in vals.items() if v is not None}
        if len(have) < 2: continue
        best = min(have.values()) if low else max(have.values())
        worst = max(have.values()) if low else min(have.values())
        top = max(have.values()) or 1
        winners = [p for p, v in have.items() if abs(v - best) <= abs(best) * 0.05]
        total += 1
        if len(winners) == 1: wins[winners[0]] += 1
        ratio = (worst / best if low else best / worst) if best and worst else None
        chip = "Tie" if len(winners) > 1 else f"{winners[0]} {ratio:.1f}×" if ratio and ratio < 100 else winners[0]
        bars = "".join(
            f'<div class="b"><span class="n">{p}</span><span class="track"><i style="width:{max(1.5, 100 * (v or 0) / top):.1f}%;background:{COL[p]}"></i></span><span class="v">{fmt(v, unit)}</span></div>'
            for p, v in vals.items())
        rows.append(f'<div class="row"><div class="lab">{html.escape(label)}<small>{"lower" if low else "higher"} is better</small></div>'
                    f'<div class="bars">{bars}</div><div class="chip{" tie" if len(winners) > 1 else ""}">{chip}</div></div>')
        if clip == "DJI_0894-MP4" and key in ("click_first_ms", "drag_pps", "drag_freeze_ms", "play1_joules", "play4_speed", "mem_drag_mb") and "FFWD" in have:
            others = " · ".join(f"{p} {fmt(have[p], unit)}" for p in PLAYERS[1:] if p in have)
            tiles.append(f'<div class="tile"><b>{fmt(have["FFWD"], unit)}</b><span>{html.escape(label)}</span><em>{others}</em></div>')
    sections.append(f'<h2><span class="tag">{clip.rsplit("-", 1)[-1].upper()}</span>{html.escape(CLIPS.get(clip, clip))}</h2><div class="card">{"".join(rows)}</div>')

# averages over the clips (each clip a median of its runs): the summary tiles
avg = {}
for p in PLAYERS:
    avg[p] = {}
    for key, label, unit, low in METRICS:
        v = [T[c][p][key] for c in T if key in T[c].get(p, {})]
        if v: avg[p][key] = sum(v) / len(v)
tiles = []
for key in ("click_first_ms", "drag_pps", "drag_freeze_ms", "play1_joules", "play4_speed", "mem_drag_mb"):
    label, unit = next((l, u) for k, l, u, _ in METRICS if k == key)
    if key not in avg["FFWD"]: continue
    others = " · ".join(f"{p} {fmt(avg[p].get(key), unit)}" for p in PLAYERS[1:])
    tiles.append(f'<div class="tile"><b>{fmt(avg["FFWD"][key], unit)}</b><span>{html.escape(label)}</span><em>{others}</em></div>')
speed = note.get("speed", {})
speed_line = ""
if speed:
    speed_line = "<li>At 4×, how far the video really moved per second of clock, from snapshots matched against frames decoded from the clip: " + \
        ", ".join(f"{p} {v:.1f}×" for p, v in speed.items()) + ".</li>"
page = f"""<!doctype html><html><head><meta charset="utf-8"><style>
:root{{--bg:#0f0f14;--card:#17171f;--line:#262633;--ink:#eceaf5;--dim:#9b98ad}}
*{{box-sizing:border-box}} body{{margin:0;background:var(--bg);color:var(--ink);font-family:'SF Pro Text','SF Pro Display','Helvetica Neue',Arial,sans-serif;width:1100px;padding:40px 56px 60px}}
.kick{{font:600 12px/1 'SF Mono',Menlo,monospace;letter-spacing:.12em;color:#9d87ff;text-transform:uppercase}}
h1{{font:800 46px/1.05 'SF Pro Display','Helvetica Neue',sans-serif;margin:14px 0 16px;letter-spacing:-.02em}}
p.lead{{color:#c9c6d8;font-size:17px;line-height:1.55;max-width:760px;margin:0 0 14px}}
.score{{font:500 18px/1.5 'SF Mono',Menlo,monospace;color:#d6d3e6;margin:6px 0 26px}}
.tiles{{display:grid;grid-template-columns:repeat(3,1fr);gap:14px;margin-bottom:34px}}
.tile{{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:16px 18px}}
.tile b{{display:block;font:600 28px/1.1 'SF Mono',Menlo,monospace;color:#fff}} .tile span{{display:block;color:var(--dim);font-size:13.5px;margin-top:8px;line-height:1.4}}
.tile em{{display:block;font-style:normal;color:#77748a;font:12.5px 'SF Mono',Menlo,monospace;margin-top:6px}}
h2{{font:600 17px/1 'SF Pro Display',sans-serif;margin:30px 0 12px;display:flex;align-items:center;gap:10px}}
.tag{{font:600 11px/1 'SF Mono',Menlo,monospace;background:#23232e;color:#a9a6bb;padding:5px 7px;border-radius:5px}}
.card{{background:var(--card);border:1px solid var(--line);border-radius:14px;overflow:hidden}}
.row{{display:grid;grid-template-columns:340px 1fr 110px;align-items:center;gap:18px;padding:13px 18px;border-top:1px solid var(--line)}} .row:first-child{{border-top:0}}
.lab{{font-weight:600;font-size:15px;line-height:1.3}} .lab small{{display:block;font-weight:400;color:var(--dim);font-size:12.5px;margin-top:3px}}
.b{{display:grid;grid-template-columns:44px 1fr 74px;align-items:center;gap:10px;font:12.5px 'SF Mono',Menlo,monospace;height:19px}}
.b .n{{color:var(--dim)}} .b .v{{text-align:right;color:#e3e1ee}}
.track{{height:7px}} .track i{{display:block;height:7px;border-radius:4px}}
.chip{{justify-self:end;font:600 12px/1 'SF Mono',Menlo,monospace;color:#6ee0a8;border:1px solid #2f6b50;padding:6px 9px;border-radius:99px;white-space:nowrap}}
.chip.tie{{color:#c3c0d2;border-color:#4a4858}}
.method{{margin-top:36px;color:#c9c6d8;font-size:14.5px;line-height:1.6}} .method h3{{font:700 22px 'SF Pro Display',sans-serif;color:#fff;margin:0 0 10px}}
.method li{{margin-bottom:8px}} code{{font:13px 'SF Mono',Menlo,monospace;background:#23232e;padding:1px 5px;border-radius:4px}}
</style></head><body>
<div class="kick">Black-box benchmark · {html.escape(note.get("machine", "MacBook Pro, M1 Max"))} · run "{os.path.basename(os.path.normpath(run))}"</div>
<h1>FFWD vs IINA vs VLC:<br>4K playback, seeking and efficiency</h1>
<p class="lead">All three players got the same real mouse and keyboard input in the same 1600×900 window, on the same 4K drone clips straight from the camera. The screen was recorded and every seeking figure comes from what actually appeared on screen, matched against the clip's own frames; CPU time and energy come from the kernel's own per-process accounting, counting each player plus the system video decoder working for it.</p>
<div class="score">Of {total} comparisons: FFWD ahead in {wins["FFWD"]}, IINA in {wins["IINA"]}, VLC in {wins["VLC"]}, within 5% in {total - sum(wins.values())}.</div>
<h2 style="margin-top:4px">Average of the three clips</h2><div class="tiles">{"".join(tiles)}</div>
{"".join(sections)}
<div class="method"><h3>Method</h3><ul>
<li>Each test repeated 3 times with the players interleaved; each clip shows the median of its runs, and the averages at the top are the mean of the clips (memory: two clips).</li>
<li>No barcode: the clips are the owner's untouched files, opened in place through a fresh symlink per run. IINA still resumed by the real file behind the link (position and speed), so its playback tests start it with resume turned off. Every captured picture is matched against the clip's own frames (16×9 thumbnails of the top of the picture, clear of every player's controls, by normalised correlation), which tells which part of the clip is on screen. A click counts once the picture jumps to the new place; a drag counts each new position (3 or more frames on from the last); playback speed is how far the matched frame moved per second of clock. Frames per second, and speed at 1×, are not reported: without a barcode, neighbouring frames of a slow drone shot can't always be told apart.</li>
<li>Click: the same 12 spots on the seek bar in every run, 1.6 s apart. Drag: the playhead swept from 5% to 95% in 3 s. Play: 0.8 s to settle, then 10 s measured. 4× in IINA and VLC is set at launch (<code>--mpv-speed=4</code>, <code>--rate=4</code>); FFWD uses its 4 key.</li>
<li>Caveats: in all three runs on the sunrise clip VLC showed only two pictures during the 3-second drag, while on the cliffs clip it updated every 0.1–0.15 s; the harness drags at a perfectly steady speed with no pauses, which may not match how VLC behaves under a hand. Neighbouring frames that look alike can make the matcher count a jump that isn't one; this mostly flatters IINA, whose positions sometimes step backwards.</li>
<li>Memory: app plus the system video decoder services, 6 s after each action, measured in one earlier session the same evening (two clips).</li>
<li>{html.escape(note.get("versions", "FFWD 0.3.1, IINA 1.5.2, VLC 3.0.24"))}. VLC was launched with <code>--no-macosx-video-autoresize</code> so its window stays 1600 wide like the others. Harness: <code>Bench/suite.sh</code> with <code>BENCH_NOBAR=1</code>.</li>
</ul></div></body></html>"""
open(os.path.join(run, "report.html"), "w").write(page)
print(os.path.join(run, "report.html"))
# PNG: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --hide-scrollbars \
#   --window-size=1100,6000 --screenshot=report.png file:///…/report.html   (then trim the bottom)
