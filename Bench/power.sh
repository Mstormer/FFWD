#!/bin/zsh
# Whole-system power while each player plays, from powermetrics (needs root; run from a Terminal, it asks for your password once).
# Answers: rusage's ri_energy_nj is CPU only, and the players put pictures on screen differently (IINA through mpv's OpenGL
# layer), so GPU and WindowServer work never shows in it. This samples CPU, GPU and ANE power for the whole machine, plus
# each process's energy impact and GPU time (WindowServer included), during the same play test as the published table,
# with the screen capture stopped for the measured stretch (it would load the GPU itself). An idle reading (the same window
# size, nothing playing, desktop showing) each round is the baseline: subtract it to get what each player adds.
#   env: RUN=power-YYYYMMDD  PLAYERS="FFWD IINA VLC"  VIDEOS="DJI_0894-bar.mp4 DJI_0705-bar.mp4 DJI_0840-h265-bar.mp4"
#        RATES="1 4"  REPS=3  SECS=30  FULL=1 (each player full screen for the measured stretch)
# Drives the real keyboard and mouse like suite.sh: leave the Mac alone while it runs. Mains power, same brightness, no other work.
emulate -L zsh; set -u
cd ${0:A:h}
RUN=${RUN:-power-$(date +%Y%m%d)}; REPS=${REPS:-3}; SECS=${SECS:-30}
PLAYERS=(${=PLAYERS:-FFWD IINA VLC}); RATES=(${=RATES:-1 4})
VIDEOS=(${=VIDEOS:-DJI_0894-bar.mp4 DJI_0705-bar.mp4 DJI_0840-h265-bar.mp4})
OUT=../Results/$RUN; mkdir -p $OUT/raw $OUT/pm
typeset -A BAR; source ./bars.env
log() { print -r -- "$(date +%H:%M:%S) $*" | tee -a $OUT/power.log; }
closeall() { for a in FFWD IINA VLC mpv 'Movist Pro'; do pkill -x $a 2>/dev/null; done; pkill -f iina-cli 2>/dev/null; sleep 1; }
CLONES=$HOME/Library/Caches/FFWDBench; mkdir -p $CLONES
clone() { local c=$CLONES/$1-$(date +%s)$RANDOM-$2; cp -c ${MEDIA:-../Media}/$2 $c; print -r -- $c; }
FB=com.amplifyinteractions.ffwd
FFWD_RATE=$(defaults read $FB rate 2>/dev/null)
# FFWD checks for updates 3 s after it opens; an update window over the player stops calibration. Off for the run, put back after.
FFWD_AUTOCHECK=$(defaults read $FB SUEnableAutomaticChecks 2>/dev/null)
defaults write $FB SUEnableAutomaticChecks -bool false
restore_check() { [[ -n $FFWD_AUTOCHECK ]] && defaults write $FB SUEnableAutomaticChecks -bool $FFWD_AUTOCHECK || defaults delete $FB SUEnableAutomaticChecks 2>/dev/null; true; }
restore_rate() { [[ -n $FFWD_RATE ]] && defaults write $FB rate -float $FFWD_RATE || defaults delete $FB rate 2>/dev/null; true; }
POS=$OUT/.positions.plist
[[ -f $POS ]] || { defaults export $FB - | plutil -extract positions xml1 -o $POS - 2>/dev/null || print -r -- none > $POS; }
restore_pos() { [[ $(head -c 4 $POS) == none ]] && { defaults delete $FB positions 2>/dev/null; return; }
  local T=$OUT/.domain.plist; defaults export $FB $T && plutil -replace positions -xml "$(cat $POS)" $T && defaults import $FB $T && /usr/bin/trash $T; }
PM=
stop_pm() { [[ -n $PM ]] && kill -TERM $PM 2>/dev/null; PM=; sleep 1.5; }   # sudo passes TERM on to powermetrics (INT was not passed on, 2026-12-21: every run kept recording, 40 GB)
trap 'stop_pm; closeall; restore_rate; restore_check; restore_pos; log "stopped"; exit 130' INT TERM

# powermetrics needs root, granted once without a password (owner, 2026-12-13: /etc/sudoers.d/powermetrics), so nothing ever waits on a prompt
sudo -n /usr/bin/powermetrics -h >/dev/null 2>&1 || { log "powermetrics needs a password: add /etc/sudoers.d/powermetrics first"; exit 1; }
KEEP=
# WAIT=1: take the password now, then wait for the go file (made when other sessions' benchmarks are done)
GO=$OUT/.go
if [[ -n ${WAIT:-} ]]; then log "password taken; waiting for $GO"; until [[ -f $GO ]]; do sleep 10; done; /usr/bin/trash $GO; log "go"; fi
pmset -g batt | grep -q "AC Power" || log "warning: not on mains power"
swiftc -O -swift-version 5 -o bench bench.swift 2>&1 | grep error: && { log "bench failed to build"; exit 1; }
touch $OUT/.started
log "start: players=$PLAYERS videos=$VIDEOS rates=$RATES reps=$REPS secs=$SECS"

# powermetrics for one measurement: one sample a second as NUL-separated plists, with per-process energy and GPU time
pm() { sudo -n /usr/bin/powermetrics --samplers cpu_power,gpu_power,tasks --show-process-energy --show-process-gpu -i 1000 -f plist -o $1 >/dev/null 2>&1 & PM=$!; sleep 1; }

for rep in $(seq 1 $REPS); do
  # idle baseline: nothing playing, for as long as one measurement
  # Always taken fresh in this session (an old one from another day skews everything), after 10 s for the quit player to wind down.
  closeall; sleep 10; out=$OUT/pm/idle-$rep.plist
  if [[ ! -f $out || $out -ot $OUT/.started ]]; then
    pm $out; sleep $SECS; t1=$(python3 -c 'import time;print(time.time())'); stop_pm
    print -r -- "{\"idle\": true, \"measureStart\": $((t1 - SECS)), \"measureEnd\": $t1}" > $OUT/raw/idle-$rep.json
    log "idle $rep done"
  fi
  for v in $VIDEOS; do for r in $RATES; do for p in $PLAYERS; do   # players take turns inside each round (fair-play order)
    # HOLD: touch $OUT/.hold to pause between runs (password kept), remove it to carry on. Never stop the script to pause.
    [[ -f $OUT/.hold ]] && { log "holding (password kept); remove $OUT/.hold to go on"; while [[ -f $OUT/.hold ]]; do sleep 5; done; log "resumed"; }
    name=$p-${v%.*}-play$r-$rep; out=$OUT/raw/$name.json
    [[ -f $out ]] && continue
    c=$(clone p$rep-$p $v)
    [[ $p == FFWD ]] && defaults delete $FB positions 2>/dev/null
    pm $OUT/pm/$name.plist
    BENCH_FULLSCREEN=${FULL:-} BENCH_NOCAPTURE=1 BENCH_PLAYSECS=$SECS ./bench $p $c play$r $out --bar ${BAR[$p]} >> $OUT/power.log 2>&1
    stop_pm; /usr/bin/trash $c 2>/dev/null
    [[ -f $out ]] || { log "failed $name; holding (password kept)"; /usr/bin/trash $OUT/pm/$name.plist 2>/dev/null; touch $OUT/.hold; }
    sleep 3                                                         # let the GPU and fans settle between players
  done; done; done
  log "rep $rep done"
done
closeall; restore_rate; restore_check; restore_pos
python3 power.py $OUT | tee $OUT/summary.txt
log "done: $OUT/summary.txt"
