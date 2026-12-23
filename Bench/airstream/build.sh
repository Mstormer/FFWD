#!/bin/zsh
# Bench/airstream/build.sh OUT main.swift [more.swift…]: a harness from the app's sources (without main.swift) plus the files named.
cd "${0:A:h}/../.."; out=$1; shift; rm -f "$out"
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o "$out" $(print -l Player/*.swift | grep -v /main.swift) Bench/Park.swift "$@" -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib 2>&1 | grep error:
[ -x "$out" ]
