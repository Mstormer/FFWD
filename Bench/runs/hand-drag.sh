#!/bin/zsh
# The drag test with a hand-like drag (bench.swift "draghand": the steady drag's path and times, moved in bursts of
# 150–300 ms with holds of 80–200 ms, from a fixed seed). The steady drag never stops, and VLC shows no new picture
# until the pointer stops, so it scored 0 a second; a hand hesitates, and VLC catches up at each hesitation (owner,
# 2026-12-11: "when I scrub in VLC, it ABSOLUTELY updates the screen 2-3x a second"). FFWD, IINA and VLC take turns
# inside every repeat. Same barcoded clips as full-run.sh.
#   zsh hand-drag.sh [run-name]     (default hand-drag-<date>); TEST_LOCK as below; drives the real pointer
B=${BENCH_ROOT:-${0:A:h:h:h}}   # the folder holding Bench, build/FFWD.app, LinkSrc.noindex and Results
# TEST_LOCK=<command prefix>: run the whole script under a machine-wide test lock (the owner's: test-lock.py solo)
[[ -n ${TEST_LOCK:-} && -z ${INLOCK:-} ]] && exec env INLOCK=1 ${=TEST_LOCK} /bin/zsh ${0:A} "$@"
cd $B/Bench || exit 1
export FFWD_APP=${FFWD_APP:-$B/build/FFWD.app}
RUN=${1:-hand-drag-$(date +%Y%m%d)}; OUT=../Results/$RUN; mkdir -p $OUT; LOG=$OUT/load.log
CLIPS=(DJI_0894-bar.mp4 DJI_0705-bar.mp4 DJI_0840-h265-bar.mp4)
for c in $CLIPS; do [[ -e $B/LinkSrc.noindex/$c ]] || { echo "missing $c" | tee -a $LOG; exit 2; }; done
free_gb() { df -g / | awk 'NR==2{print $4}'; }
procs() { ps -axo stat=,command= | grep -iE "blender|ffmpeg" | grep -viE "grep|mcp-for-blender|blender-thumbnailer" | awk '$1 !~ /^T/' | wc -l | tr -d ' '; }   # paused processes use no CPU
load1() { sysctl -n vm.loadavg | awk '{print $2}'; }
[[ $(free_gb) -lt 4 ]] && { echo "disk under 4 GB: stop" | tee -a $LOG; exit 2; }
echo "$(date +%T) FFWD $(defaults read $FFWD_APP/Contents/Info CFBundleShortVersionString)" | tee -a $LOG
quiet() {   # no running render or encode for 60 s in a row
  local calm=0; while (( calm < 12 )); do if [[ $(procs) == 0 ]]; then calm=$(( calm + 1 )); else calm=0; fi; sleep 5; done; }
sc=draghand
for v in $CLIPS; do for attempt in 1 2 3 4 5 6; do
  quiet
  echo "$(date +%T) START $v $sc try $attempt load $(load1) free $(free_gb)" | tee -a $LOG
  rm -f $OUT/.contam
  ( while true; do [[ $(procs) != 0 ]] && echo 1 > $OUT/.contam; sleep 2; done ) & mon=$!
  LINK=1 MEMORY=0 PLAYERS="${RUN_PLAYERS:-FFWD IINA VLC}" VIDEOS="$v" SCENARIOS="$sc" ./suite.sh $RUN 3 > /dev/null 2>&1
  kill $mon 2>/dev/null; wait $mon 2>/dev/null
  c=$(cat $OUT/.contam 2>/dev/null || echo 0)
  n=$(ls $OUT/raw/*-${v%.*}-${v##*.}-$sc-*.json 2>/dev/null | wc -l | tr -d ' ')
  echo "$(date +%T) END $v $sc results $n contaminated $c" | tee -a $LOG
  [[ $c == 0 ]] && break
  for f in $OUT/raw/*-${v%.*}-${v##*.}-$sc-*.json; do /usr/bin/trash $f; done
done; done
./pointer-home
echo "$(date +%T) hand drag pass done: $OUT" | tee -a $LOG
