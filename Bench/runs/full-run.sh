#!/bin/zsh
# The whole comparison in one run (owner, 2026-12-10: "ensure the whole suite of tests uses the same video files so
# that everything is fair and comparable, but don't run the benchmark till later"). Start it only when the owner says.
#   zsh full-run.sh [run-name]      (default full-<date>); TEST_LOCK as below; drives the real pointer and keys
# FFWD, IINA and VLC; click, drag, play 1x and 4x, then memory; on the same three barcoded clips (make-bar-clips.sh:
# copies of the promo's DJI_0894 and DJI_0705, 4K H.264, and DJI_0840, 4K HEVC). The barcode gives frames shown,
# drops and speed for every play test, so there is no separate frame-rate run. Playback CPU counts only the decoders
# the player started (bench.swift). A run disturbed by a render or encode (blender, ffmpeg) is thrown away and redone.
B=${BENCH_ROOT:-${0:A:h:h:h}}   # the folder holding Bench, build/FFWD.app, LinkSrc.noindex and Results
# TEST_LOCK=<command prefix>: run the whole script under a machine-wide test lock (the owner's: test-lock.py solo)
[[ -n ${TEST_LOCK:-} && -z ${INLOCK:-} ]] && exec env INLOCK=1 ${=TEST_LOCK} /bin/zsh ${0:A} "$@"
cd $B/Bench || exit 1
export FFWD_APP=${FFWD_APP:-$B/build/FFWD.app}
RUN=${1:-full-$(date +%Y%m%d)}; OUT=../Results/$RUN; mkdir -p $OUT; LOG=$OUT/load.log
CLIPS=(DJI_0894-bar.mp4 DJI_0705-bar.mp4 DJI_0840-h265-bar.mp4)
for c in $CLIPS; do [[ -e $B/LinkSrc.noindex/$c ]] || { echo "missing $c: run make-bar-clips.sh first" | tee -a $LOG; exit 2; }; done
free_gb() { df -g / | awk 'NR==2{print $4}'; }
procs() { ps -axo stat=,command= | grep -iE "blender|ffmpeg" | grep -viE "grep|mcp-for-blender|blender-thumbnailer" | awk '$1 !~ /^T/' | wc -l | tr -d ' '; }   # paused processes use no CPU
load1() { sysctl -n vm.loadavg | awk '{print $2}'; }
[[ $(free_gb) -lt 4 ]] && { echo "disk under 4 GB: stop" | tee -a $LOG; exit 2; }
echo "$(date +%T) FFWD $(defaults read $FFWD_APP/Contents/Info CFBundleShortVersionString)" | tee -a $LOG
for v in $CLIPS; do for sc in ${=FULL_SCENARIOS:-click drag play1 play4}; do for attempt in 1 2 3; do
  for i in {1..120}; do [[ $(procs) == 0 ]] && break; sleep 5; done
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
done; done; done
# memory: every seek result exists, so suite.sh skips straight to its memory step (first and third clip)
LINK=1 MEMORY=1 PLAYERS="${RUN_PLAYERS:-FFWD IINA VLC}" VIDEOS="$CLIPS" SCENARIOS=click ./suite.sh $RUN 3 > /dev/null 2>&1
echo "$(date +%T) memory done" | tee -a $LOG
${PY:-python3} analyze.py $OUT/raw/*.json > $OUT/summary.json 2>&1
./pointer-home
echo "$(date +%T) full run done: $OUT" | tee -a $LOG
