#!/bin/zsh
# clips.sh SOURCE-DIR OUT-DIR: the clips airsourcetest reads. SOURCE-DIR holds h264-b-aac.mkv and hevc-b-ac3.mkv (a burnt-in picture number).
here=${0:A:h}; s=$1; o=$2; mkdir -p $o; cd $o
f() { ffmpeg -nostdin -v error -y "$@" }
src() { print -r -- "testsrc2=size=640x360:rate=25:duration=$1" }
[ -f bar.ts ] || f -i $s/h264-b-aac.mkv -map 0 -c copy bar.ts
[ -f bar.m2ts ] || f -i $s/h264-b-aac.mkv -map 0 -c copy -mpegts_m2ts_mode 1 bar.m2ts
[ -f bar.avi ] || f -i $s/h264-b-aac.mkv -map 0 -c copy -bsf:v h264_mp4toannexb bar.avi
[ -f barh.ts ] || f -i $s/hevc-b-ac3.mkv -map 0 -c copy barh.ts
[ -f nocues.mkv ] || f -t 120 -i $s/h264-b-aac.mkv -map 0 -c copy -f matroska pipe:1 > nocues.mkv
x="keyint=50:min-keyint=50:scenecut=0:bframes=3:b-pyramid=normal"
[ -f open.avi ] || f -f lavfi -i $(src 40) -f lavfi -i sine=440:duration=40 -c:v libx264 -preset fast -x264-params ${x}:open-gop=1 -c:a mp3 -bsf:v h264_mp4toannexb open.avi
[ -f open.mkv ] || f -f lavfi -i $(src 40) -f lavfi -i sine=440:duration=40 -c:v libx264 -preset fast -x264-params ${x}:open-gop=1 -c:a ac3 open.mkv
[ -f openh.mkv ] || f -f lavfi -i $(src 40) -f lavfi -i sine=440:duration=40 -c:v libx265 -preset fast -x265-params keyint=50:min-keyint=50:scenecut=0:bframes=3:open-gop=1:log-level=error -c:a libopus openh.mkv
[ -f holes.mkv ] || f -f lavfi -i $(src 60) -vf "select='not(between(t,13,22))*not(eq(mod(n,7),3))'" -fps_mode passthrough -c:v libx264 -preset fast -x264-params ${x}:open-gop=1 holes.mkv
# one recording begins in the middle of a group; one goes over the 33-bit wrap; the times of one jump back, of one ahead
[ -f mid.ts ] || dd if=og.ts of=mid.ts bs=1 skip=700001 2>/dev/null
[ -f midh.ts ] || dd if=ogh.ts of=midh.ts bs=1 skip=700001 2>/dev/null
[ -f wrap.ts ] || f -i og.ts -c copy -output_ts_offset 95433 wrap.ts
[ -f back.ts ] || cat og.ts og.ts > back.ts
if [ ! -f ahead.ts ]; then f -i og.ts -c copy -output_ts_offset 130 later.ts; cat og.ts later.ts > ahead.ts; fi
# picture parameter sets that change at every part; only inside a piece; and another size
part() { f -f lavfi -i testsrc2=size=${5}:rate=25:duration=$2 -c:v libx264 -preset fast -x264-params ${x}:cabac=$3 -output_ts_offset $4 -muxdelay 0 -muxpreload 0 $1 }
if [ ! -f sps.ts ]; then
  part r1.ts 9 1 10 640x360; part r2.ts 1 0 19 640x360; part r3.ts 14 1 20 640x360; cat r1.ts r2.ts r3.ts > ppsin2.ts
  part p1.ts 8 1 10 640x360; part p2.ts 8 0 18 640x360; part p3.ts 8 1 26 640x360; part p6.ts 8 1 18 480x360
  cat p1.ts p2.ts p3.ts > pps.ts; part q2.ts 2 0 18 640x360; part q3.ts 14 1 20 640x360; cat p1.ts q2.ts q3.ts > ppsin.ts; cat p1.ts p6.ts > sps.ts
fi
[ -f pq.ts ] || f -f lavfi -i $(src 20) -c:v libx265 -pix_fmt yuv420p10le -preset fast -x265-params keyint=50:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:log-level=error pq.ts
# every picture's messages merged into one unit, as some encoders and Blu-ray tools write them
[ -f merged.ts ] || python3 $here/merge.py og.ts merged.ts
[ -f fields.ts ] || f -f lavfi -i testsrc2=size=720x576:rate=50:duration=12 -vf interlace=lowpass=0,setsar=64/45 -c:v libx264 -flags +ildct+ilme -x264-params keyint=25:tff=1 fields.ts
[ -f fake.ts ] || f -f lavfi -i testsrc2=size=720x576:rate=25:duration=12 -c:v libx264 -x264-params keyint=25:fake-interlaced=1 fake.ts
[ -f mpeg2.ts ] || f -f lavfi -i $(src 20) -f lavfi -i sine=440:duration=20 -c:v mpeg2video -b:v 3M -bf 2 -c:a mp2 mpeg2.ts
[ -f asp.avi ] || f -f lavfi -i $(src 20) -f lavfi -i sine=440:duration=20 -c:v mpeg4 -b:v 2M -bf 2 -c:a mp3 asp.avi
# four tracks: one from the start, one late, one that stops, one with a hole
if [ ! -f four.ts ]; then
  f -f lavfi -i $(src 60) -f lavfi -i sine=440:duration=60 -f lavfi -i sine=500:duration=40 -f lavfi -i sine=600:duration=20 -f lavfi -i sine=700:duration=60 \
    -filter_complex "[2:a]asetpts=PTS+20/TB[l];[4:a]aselect='not(between(t,15,40))'[h]" -map 0:v -map 1:a -map "[l]" -map 3:a -map "[h]" \
    -c:v libx264 -preset fast -x264-params $x -c:a:0 aac -c:a:1 ac3 -c:a:2 mp2 -c:a:3 aac -b:a 128k -ar 48000 -metadata:s:a:1 language=ger four.ts
fi
[ -f aac44.ts ] || f -f lavfi -i $(src 60) -f lavfi -i sine=440:duration=60 -c:v libx264 -preset fast -x264-params $x -c:a aac -ar 44100 aac44.ts
true
