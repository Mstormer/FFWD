#!/bin/zsh
# Packs build/FFWD.app into build/FFWD-<version>.dmg and build/FFWD-<version>.zip (the zip holds the dmg: what a release attaches)
set -e
cd "${0:A:h}/.."
APP=build/FFWD.app
VER=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $APP/Contents/Info.plist)
STAGE=$(mktemp -d build/dmg.XXXXXX)
ditto $APP $STAGE/FFWD.app; ln -s /Applications $STAGE/Applications
rm -f build/FFWD-$VER.dmg build/FFWD-$VER.zip
hdiutil create -quiet -volname FFWD -srcfolder $STAGE -fs HFS+ -format UDZO build/FFWD-$VER.dmg
/usr/bin/trash $STAGE
FFWD_SIGN_IDENTITY=${FFWD_SIGN_IDENTITY:-${FLICK_SIGN_IDENTITY:-}}
[[ -n $FFWD_SIGN_IDENTITY ]] && codesign --force --timestamp -s "$FFWD_SIGN_IDENTITY" build/FFWD-$VER.dmg      # a signed image is what notarization staples
(cd build && zip -q -X FFWD-$VER.zip FFWD-$VER.dmg)
echo "build/FFWD-$VER.dmg, build/FFWD-$VER.zip"
