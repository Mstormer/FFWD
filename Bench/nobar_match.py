"""Which frame of the clip each captured picture shows (BENCH_NOBAR runs): match the run's 16x9 thumbnails (rows 1-5,
clear of controls) against the clip's own frames by normalised correlation, which ignores each player's brightness
and gamma. Reference: ffmpeg -i CLIP -vf "scale=16:9:flags=area,format=gray" -f rawvideo Results/ref/NAME.gray"""
import numpy as np, os
_cache = {}
def ref(name):
    if name not in _cache:
        r = np.fromfile(os.path.join(os.path.dirname(__file__), "..", "Results", "ref", name + ".gray"), np.uint8).reshape(-1, 9, 16)
        v = r[:, 1:6, :].reshape(len(r), -1).astype(float)
        v -= v.mean(1, keepdims=True); v /= np.linalg.norm(v, axis=1, keepdims=True) + 1e-9
        _cache[name] = v
    return _cache[name]
def positions(d, name):
    """[(t, frame index, correlation)] for every capture of run d."""
    R = ref(name)
    T = np.array([th for _, th in d["thumbs"]], float).reshape(-1, 9, 16)[:, 1:6, :].reshape(len(d["thumbs"]), -1)
    T -= T.mean(1, keepdims=True); T /= np.linalg.norm(T, axis=1, keepdims=True) + 1e-9
    C = T @ R.T
    idx = C.argmax(1)
    return [(t, int(i), float(C[k, i])) for k, ((t, _), i) in enumerate(zip(d["thumbs"], idx))]
