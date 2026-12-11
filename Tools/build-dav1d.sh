#!/bin/zsh
# Builds the dav1d AV1 decoder FFWD bundles so AV1 plays on Macs without AV1 hardware (M1, M2). BSD 2-Clause.
# The library only: no command-line player, no tests. Shared, so users can swap in their own build (like FFmpeg and LAME).
# Needs meson and ninja (Homebrew); installs meson when it is missing and says so. arm64, macOS 14.2 and later.
# Output: Vendor/dav1d/{include,lib} (lib/pkgconfig/dav1d.pc is what Tools/build-ffmpeg.sh reads).
# Source: the unmodified release tarball, kept in Vendor/src.
set -e
cd "${0:A:h}/.."
VER=1.5.5
SHA=ca96b1d0ba3f01f55de7231d775892b64994ba061aaeeaaa4f662a390b3abf9e
OUT=$PWD/Vendor/dav1d
export PATH=/opt/homebrew/bin:/usr/local/bin:$PATH
for t in meson ninja; do
  command -v $t >/dev/null || { echo "$t is missing: installing it with Homebrew (brew install $t)" >&2; brew install $t; }
done
mkdir -p Vendor/src
cd Vendor/src
[[ -f dav1d-$VER.tar.xz ]] || curl -sSfLO https://downloads.videolan.org/pub/videolan/dav1d/$VER/dav1d-$VER.tar.xz
echo "$SHA  dav1d-$VER.tar.xz" | shasum -a 256 -c -
[[ -d dav1d-$VER ]] || tar xf dav1d-$VER.tar.xz
# built outside the source tree, into a fresh prefix that replaces the old one only when the build has worked
rm -rf dav1d-build "$OUT.new"
export MACOSX_DEPLOYMENT_TARGET=14.2 CFLAGS="-arch arm64 -mmacosx-version-min=14.2" LDFLAGS="-arch arm64 -mmacosx-version-min=14.2"
meson setup dav1d-build dav1d-$VER --prefix="$OUT.new" --libdir=lib --buildtype=release --default-library=shared \
  -Denable_tools=false -Denable_tests=false -Denable_examples=false -Denable_docs=false >/dev/null
ninja -C dav1d-build >/dev/null
ninja -C dav1d-build install >/dev/null
# the library carries @rpath names (the app and FFmpeg find it through their rpaths); the pkg-config file points at the final place
lib=$(print "$OUT.new"/lib/libdav1d.[0-9]*.dylib(N[1]))
[[ -n $lib ]] || { echo "no dav1d library was built" >&2; exit 1; }
install_name_tool -id "@rpath/${lib:t}" "$lib"
sed -i '' "s#$OUT.new#$OUT#g" "$OUT.new"/lib/pkgconfig/dav1d.pc
[[ -d $OUT.old ]] && /usr/bin/trash "$OUT.old"
[[ -d $OUT ]] && mv "$OUT" "$OUT.old"
mv "$OUT.new" "$OUT"
rm -rf dav1d-build
[[ -d $OUT.old ]] && /usr/bin/trash "$OUT.old"
ls -la "$OUT/lib"
