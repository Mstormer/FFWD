#!/bin/zsh
# Builds Bench/energy (it has its own spin(), so no Park.swift): Bench/build-energy.sh [output-name]
cd "${0:A:h}/.." || exit 1
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o Bench/energy/${1:-energy} $(print -l Player/*.swift | grep -v /main.swift) Bench/energy/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib
