#!/bin/zsh
# Clips for Bench/aspecttest: 4:3 (480x360), green, a red stripe over the left tenth, a blue one over the top tenth (the picture's
# edges and its stretch can be measured from them). Output Media/aspect/: stripes.mp4 (native player), stripes.avi (FFmpeg).
cd "${0:A:h}/.." || exit 1
mkdir -p Media/aspect
F=/opt/homebrew/bin/ffmpeg
VF="drawbox=x=48:y=0:w=432:h=36:color=0x0000ff:t=fill,drawbox=x=0:y=0:w=48:h=360:color=0xff0000:t=fill,format=yuv420p"
$F -y -v error -f lavfi -i "color=c=0x00c000:s=480x360:r=25:d=12" -vf "$VF" -c:v libx264 -pix_fmt yuv420p -g 25 Media/aspect/stripes.mp4
$F -y -v error -f lavfi -i "color=c=0x00c000:s=480x360:r=25:d=12" -vf "$VF" -c:v mpeg4 -q:v 2 -g 25 Media/aspect/stripes.avi
ls -l Media/aspect
