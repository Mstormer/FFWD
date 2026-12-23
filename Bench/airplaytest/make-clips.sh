#!/bin/zsh
# Clips for `airplaytest FOLDER`:  zsh Bench/airplaytest/make-clips.sh FOLDER
set -e; mkdir -p "$1"; cd "$1"; ff=${FFMPEG:-/opt/homebrew/bin/ffmpeg}; q=(-nostdin -v error -y)
srt() { python3 -c 'import sys
n,o=sys.argv[1],float(sys.argv[2])
def t(x): m=round(x*1000); return "%02d:%02d:%02d,%03d"%(m//3600000,m//60000%60,m//1000%60,m%1000)
for i in range(300): print("%d\n%s --> %s\n%s %d <b>&</b>\n"%(i+1,t(i*2+o),t(i*2+o+1.6),n,i*2))' $1 $2 > $1.srt; }
srt One 0; srt Two 0.3
test=(-f lavfi -i testsrc=s=1280x720:r=30 -f lavfi -i sine=r=48000)
$ff $q $test -i One.srt -i Two.srt -map 0:v -map 1:a -map 2 -map 3 -t 600 -c:v libx264 -pix_fmt yuv420p -preset veryfast -bf 2 -g 60 -c:a aac -c:s srt -metadata:s:s:0 language=eng -metadata:s:s:0 title=One -metadata:s:s:1 language=heb -metadata:s:s:1 title=Two subs.mkv
cp One.srt subs.en.srt; cp One.srt film.srt; cp One.srt beside.srt
$ff $q $test -t 300 -c:v libx264 -pix_fmt yuv420p -preset veryfast -bf 2 -g 60 -c:a aac film.ts
$ff $q $test -t 60 -c:v libx264 -pix_fmt yuv420p -preset veryfast -c:a aac beside.mp4
$ff $q $test -t 120 -c:v libx264 -pix_fmt yuv420p -bf 0 -g 60 -c:a ac3 film.avi
$ff $q $test -t 60 -c:v mpeg4 -c:a mp3 asp.avi
$ff $q $test -t 20 -c:v prores_ks -profile:v 0 -c:a aac prores.mov
tail -c +$((188 * 1501 + 1)) film.ts > cut.ts
