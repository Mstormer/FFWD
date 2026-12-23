#!/bin/zsh
# Bench/airstreamtest/clips.sh DIR: small Matroska clips for airstreamtest. flash-*: a white picture and a 1 kHz beep together every 120 pictures (4.004 s);
# sine-*: 440 Hz all through; others: sound that starts late, ends early, has a hole, more tracks, anamorphic, long picture groups, HDR tags.
set -e
here=${0:A:h}
D=$1; cd $D
F=(ffmpeg -v error -y)
V=(-c:v libx264 -preset veryfast -pix_fmt yuv420p -g 60 -bf 3 -x264-params open-gop=1)
[[ -f flash.mkv ]] || $F -f lavfi -i "color=black:s=640x360:r=30000/1001:d=60,drawbox=c=white:t=fill:enable='between(mod(n,120),60,62)'" $V flash.mkv
# the beep starts with the first white picture
B="aevalsrc='if(between(mod(t,4.004),2.002,2.102),0.5*sin(2*PI*1000*t),0)':s=48000:d=60"
S51="$B,pan=5.1|FL=0*c0|FR=0*c0|FC=c0|LFE=0*c0|BL=0*c0|BR=0*c0"
flash() { [[ -f flash-$1.mkv ]] || $F -i flash.mkv -f lavfi -i "$2" -map 0:v -map 1:a -c:v copy "${@:3}" flash-$1.mkv }
flash aac "$B,aformat=channel_layouts=stereo" -c:a aac -b:a 128k
flash aac51 "$S51" -c:a aac -b:a 320k
flash ac3 "$S51" -c:a ac3 -b:a 448k
flash eac3 "$S51" -c:a eac3 -b:a 384k
flash dts "$S51" -c:a dca -strict -2 -b:a 1509k
flash flac "$B,aresample=44100,aformat=channel_layouts=stereo" -c:a flac
flash opus "$B,aformat=channel_layouts=stereo" -c:a libopus -b:a 128k
flash opus51 "$S51" -c:a libopus -b:a 320k -mapping_family 1
flash vorbis "$B,aformat=channel_layouts=stereo" -c:a vorbis -strict -2 -b:a 192k
flash truehd "$S51" -c:a truehd -strict -2
flash pcm "$B,aformat=channel_layouts=stereo" -c:a pcm_s24le
flash mp3 "$B,aresample=44100,aformat=channel_layouts=mono" -c:a libmp3lame -b:a 128k
flash mp2 "$B,aformat=channel_layouts=stereo" -c:a mp2 -b:a 256k
flash he "$B,aformat=channel_layouts=stereo" -c:a aac_at -profile:a 4 -b:a 64k
flash wma "$B,aformat=channel_layouts=stereo" -c:a wmav2 -b:a 128k
flash adpcm "$B,aformat=channel_layouts=stereo" -c:a adpcm_ms
flash pcm8 "$B,aformat=channel_layouts=mono" -c:a pcm_u8
flash eac3low "$B,aformat=channel_layouts=stereo" -c:a eac3 -b:a 96k
sine() { [[ -f sine-$1.mkv ]] || $F -i flash.mkv -f lavfi -i "sine=440:r=48000:d=60,volume=4,$2" -map 0:v -map 1:a -c:v copy "${@:3}" sine-$1.mkv }
P51="pan=5.1|FL=0.3*c0|FR=0.3*c0|FC=0.3*c0|LFE=0*c0|BL=0.3*c0|BR=0.3*c0"
sine aac "aformat=channel_layouts=stereo" -c:a aac -b:a 192k
sine aac44 "aresample=44100,aformat=channel_layouts=mono" -c:a aac -b:a 128k
sine ac3 "$P51" -c:a ac3 -b:a 448k
sine eac3 "$P51" -c:a eac3 -b:a 448k
sine dts "$P51" -c:a dca -strict -2 -b:a 1509k
sine flac44 "aresample=44100,aformat=channel_layouts=stereo" -c:a flac
sine flac96 "aresample=96000,aformat=channel_layouts=stereo" -c:a flac
sine opus "aformat=channel_layouts=stereo" -c:a libopus -b:a 192k
sine truehd "$P51" -c:a truehd -strict -2
sine vorbis "aformat=channel_layouts=stereo" -c:a vorbis -strict -2 -b:a 256k
sine pcm "aformat=channel_layouts=stereo" -c:a pcm_s16le
sine mp3 "aresample=44100,aformat=channel_layouts=stereo" -c:a libmp3lame -b:a 192k
for k in flash sine; do [[ -f $k-stored.mkv ]] || python3 $here/strip.py $k-ac3.mkv $k-stored.mkv; done
for c in aac ac3 eac3 dts opus; do
  # sound from 9 s to 41 s only; and a hole from 21 s to 33 s
  [[ -f late-$c.mkv ]] || $F -i flash-$c.mkv -map 0 -c copy -bsf:a "noise=drop='lt(pts*tb,9)+gt(pts*tb,41)'" late-$c.mkv
  [[ -f hole-$c.mkv ]] || $F -i flash-$c.mkv -map 0 -c copy -bsf:a "noise=drop='between(pts*tb,21,33)'" hole-$c.mkv
done
[[ -f many.mkv ]] || $F -i flash-ac3.mkv -i flash-aac.mkv -i flash-dts.mkv -i flash-opus.mkv -map 0:v -map 0:a -map 1:a -map 2:a -map 3:a -c copy \
  -metadata:s:a:0 language=eng -metadata:s:a:1 language=ger -metadata:s:a:1 title='The "director" speaks' -metadata:s:a:2 language=fre -metadata:s:a:3 language=und -disposition:a:0 0 -disposition:a:1 default many.mkv
[[ -f wide.mkv ]] || $F -i flash-aac.mkv -vf scale=720:576,setsar=64/45 $V -c:a copy wide.mkv
[[ -f long.mkv ]] || $F -i flash-aac.mkv -c:v libx264 -preset veryfast -g 100000 -keyint_min 100000 -sc_threshold 0 -bf 3 -force_key_frames 0,27 -c:a copy long.mkv
[[ -f silent.mkv ]] || $F -i flash.mkv -c copy silent.mkv
[[ -f short.mkv ]] || $F -i flash-dts.mkv -t 1.5 -c:v libx264 -c:a copy short.mkv
hdr() { [[ -f $1.mkv ]] || $F -i flash-aac.mkv -t 20 -c:v libx265 -preset ultrafast -pix_fmt yuv420p10le -x265-params "log-level=error:colorprim=bt2020:transfer=$2:colormatrix=bt2020nc:keyint=60" -color_primaries bt2020 -color_trc $2 -colorspace bt2020nc -c:a copy $1.mkv }
hdr pq smpte2084
hdr hlg arib-std-b67
ls *.mkv | wc -l
