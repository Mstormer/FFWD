cd "${0:A:h}/.."; B=$PWD/Bench/nettest/nettest; for n in 1 2 3; do mkdir -p s$n; for f in srv/*.mkv; do ln -sf "$(readlink $f)" s$n/; done; rm -f s$n/stall; done; P=(); python3 net/slow.py 18741 s1 40 20 & P+=$!; python3 net/slow.py 18742 s2 8 40 & P+=$!; python3 net/slow.py 18743 s3 40 20 & P+=$!; sleep 1
export CFFIXED_USER_HOME=$PWD/home; mkdir -p home
(perl -e 'alarm 90; exec @ARGV' $B http://127.0.0.1:18741/seg10.mkv 15 $PWD/s1/stall > net/m1.log 2>&1; echo "exit $?" >> net/m1.log; curl -s http://127.0.0.1:18741/stats >> net/m1.log) & T1=$!
(perl -e 'alarm 90; exec @ARGV' $B http://127.0.0.1:18742/seg10.mkv 15 $PWD/s2/stall > net/m2.log 2>&1; echo "exit $?" >> net/m2.log; curl -s http://127.0.0.1:18742/stats >> net/m2.log) & T2=$!
wait $T1 $T2
(perl -e 'alarm 90; exec @ARGV' $B http://127.0.0.1:18743/big-thd.mkv 15 > net/m3.log 2>&1; echo "exit $?" >> net/m3.log; curl -s http://127.0.0.1:18743/stats >> net/m3.log) & T3=$!
(perl -e 'alarm 60; exec @ARGV' $B $PWD/srv/seg10.mkv 12 > net/m4.log 2>&1; echo "exit $?" >> net/m4.log) & T4=$!
wait $T3 $T4; rm -f s1/stall s2/stall; kill $P
for l in "m1 40 MB/s" "m2 8 MB/s" "m3 40 MB/s, 59 Mbit film" "m4 disk"; do echo "== $l"; grep -vE "truehd|matroska|CoreMedia|^\s*$" net/${l%% *}.log | cut -c1-170; done
