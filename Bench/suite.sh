#!/bin/zsh
# FFWD benchmark suite: seek tests (hold / drag / click) and memory, on real screen with real input.
#
#   ./suite.sh <run-name> [reps]
#   env: PLAYERS="FFWD IINA VLC"   VIDEOS="A-hevc-4k30-gop300-long.mp4 …"   SCENARIOS="hold drag click"   MEMORY=1
#
# Writes Results/<run-name>/{raw/*.json, memory.tsv, suite.log}. Needs Screen Recording + Accessibility,
# an unlocked screen, and nobody using the Mac (it drives the keyboard and mouse). Closes every player at the end.
set -u
cd "${0:A:h}"
RUN=${1:?run name}; REPS=${2:-3}
PLAYERS=(${${=PLAYERS:-FFWD IINA VLC}:s/Flick/FFWD/})   # Flick, the old name, still means FFWD
VIDEOS=(${=VIDEOS:-A-hevc-4k30-gop300-long.mp4 B-h264-4k30-gop250-long.mp4 A-hevc-4k30-gop300-long.mkv B-h264-4k30-gop250-long.mkv})
SCENARIOS=(${=SCENARIOS:-hold drag click play1 play2 play4})
OUT=../Results/$RUN
mkdir -p $OUT/raw
typeset -A BAR; source ./bars.env
log() { print -r -- "$(date +%H:%M:%S) $*" | tee -a $OUT/suite.log; }

closeall() { for a in Flick FFWD Leah IINA mpv VLC 'Movist Pro'; do pkill -x $a 2>/dev/null; done; pkill -f iina-cli 2>/dev/null; sleep 1; }

# Per-run copies live outside Documents/Desktop/Downloads, so opening them never triggers a
# folder-access privacy prompt (FFWD scans the video's folder for subtitle files).
CLONES=$HOME/Library/Caches/FFWDBench
mkdir -p $CLONES
# LINK=1: VIDEOS are names in $LINKSRC (default ../LinkSrc.noindex), symlinks to the owner's own footage, which must never be copied (the
# disk is nearly full): each run gets a fresh symlink instead, still a new path so no player resumes a position.
clone() {
  local c=$CLONES/$1-$(date +%s)$RANDOM-$2
  if [[ -n ${LINK:-} ]]; then ln -s "$(readlink ${LINKSRC:-../LinkSrc.noindex}/$2)" $c; else cp -c ../Media/$2 $c; fi
  print -r -- $c
}

# MKV in IINA/mpv was never part of the comparison; skip unless asked.
skip() {
  [[ $2 == *.mkv && ( $1 == IINA || $1 == mpv ) && -z ${MKV_ALL:-} ]] && return 0
  [[ ( ${3:-} == play2 || ${3:-} == play4 ) && $1 == Leah ]] && return 0   # Leah has no speed control
  return 1
}

# The play tests change FFWD's remembered speed; put the user's back at the end.
FB=${FFWD_BUNDLE:-${FLICK_BUNDLE:-com.amplifyinteractions.ffwd}}
FFWD_RATE=$(defaults read $FB rate 2>/dev/null)
restore_rate() { [[ -n $FFWD_RATE ]] && defaults write $FB rate -float $FFWD_RATE || defaults delete $FB rate 2>/dev/null; true; }
# FFWD reopens a file where it was left, keyed by path, and `open` resolves each run's symlink to the same file, so every
# run went on from the last (2026-12-10: 4x runs reached the end of the clip and wrapped). IINA and VLC start at the top.
# Save the owner's places (the test build shares the app's defaults), clear them before each FFWD run, put them back.
POS=$OUT/.positions.plist
[[ -f $POS ]] || { defaults export $FB - | plutil -extract positions xml1 -o $POS - 2>/dev/null || print -r -- none > $POS; }
fresh_start() { defaults delete $FB positions 2>/dev/null; }
restore_pos() {   # defaults write can't take a nested dictionary: put it back through export and import
  [[ $(head -c 4 $POS) == none ]] && { defaults delete $FB positions 2>/dev/null; return; }
  local T=$OUT/.domain.plist; defaults export $FB $T && plutil -replace positions -xml "$(cat $POS)" $T && defaults import $FB $T && /usr/bin/trash $T; }
