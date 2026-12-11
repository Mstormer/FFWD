#!/bin/zsh
# race.sh OUTDIR PLAYER… : the promo's side-by-side takes. Each player opens the cliffs clip (a fresh symlink to the
# owner's file, never a copy) in a 1600x900 window on the test screen, recorded at 2x, then gets the same four
# clicks and the same drag (bench.swift scenario "race"). Drives the real mouse and keyboard.
set -e
cd "${0:A:h}"
OUT=${1:A}; shift
typeset -A BAR; source ./bars.env
for P in "$@"; do
  for a in Flick IINA VLC; do pkill -x $a 2>/dev/null || true; done; pkill -f iina-cli 2>/dev/null || true; sleep 1.5
  c=$HOME/Library/Caches/FlickBench/race-$P-$(date +%s)-DJI_0705.MP4
  ln -s "$(readlink $HOME/Library/Caches/FlickBench/src/DJI_0705.MP4)" $c
  BENCH_NOBAR=1 BENCH_X=${RACE_X:--1760} BENCH_Y=${RACE_Y:--531} BENCH_SCALE=1 RACE_OUT=$OUT/$P.mov ./bench $P $c race $OUT/$P.json --bar ${BAR[$P]}
done
for a in Flick IINA VLC; do pkill -x $a 2>/dev/null || true; done
cd "${0:A:h}" && ./pointer-home
