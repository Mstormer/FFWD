#!/bin/zsh
# Barcoded copies of the three promo clips, so every test (click, drag, play 1x and 4x, frame rate) runs on the
# same files for FFWD, IINA and VLC (owner, 2026-12-10: "ensure the whole suite of tests uses the same video files
# so that everything is fair and comparable"). The originals (LinkSrc.noindex/<name>: symlinks to the footage) are
# only read, in place.
# Each copy keeps the original's codec, size, frame rate, bitrate and keyframe spacing (H.264 every 30 frames,
# HEVC every 300), with the frame-number barcode at (1920, 600) where bench.swift reads it.
# Output: ~/Movies/FFWD-bench/<name>-bar.mp4 (outside Documents: VLC has no access there and FFWD's test build
# would ask). About 4 GB in all.
set -eu -o pipefail
B=${BENCH_ROOT:-${0:A:h:h:h}}; OUTD=$HOME/Movies/FFWD-bench; mkdir -p $OUTD $B/Media
free=$(df -g / | awk 'NR==2{print $4}'); (( free >= 9 )) || { echo "disk $free GB: need 9"; exit 2; }
R=30000/1001
BAR="color=c=black:s=1536x96:r=$R,format=gray,geq=lum='if(lt(Y,48), if(mod(floor(N/pow(2,floor(X/96))),2),235,16), if(mod(floor(N/pow(2,floor(X/96))),2),16,235))'"
# ${R}[v], never $R[v]: zsh reads $R[v] as a subscript and the filter loses its label (no barcode, 25 fps)
F="[0:v]setpts=N/(${R}*TB),fps=${R}[v];${BAR}[b];[v][b]overlay=1920:600:shortest=1,format=yuv420p[o]"
TAGS=(-colorspace bt709 -color_primaries bt709 -color_trc bt709)
mk() {   # name codec bitrate gop
  local src=$(readlink $B/LinkSrc.noindex/$1) out=$OUTD/${1%.*}-bar.mp4 enc
  [[ -s $out ]] && { echo "have $out"; return; }
  [[ $2 == hevc ]] && enc=(-c:v hevc_videotoolbox -profile:v main -tag:v hvc1) || enc=(-c:v h264_videotoolbox -profile:v high)
  echo "$(date +%T) making $out from $src"
  nice -n 10 ffmpeg -y -v error -i "$src" -filter_complex "$F" -map '[o]' -an $enc -b:v $3 -maxrate $3 -g $4 -keyint_min $4 $TAGS -movflags +faststart $out.part.mp4
  mv $out.part.mp4 $out
  ln -sfn $out $B/LinkSrc.noindex/${1%.*}-bar.mp4; ln -sfn $out $B/Media/${1%.*}-bar.mp4
}
mk DJI_0894.MP4 h264 133M 30         # the encoder averages about 0.7 of the target: lands near the original 93 Mbit/s
mk DJI_0705.MP4 h264 133M 30
mk DJI_0840-h265.mp4 hevc 62M 300     # original 43 Mbit/s
echo "$(date +%T) barcoded clips ready"
