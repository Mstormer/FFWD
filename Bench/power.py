#!/usr/bin/env python3
"""Reads a power.sh run: per player, clip and speed, mean whole-machine CPU, GPU and ANE power (mW) over the measured
stretch, minus the idle baseline, plus WindowServer's and the player's own energy impact and GPU time."""
import json, plistlib, sys, glob, os, statistics as st
from datetime import datetime, timezone

run = sys.argv[1]
def samples(path):
    data = open(path, 'rb').read()
    for chunk in data.split(b'\0'):
        chunk = chunk.strip()
        if chunk:
            try: yield plistlib.loads(chunk)
            except Exception: pass
def ts(s):
    t = s.get('timestamp')
    return t.replace(tzinfo=timezone.utc).timestamp() if isinstance(t, datetime) and t.tzinfo is None else (t.timestamp() if isinstance(t, datetime) else None)   # plistlib: naive UTC

def num(d, *keys):
    for k in keys:
        v = d.get(k)
        if isinstance(v, (int, float)): return float(v)
    return None
def shown(jfile):
    """Share of video frames shown during the short captured stretch before measuring. Only the playing stretch counts:
    a jump of more than 30 frames (the player landing on its start position, or a loop) starts a new stretch, and the
    longest stretch is scored, bar numbers seen ÷ bar range."""
    j = json.load(open(jfile))
    ps = [e['t'] for e in j.get('inputs', []) if e.get('kind') == 'playStart' and 't' in e]
    t0 = (ps[-1] + 0.3) if ps else -1              # frames from before Play (the player landing on its start) don't count
    f = sorted({b for t, b in j.get('frames', []) if b >= 0 and t >= t0})
    return len(f) / (f[-1] - f[0] + 1) if len(f) > 10 else None

PLAYER_PROCS = {'FFWD': ['FFWD'], 'IINA': ['IINA', 'mpv'], 'VLC': ['VLC'], 'Movist': ['Movist Pro']}
def reading(pmfile, jfile):
    j = json.load(open(jfile))
    if j.get('idle'): a, b = j['measureStart'], j['measureEnd']
    else:
        ev = {e['kind']: e for e in j.get('inputs', [])}
        a, b = ev['measureStart']['epoch'], ev['measureEnd']['epoch']
    rows = []
    for s in samples(pmfile):
        t = ts(s)
        if t is None or not (a + 0.5 <= t <= b + 0.5): continue   # a sample's timestamp is the end of its second
        p = s.get('processor', {})
        cpu = num(p, 'cpu_power'); gpu = num(p, 'gpu_power') or num(s.get('gpu', {}), 'gpu_power')
        ane = num(p, 'ane_power') or 0.0; comb = num(p, 'combined_power')
        ws = pl = wsg = plg = 0.0
        for task in s.get('tasks', []):
            n = task.get('name', '')
            e = num(task, 'energy_impact_per_s', 'energy_impact') or 0.0; g = 0.0   # no per-task GPU time in this macOS's powermetrics
            if n == 'WindowServer': ws += e; wsg += g
            elif n in PLAYER_PROCS.get(jfile.split('/')[-1].split('-')[0], []) or n.startswith('VTDecoderXPCService'): pl += e; plg += g
        rows.append(dict(cpu=cpu or 0, gpu=gpu or 0, ane=ane, comb=comb if comb is not None else (cpu or 0) + (gpu or 0) + ane,
                         ws=ws, wsg=wsg, pl=pl, plg=plg))
    if not rows: return None
    # median, not mean: one-second spikes from background apps (Spotlight, PDF thumbnails…) would otherwise swamp the reading
    return {k: st.median(r[k] for r in rows) for k in rows[0]} | {'n': len(rows)}

res = {}
for jf in sorted(glob.glob(f'{run}/raw/*.json')):
    name = os.path.basename(jf)[:-5]; pf = f'{run}/pm/{name}.plist'
    if not os.path.exists(pf): continue
    r = reading(pf, jf)
    if r is None: print('no samples in window:', name); continue
    r['rep'] = int(name.rsplit('-', 1)[1]); r['shown'] = shown(jf)
    key = 'idle' if name.startswith('idle') else name.rsplit('-', 1)[0]
    res.setdefault(key, []).append(r)
# each run minus the quiet-Mac reading of its own round: background load drifts between rounds
idle = {r['rep']: r for r in res.get('idle', [])}
def over(r, k):
    i = idle.get(r['rep']) or (min(idle.values(), key=lambda x: abs(x['rep'] - r['rep'])) if idle else None)
    return r[k] - i[k] if i else float('nan')
print(f"{'run':32} {'n':>2} {'total mW':>9} {'over quiet':>10} {'GPU over':>9} {'CPU over':>9} {'player impact':>13} {'frames shown':>12}")
for key, rs in sorted(res.items(), key=lambda kv: (kv[0].split('-', 1)[-1], kv[0])):
    m = lambda f: st.median(f(r) for r in rs)
    sh = [r['shown'] for r in rs if r['shown'] is not None]
    print(f"{key:32} {len(rs):>2} {m(lambda r: r['comb']):>9.0f} {m(lambda r: over(r, 'comb')):>10.0f} {m(lambda r: over(r, 'gpu')):>9.0f} "
          f"{m(lambda r: over(r, 'cpu')):>9.0f} {m(lambda r: r['pl']):>13.1f} {(f'{st.median(sh):.0%}' if sh else '-'):>12}")
json.dump(res, open(f'{run}/power.json', 'w'), indent=1)
