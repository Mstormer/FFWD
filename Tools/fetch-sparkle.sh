#!/bin/zsh
# Fetches Sparkle (MIT, https://sparkle-project.org) into Vendor/sparkle: Sparkle.framework (what make-app.sh bundles),
# bin/sign_update and bin/generate_keys (the owner's release tools) and LICENSE. Vendor/ is not in git.
# The official release tarball is pinned by SHA-256 (the digest GitHub shows for the asset). With SPARKLE_FROM=<dir> the
# same version is copied from a folder that already holds it instead (a SwiftPM artifact such as
# Docuria/.build/artifacts/sparkle/Sparkle, whose xcframework SwiftPM checked against its own pinned checksum).
set -e
cd "${0:A:h}/.."
VER=2.10.1
SHA=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
URL=https://github.com/sparkle-project/Sparkle/releases/download/$VER/Sparkle-$VER.tar.xz
OUT=$PWD/Vendor/sparkle
if [[ -n $SPARKLE_FROM ]]; then
  SRC=$SPARKLE_FROM
  FW=$(print -l $SRC/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework(N) $SRC/Sparkle.framework(N) | head -1)
  BIN=$SRC/bin
else
  mkdir -p Vendor/src; cd Vendor/src
  [[ -f Sparkle-$VER.tar.xz ]] || curl -sSfL -o Sparkle-$VER.tar.xz $URL
  echo "$SHA  Sparkle-$VER.tar.xz" | shasum -a 256 -c -
  rm -rf sparkle-$VER; mkdir sparkle-$VER; tar xf Sparkle-$VER.tar.xz -C sparkle-$VER
  SRC=$PWD/sparkle-$VER; FW=$SRC/Sparkle.framework; BIN=$SRC/bin; cd ../..
fi
[[ -d $FW && -x $BIN/sign_update ]] || { echo "Sparkle.framework or bin/sign_update not found in $SRC" >&2; exit 1; }
[[ $(plutil -extract CFBundleShortVersionString raw $FW/Resources/Info.plist) == $VER ]] || { echo "not Sparkle $VER" >&2; exit 1; }
rm -rf $OUT; mkdir -p $OUT/bin
ditto $FW $OUT/Sparkle.framework                      # ditto keeps the framework's symlinks
cp $BIN/sign_update $BIN/generate_keys $OUT/bin/; cp $SRC/LICENSE $OUT/LICENSE
echo "Sparkle $VER in $OUT"
