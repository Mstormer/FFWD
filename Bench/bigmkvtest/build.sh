#!/bin/zsh
# Builds bigmkvtest with the old parser beside it (Bench/build-harness.sh takes main.swift only).
cd "${0:A:h}/../.." || exit 1
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o Bench/bigmkvtest/bigmkvtest $(print -l Player/*.swift | grep -v /main.swift) Bench/Park.swift Bench/bigmkvtest/OldMKV.swift Bench/bigmkvtest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
