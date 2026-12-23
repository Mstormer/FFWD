cd "${0:A:h}/../.."; rm -f Bench/airspike/airspike
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o Bench/airspike/airspike $(print -l Player/*.swift | grep -v /main.swift) Bench/Park.swift Bench/airspike/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -Xcc -IVendor/lame/include -L Vendor/ffmpeg/lib -L Vendor/lame/lib -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/lame/lib 2>&1 | grep error:
[ -x Bench/airspike/airspike ]
