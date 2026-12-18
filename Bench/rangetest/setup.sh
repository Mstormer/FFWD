#!/bin/zsh
# Makes rangetest's files in $1 and starts its three servers on 127.0.0.1 (ports 18601 no Range, 18602 Range, 18603 slow, no Range).
#   Bench/rangetest/setup.sh dir && CFFIXED_USER_HOME=dir/home Bench/rangetest/rangetest 18601 18602 18603 dir/cache Bench/rangetest/ytdlp-same
set -e
here=${0:A:h}; d=${1:?folder}; mkdir -p $d/www/hls $d/home; cd $d/www
ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=640x360:rate=30 -f lavfi -i sine=frequency=440 -t 12 -c:v libx264 -pix_fmt yuv420p -c:a aac -movflags +faststart clip.mp4
cp clip.mp4 clip.bin                                         # the same bytes under a name that says nothing
ffmpeg -loglevel error -y -i clip.mp4 -c copy -f hls -hls_time 4 -hls_playlist_type vod hls/index.m3u8
echo '<html><body><p>Not a video</p></body></html>' > page.html
mkfile -n 1200m big.mp4                                      # sparse: over a 1 GB limit without using the space
python3 -m http.server 18601 --bind 127.0.0.1 >/dev/null 2>&1 &
python3 $here/../rangeserver.py 18602 $d/www >/dev/null 2>&1 &
python3 $here/norange_slow.py 18603 $d/www 300000 >/dev/null 2>&1 &
sleep 1; echo "servers: 18601 18602 18603 (kill them when done: pkill -f 'http.server 18601|rangeserver.py 18602|norange_slow.py 18603')"
