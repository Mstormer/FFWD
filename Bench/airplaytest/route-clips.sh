#!/bin/zsh
# Clips for `airplaytest routes`, those the other harnesses' clips don't cover:  zsh Bench/airplaytest/route-clips.sh FOLDER
here=${0:A:h}; mkdir -p "$1"; cd "$1" || exit 1; ff=${FFMPEG:-/opt/homebrew/bin/ffmpeg}; P=${FFMPEG_PREFIX:-/opt/homebrew/opt/ffmpeg}
v=(-f lavfi -i testsrc2=s=1280x720:r=25 -f lavfi -i sine=440:r=48000)
f() { local o=$1; shift; [ -s $o ] || $ff -nostdin -v error -y "$@" -threads 4 $o || echo "no $o" }
x264=(-c:v libx264 -preset veryfast -pix_fmt yuv420p -bf 2 -g 50); x265=(-c:v libx265 -preset ultrafast -x265-params log-level=none:keyint=50:bframes=2)
hdr="format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc"
f hevc10-pq.mkv $v -t 24 -vf $hdr $x265 -pix_fmt yuv420p10le -c:a eac3
f hevc.avi $v -t 24 $x265 -pix_fmt yuv420p -vtag HEVC -c:a mp3
f h264.mts $v -t 24 $x264 -c:a ac3 -f mpegts -mpegts_m2ts_mode 1
f h264.mp4 $v -t 24 $x264 -c:a aac
f av1.mp4 $v -t 12 -c:v libsvtav1 -preset 12 -c:a aac
f vp9.mp4 $v -t 12 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -c:a aac
f interlaced.mkv $v -t 16 -vf tinterlace=interleave_top $x264 -x264-params tff=1:keyint=25 -c:a ac3
f mpeg4.mp4 $v -t 12 -c:v mpeg4 -q:v 4 -c:a aac
f vp9-two.mkv $v -f lavfi -i sine=880:r=48000 -i "$1/../app/One.srt" -map 0 -map 1 -map 2 -map 3 -t 30 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -c:a libopus -c:s srt
f h264-10.mkv $v -t 12 -vf format=yuv420p10le -c:v libx264 -preset veryfast -c:a aac
# picture parameter sets that change once, for a second, two minutes in
part() { f $1 -f lavfi -i testsrc2=s=640x360:r=25:d=$2 -c:v libx264 -preset veryfast -x264-params keyint=50:min-keyint=50:scenecut=0:cabac=$3 -output_ts_offset $4 -muxdelay 0 -muxpreload 0 }
[ -s changes.ts ] || { part c1.ts 129 1 10; part c2.ts 1 0 139; part c3.ts 20 1 140; cat c1.ts c2.ts c3.ts > changes.ts }
# interlaced VC-1, which nothing here can make: the part of the sample that has pictures
f vc1-i.mkv -i $here/../../Media/samples/VC1_interlaced_1080i60_with_artifacts_crashes.mkv -map 0:v -map 0:a -t 2.8 -c copy
[ -s dv8.mkv ] || { cc -w -o dovi $here/dovi.c -I$P/include -L$P/lib -lavcodec -lavformat -lavutil && ./dovi 5 dv5.mkv && ./dovi 8 dv8.mkv }
