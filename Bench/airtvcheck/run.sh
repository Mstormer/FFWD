#!/bin/zsh
# What an Apple TV does with FFWD's kind of stream: subtitles, slow pieces, seeks, open GOPs, HDR.
#   zsh Bench/airtvcheck/run.sh --tv     with a TV: a window opens; choose the TV there, then answer its questions (about 5 minutes).
#                                        It serves test pictures on this network, to whoever has the random address, until it is closed.
#   zsh Bench/airtvcheck/run.sh          without one: this Mac's own player, nothing on screen, only 127.0.0.1 (about 2 minutes).
# Everything asked for is in the log; the answers and the log go to results.txt beside the clips (AIRTVCHECK_DIR, default: a temporary folder).
set -e
here="${0:A:h}"; dir="${AIRTVCHECK_DIR:-${TMPDIR:-/tmp/}airtvcheck}"; ff="${FFMPEG:-$(command -v ffmpeg || echo /opt/homebrew/bin/ffmpeg)}"
mkdir -p "$dir"
hls() { # name, seconds, then the encoder's words
    local n=$1 s=$2; shift 2
    [[ -f "$dir/$n/done" ]] && return
    echo "making $n…"; mkdir -p "$dir/$n"
    (cd "$dir/$n" && "$ff" -nostdin -v error -y -f lavfi -i "testsrc=s=1280x720:r=30" -f lavfi -i "sine=f=330:b=4:r=48000,volume=0.15" -t $s "$@" -c:a aac -b:a 128k -ac 2 \
        -f hls -hls_time 4 -hls_playlist_type vod -hls_segment_type fmp4 -hls_fmp4_init_filename i.mp4 -hls_segment_filename 'p%d.m4s' v.m3u8 && touch done)
}
hls main 240 -output_ts_offset 1 -hls_segment_options movflags=+frag_discont -c:v libx264 -preset veryfast -pix_fmt yuv420p -g 120 -keyint_min 120 -sc_threshold 0 -bf 2 -b:v 3M
hls open 60 -c:v libx264 -preset veryfast -pix_fmt yuv420p -bf 3 -b:v 3M -x264-params "open-gop=1:keyint=30:min-keyint=30:scenecut=0:b-pyramid=0"
hls pq 60 -vf "format=yuv420p10le" -c:v libx265 -preset veryfast -tag:v hvc1 -b:v 4M -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc \
    -x265-params "log-level=error:keyint=120:min-keyint=120:scenecut=0:open-gop=0:bframes=0:hdr10=1:repeat-headers=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400"
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o "$dir/airtvcheck" "$here/main.swift"
"$dir/airtvcheck" "$dir" "$@"
