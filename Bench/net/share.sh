#!/bin/zsh
# share.sh label port MBps latency_ms file.mkv command… : runs a command on a file on a fresh, slow NFS mount (net/nfs.py, 127.0.0.1, no
# administrator rights). In the command @F is the file on the mount, @S the stall file. Prints what the server sent. Always unmounts first, then stops the server.
cd "${0:A:h}/.."; L=$1 P=$2 R=$3 T=$4 F=$5; shift 5; D=$PWD/share-$L; mkdir -p $D/exp $D/mnt; ln -sf $F $D/exp/; S=$D/exp.stall; rm -f $S
python3 net/nfs.py $P $D/exp $R $T > $D/server.log 2>&1 & N=$!
bye() { rm -f $S; umount -f $D/mnt 2>/dev/null; kill $N 2>/dev/null }
trap bye EXIT INT TERM
sleep 0.6; mount_nfs -o vers=3,tcp,port=$P,mountport=$P,nolocks,ro,hard,intr,noresvport,nobrowse,rsize=${RSIZE:-131072} 127.0.0.1:/ $D/mnt || exit 1
# a stall never lasts long: a stuck fault can't be killed, and macOS puts up a dialog about a server gone for 12 s
( while kill -0 $N 2>/dev/null; do if [[ -e $S ]]; then sleep ${STALL:-10}; rm -f $S; fi; sleep 0.1; done ) &
W=$!; m=$D/mnt/${F:t}; perl -e 'alarm shift; exec @ARGV' ${LIMIT:-120} "${(@)${(@)@//@F/$m}//@S/$S}" > $D/out.raw 2>&1 & C=$!
wait $C; x=$?; sleep 0.3; echo "== $L ($R MB/s, $T ms): exit $x"; grep -vE '^\s*$|CoreMedia|AVF|truehd' $D/out.raw | sed "s#$D/mnt/##" | cut -c1-260; echo "server sent MB, READs: $(awk '{printf "%.1f, %d",$1/1e6,$2}' $D/exp.stats)"; kill $W 2>/dev/null
