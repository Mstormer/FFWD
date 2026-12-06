#!/bin/zsh
# Builds one harness: Bench/build-harness.sh opentest   (needs Bench/Park.swift; output Bench/<name>/<name>)
cd "${0:A:h}/.." || exit 1
n=$1
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o Bench/$n/$n $(print -l Player/*.swift | grep -v /main.swift) Bench/Park.swift Bench/$n/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