trap 'closeall; restore_rate; restore_pos; log "stopped"; exit 130' INT TERM

swiftc -O -swift-version 5 -o bench bench.swift 2>&1 | grep error: && { log "bench failed to build"; exit 1; }
log "start: window x=${BENCH_X:-0} players=$PLAYERS reps=$REPS videos=$VIDEOS scenarios=$SCENARIOS"

# --- seek tests: players interleaved per repetition ---
for rep in $( [[ ${SEEKS:-1} == 1 ]] && seq 1 $REPS ); do   # SEEKS=0: memory only
  for v in $VIDEOS; do
    for sc in $SCENARIOS; do
      for p in $PLAYERS; do
        skip $p $v $sc && continue
        out=$OUT/raw/$p-${v%.*}-${v##*.}-$sc-$rep.json
        [[ -f $out ]] && continue
        # pause switch (owner 2026-12-21: "pause as I have time"): while this file exists no new test starts
        while [[ -e $HOME/FFWD-bench-pause ]]; do sleep 5; done
        c=$(clone r$rep-$p-$sc $v)
        for attempt in 1 2; do
          [[ $p == FFWD ]] && fresh_start
          if [[ $sc == hold ]]; then ./bench $p $c $sc $out >> $OUT/suite.log 2>&1
          else ./bench $p $c $sc $out --bar ${BAR[$p]} >> $OUT/suite.log 2>&1; fi
          [[ -f $out ]] && python3 check_run.py $out >> $OUT/suite.log 2>&1 && break
          log "retry $p $v $sc $rep"; [[ -f $out ]] && mv $out $out.bad
        done
        /usr/bin/trash $c 2>/dev/null
        sleep 1
      done
    done
  done
  log "rep $rep done"
done

# --- memory: app footprint + VideoToolbox decoder services, 1.5 s (busy) and 6 s (settled) after each phase ---
if [[ ${MEMORY:-1} == 1 ]]; then
  mb() { footprint -p $1 2>/dev/null | awk '/Footprint:/ {v=$(NF-5); u=$(NF-4); if (u=="GB") v*=1024; if (u=="KB") v/=1024; print int(v); exit}'; }
  # only decoder services started after the player (others belong to other apps, e.g. photo analysis; 2026-12-10)
  vt() { local t=0 m; for q in $(pgrep -f "VTDecoderXPCService|VTEncoderXPCService"); do (( ${pre[(Ie)$q]} )) && continue; m=$(mb $q); t=$((t + ${m:-0})); done; print $t; }
  proc() { [[ $1 == FFWD ]] && print ${FFWD_PROC:-${FLICK_PROC:-FFWD}} || { [[ $1 == Movist ]] && print "Movist Pro" || print $1; }; }   # FFWD_PROC=Flick for a build from before the rename
  print "player\tvideo\tphase\tbusy_app\tbusy_vt\tsettled_app\tsettled_vt" > $OUT/memory.tsv
  for v in ${VIDEOS[1]} ${VIDEOS[3]:-}; do
    [[ -z $v ]] && continue
    for p in $PLAYERS; do
      skip $p $v && continue
      for ph in ${=MEM_PHASES:-none play1 hold drag}; do
        while [[ -e $HOME/FFWD-bench-pause ]]; do sleep 5; done
        c=$(clone m-$p-$ph $v)
        closeall; sleep 1; pre=($(pgrep -f "VTDecoderXPCService|VTEncoderXPCService"))
        BENCH_KEEP=1 ./bench $p $c $ph /dev/null --bar ${BAR[$p]} >> $OUT/suite.log 2>&1
        sleep 1.5; pid=$(pgrep -x "$(proc $p)" | head -1)
        if [[ -n $pid ]]; then
          a1=$(mb $pid); v1=$(vt); sleep 4.5; a2=$(mb $pid); v2=$(vt)
          print "$p\t$v\t$ph\t$a1\t$v1\t$a2\t$v2" >> $OUT/memory.tsv
        else log "memory: $p not running after $ph"; fi
        closeall; /usr/bin/trash $c 2>/dev/null
      done
    done
  done
  log "memory done"
fi

closeall; restore_rate; restore_pos
log "SUITE DONE"
