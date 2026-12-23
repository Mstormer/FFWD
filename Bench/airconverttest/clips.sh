#!/bin/zsh
# Bench/airconverttest/clips.sh DIR: the clips airconverttest converts. Each picture carries its number as 12 bars (dark 0, bright 1) in a strip.
F=/opt/homebrew/bin/ffmpeg; D=$1; mkdir -p $D; cd $D || exit 1
bars() { for b in {0..11}; do print -n ",drawbox=x=iw*$((b+2))/16:y=ih/2:w=iw/16:h=ih/8:t=fill:color=black,drawbox=x=iw*$((b+2))/16:y=ih/2:w=iw/16:h=ih/8:t=fill:color=white:enable='mod(floor(n/$((1<<b)))\,2)'"; done }
B=$(bars)
# mk NAME SIZE RATE SECONDS PRE-FILTER encoder options…   (the pre-filter comes before the bars)
mk() { local o=$1 s=$2 r=$3 t=$4 pre=$5; shift 5; [ -s $o ] && return; $F -v error -y -f lavfi -i "testsrc2=s=${s}:r=${r}:d=${t}" -f lavfi -i "sine=440:r=48000:d=${t}" -vf "null$pre$B" "$@" -threads 4 -shortest $o || { echo "no $o"; rm -f $o; } }
mk vp9.mkv 640x360 24000/1001 10.5 "" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 2M -g 200 -c:a libopus
mk vp9-60.mkv 1280x720 60 8 "" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 4M -g 240 -c:a libopus
mk vp8.mkv 640x360 30 8 "" -c:v libvpx -deadline realtime -cpu-used 8 -b:v 2M -g 200 -c:a libopus
mk av1.mkv 1280x720 25 8 "" -c:v libsvtav1 -preset 12 -g 150 -c:a libopus
mk av1-pq.mkv 1280x720 24 8 ",format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc" -pix_fmt yuv420p10le -c:v libsvtav1 -preset 12 -g 100 -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc -svtav1-params "mastering-display=G(0.265,0.69)B(0.15,0.06)R(0.68,0.32)WP(0.3127,0.329)L(1000.0,0.0001):content-light=1000,400" -c:a libopus
mk vp9-hlg.mkv 640x360 25 6 ",format=yuv420p10le,setparams=color_primaries=bt2020:color_trc=arib-std-b67:colorspace=bt2020nc" -pix_fmt yuv420p10le -c:v libvpx-vp9 -profile:v 2 -deadline realtime -cpu-used 8 -b:v 2M -color_primaries bt2020 -color_trc arib-std-b67 -colorspace bt2020nc -c:a libopus
mk mpeg2.ts 720x576 25 10 ",setsar=16/15" -c:v mpeg2video -b:v 6M -g 15 -bf 2 -c:a mp2
mk mpeg2-i.ts 720x480 60000/1001 8 ",tinterlace=interleave_top,setsar=32/27" -c:v mpeg2video -b:v 6M -g 15 -bf 2 -flags +ilme+ildct -c:a ac3
mk mpeg2.mpg 720x480 30000/1001 8 ",setsar=8/9" -c:v mpeg2video -b:v 6M -g 15 -bf 2 -c:a mp2
mk asp.avi 640x480 25 10 "" -c:v mpeg4 -vtag XVID -b:v 2M -bf 2 -g 250 -c:a libmp3lame
mk wmv.wmv 640x360 25 8 "" -c:v wmv2 -b:v 3M -c:a wmav2
mk h264.flv 640x360 25 8 "" -c:v libx264 -preset fast -g 125 -bf 3 -pix_fmt yuv420p -c:a aac
mk prores.mov 1280x720 24 6 ",format=yuv422p10le" -pix_fmt yuv422p10le -c:v prores_ks -profile:v 2 -c:a pcm_s16le
mk prores4444.mov 1280x720 24 5 ",format=yuv444p10le" -c:v prores_ks -profile:v 4 -pix_fmt yuv444p10le -c:a pcm_s16le
mk h264-10.mkv 1280x720 24 8 ",format=yuv420p10le" -pix_fmt yuv420p10le -c:v libx264 -preset veryfast -g 192 -c:a aac
mk h264-422.mkv 1280x720 24 8 ",format=yuv422p" -pix_fmt yuv422p -c:v libx264 -preset veryfast -g 192 -c:a aac
mk h264-444.mkv 1280x720 24 8 ",format=yuv444p" -pix_fmt yuv444p -c:v libx264 -preset veryfast -g 192 -c:a aac
mk h264-i.ts 1920x1080 50 8 ",tinterlace=interleave_top" -c:v libx264 -preset veryfast -x264-params "tff=1:keyint=50:bframes=2:open-gop=1" -pix_fmt yuv420p -c:a ac3
mk h264-i10.ts 1280x720 50 6 ",tinterlace=interleave_top,format=yuv420p10le" -pix_fmt yuv420p10le -c:v libx264 -preset veryfast -x264-params "tff=1:keyint=50" -c:a ac3
mk hevc-open.ts 1280x720 24 8 "" -c:v libx265 -preset fast -x265-params "log-level=none:open-gop=1:keyint=48:bframes=3" -pix_fmt yuv420p -c:a ac3
mk full.avi 640x480 25 5 ",format=yuvj420p" -pix_fmt yuvj420p -c:v mjpeg -q:v 3 -c:a pcm_s16le
mk small.avi 96x64 15 5 "" -c:v mpeg4 -q:v 3 -c:a pcm_s16le
mk tall.mkv 360x640 30 5 "" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 2M -c:a libopus
mk vfr.mkv 640x360 30 12 ",select='not(between(t\,2.2\,8.9))*gt(random(1)\,0.2)'" -fps_mode vfr -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 2M -g 200 -c:a libopus
mk late.mkv 640x360 25 6 ",setpts=PTS+0.7/TB" -fps_mode vfr -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 2M -c:a libopus
mk 120.mkv 640x360 120 5 "" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 3M -c:a libopus
mk vp9-4k60.mkv 3840x2160 60 6 "" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -row-mt 1 -tile-columns 3 -b:v 25M -g 300 -c:a libopus
mk h264-10-4k.mkv 3840x2160 24 6 ",format=yuv420p10le" -pix_fmt yuv420p10le -c:v libx264 -preset ultrafast -g 144 -c:a aac
mk hevc-8k.mkv 7680x4320 24 4 "" -c:v hevc_videotoolbox -b:v 60M -tag:v hvc1 -pix_fmt yuv420p -c:a aac
mk prores-4k.mov 3840x2160 24 4 ",format=yuv422p10le" -pix_fmt yuv422p10le -c:v prores_videotoolbox -profile:v 3 -c:a pcm_s16le
[ -s noise.mkv ] || $F -v error -y -f lavfi -i "color=gray:s=1920x1080:r=30:d=8,noise=alls=90:allf=t" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 60M noise.mkv
[ -s start.mkv ] || $F -v error -y -i mpeg2.ts -c copy -output_ts_offset 10 start.mkv      # Matroska without an index here, its times from 10 s
[ -s short.mkv ] || $F -v error -y -i vp9.mkv -t 0.4 -c copy -an short.mkv
ls -la
