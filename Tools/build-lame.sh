#!/bin/zsh
# Builds the LAME MP3 encoder Flick bundles for saving recordings as MP3 (LGPL 2 or later). Encoder only: no command-line
# program, no decoder. The source tree stays untouched: configure builds a static library and this script links it into
# the dynamic library the app ships, so users can swap in their own build.
# Output: Vendor/lame/{include,lib}. Source: the unmodified release tarball, kept in Vendor/src.
set -e
cd "${0:A:h}/.."
VER=4.0
SHA=3df5124d5ad3a98312ffd7ba6a9b36230e4f8a3e66d3ce0f425e336c32d216eb
OUT=$PWD/Vendor/lame
mkdir -p Vendor/src
cd Vendor/src
[[ -f lame-$VER.tar.gz ]] || curl -sSfL -o lame-$VER.tar.gz https://downloads.sourceforge.net/project/lame/lame/$VER/lame-$VER.tar.gz
echo "$SHA  lame-$VER.tar.gz" | shasum -a 256 -c -
[[ -d lame-$VER ]] || tar xf lame-$VER.tar.gz
# built outside the source tree
rm -rf lame-build; mkdir lame-build; cd lame-build
# configure insists on pkg-config, only to look for libraries the encoder doesn't use; this stand-in finds none
print -l '#!/bin/sh' '[ "$1" = --atleast-pkgconfig-version ]' > no-pkg-config; chmod +x no-pkg-config
PKG_CONFIG=$PWD/no-pkg-config ../lame-$VER/configure --build=aarch64-apple-darwin --prefix=/lame CC=clang CFLAGS="-O2 -arch arm64 -mmacosx-version-min=14.0" \
  --enable-static --disable-shared --disable-frontend --disable-decoder --disable-gtktest --disable-analyzer-hooks >/dev/null
make -j8 >/dev/null
mkdir -p "$OUT/include/lame" "$OUT/lib"
cp ../lame-$VER/include/lame.h "$OUT/include/lame/"
clang -dynamiclib -arch arm64 -mmacosx-version-min=14.0 -Wl,-all_load libmp3lame/.libs/libmp3lame.a \
  -install_name @rpath/libmp3lame.0.dylib -o "$OUT/lib/libmp3lame.0.dylib"
ln -sf libmp3lame.0.dylib "$OUT/lib/libmp3lame.dylib"
cd ..; rm -rf lame-build
ls -la "$OUT/lib"
