#!/bin/zsh
# Clips for airmendtest and the odd files of the other AirPlay harnesses:  zsh Bench/airmendtest/clips.sh FOLDER
mkdir -p "$1"; cd "$1" || exit 1; ff=${FFMPEG:-/opt/homebrew/bin/ffmpeg}
f() { local o=$1; shift; [ -s $o ] || $ff -nostdin -v error -y "$@" -threads 4 $o || echo "no $o" }
v() { print -r -- -f lavfi -i testsrc2=s=${1}:r=25 -f lavfi -i sine=440:r=48000 }
x264=(-c:v libx264 -preset veryfast -pix_fmt yuv420p -bf 2 -g 50)
for n in "1 One 00:00:01,000 00:00:05,000" "2 Two 00:00:06,000 00:00:09,000"; do w=(${=n}); print "$w[1]\n$w[3] --> $w[4]\n$w[2]\n"; done > s.srt
# two sound tracks without titles; the same with a second one nothing decodes
f two.ts ${=$(v 640x360)} -f lavfi -i sine=880:r=48000 -map 0 -map 1 -map 2 -t 60 $x264 -c:a aac -metadata:s:a:0 language=eng -metadata:s:a:1 language=fra
[ -s bad2.mkv ] || { f b.mkv ${=$(v 640x360)} -f lavfi -i sine=880:r=48000 -map 0 -map 1 -map 2 -t 120 $x264 -c:a:0 aac -c:a:1 flac && python3 -c "d=open('b.mkv','rb').read();open('bad2.mkv','wb').write(d.replace(b'A_FLAC',b'A_FLAX',1))" }
# an MP4 AVPlayer plays at home (its own subtitles), which a TV can't as it is; H.264 in 10 bits; DV
f av1sub.mp4 ${=$(v 640x360)} -i s.srt -map 0 -map 1 -map 2 -t 12 -c:v libsvtav1 -preset 12 -c:a aac -c:s mov_text -metadata:s:s:0 language=eng
f h264-10.mp4 ${=$(v 640x360)} -t 12 -pix_fmt yuv420p10le -c:v libx264 -preset veryfast -c:a aac
f dv.mov ${=$(v 720x576)} -t 12 -pix_fmt yuv420p -c:v dvvideo -c:a pcm_s16le
# MPEG-2 whose times begin at 10 s, in Matroska (which has no table for it); two recordings joined; a hole; a broadcast that turns to 16:9
m2=(-c:v mpeg2video -b:v 4M -g 15 -bf 2 -c:a mp2)
f start.mkv ${=$(v 720x576)} -t 20 $m2 -output_ts_offset 10
f p.ts ${=$(v 720x576)} -t 10 $m2; [ -s cat.ts ] || cat p.ts p.ts > cat.ts
f q.ts ${=$(v 720x576)} -t 10 $m2 -output_ts_offset 30; [ -s hole.ts ] || cat p.ts q.ts > hole.ts
f w1.ts -f lavfi -i color=black:s=720x576:r=25,drawbox=210:138:300:300:white:fill,setsar=16/15 -t 8 -c:v mpeg2video -b:v 3M -muxdelay 0
f w2.ts -f lavfi -i color=black:s=720x576:r=25,drawbox=210:138:300:300:white:fill,setsar=64/45 -t 8 -c:v mpeg2video -b:v 3M -muxdelay 0 -output_ts_offset 8
[ -s wide.ts ] || cat w1.ts w2.ts > wide.ts
# Matroska with a keyframe two thirds in that no decoder can start at (its picture's kind is changed): for `airplaytest routes home=ADDRESS`
f u.mkv ${=$(v 640x360)} -t 60 -c:v libx264 -preset veryfast -pix_fmt yuv420p -x264-params keyint=125:min-keyint=125:scenecut=0:slices=1 -c:a aac -cluster_time_limit 5000
[ -s unclean.mkv ] || python3 - <<'P'
import json, struct, subprocess
d = bytearray(open("u.mkv", "rb").read())
p = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v", "-show_packets", "-show_entries", "packet=pos,size,flags", "-of", "json", "u.mkv"]))["packets"]
key = [x for x in p if x["flags"][0] == "K"][8]
o, end = int(key["pos"]), int(key["pos"]) + int(key["size"])
while o < end:                                                          # (walked by its lengths, from the first sane one)
    n = struct.unpack(">I", d[o:o + 4])[0]
    if 0 < n <= end - o + 16 and d[o + 4] & 0x80 == 0 and d[o + 4] & 31 in (1, 5, 6, 7, 8, 9):
        if d[o + 4] & 31 == 5: d[o + 4] = 0x61
        o += 4 + n
    else: o += 1
open("unclean.mkv", "wb").write(d)
P
