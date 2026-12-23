cd "${0:A:h}/../.."; T=~/Documents/CCode/TestFiles/airplay.noindex; O=$T/out; mkdir -p $O; J=()
(cd $O && exec python3 -m http.server 8931 --bind 127.0.0.1 >/dev/null 2>&1) & PY=$!; sleep 1
for x in "h264-b-aac 0 3214" "h264-b-aac 1000 3214" "hevc-b-ac3 1000 3214" "h264 0 3214"; do set -- ${=x}; ( perl -e 'alarm 100; exec @ARGV' Bench/airspike/airspike $T/$1.mkv $O/$1-$2 8931/$1-$2 $2 $3 > $O/$1-$2.log 2>&1 ) & J+=($!); done; wait $J; kill $PY
for f in $O/*.log; do echo "== ${f:t}"; grep -v "^ok" $f | tail -16 | cut -c1-240; grep -c "^ok" $f; grep "^ok" $f | head -2; done
