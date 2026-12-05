#!/bin/zsh
# Adds a release to appcast.xml (the feed Sparkle reads: https://raw.githubusercontent.com/Mstormer/Flick/main/appcast.xml).
# usage: Tools/appcast.sh <version> <release-notes.html>      run after Tools/notarize.sh, before `gh release create`
# Signs build/Flick-<version>.dmg (the stapled, notarized image) with the owner's Sparkle private key (login keychain,
# account "flick"; see CLAUDE.md "Updates"), then puts a new <item> at the top of appcast.xml. Commit and push appcast.xml
# only after the GitHub release with that dmg is up: Sparkle offers the update as soon as the feed shows it.
# The release notes are required (owner, 2026-12-03): "Release Notes/<version>.html", major new features each with a short heading and one or two
# plain sentences, fixes as one short bulleted list; no internals or model names. There is no default text.
set -eu
cd "${0:A:h}/.."
VER=${1:?usage: Tools/appcast.sh <version> <release-notes.html>}
NOTES_FILE=${2:?usage: Tools/appcast.sh <version> <release-notes.html>  (release notes are required: write Release Notes/$VER.html first)}
[[ -s $NOTES_FILE ]] || { echo "$NOTES_FILE is missing or empty: write the release notes first" >&2; exit 1; }
DMG=build/Flick-$VER.dmg APP=build/Flick.app SP=Vendor/sparkle/bin
[[ -f $DMG ]] || { echo "no $DMG (run Tools/notarize.sh first)" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "Print $1" $APP/Contents/Info.plist; }
[[ $(plist CFBundleShortVersionString) == $VER ]] || { echo "build/Flick.app is not version $VER" >&2; exit 1; }
KEY=$(plist SUPublicEDKey)
[[ ${#KEY} == 44 ]] || { echo "the app has no real SUPublicEDKey (still the placeholder in make-app.sh): users could never install this update" >&2; exit 1; }
[[ $($SP/generate_keys --account flick -p) == $KEY ]] || { echo "the key in the keychain (account flick) is not the one built into the app" >&2; exit 1; }
grep -q "<sparkle:shortVersionString>$VER<" appcast.xml && { echo "appcast.xml already has $VER" >&2; exit 1; }
SIG=$($SP/sign_update --account flick $DMG)            # sparkle:edSignature="…" length="…"
NOTES=$(<$NOTES_FILE)
ITEM=$(cat <<ITEM
    <item>
      <title>Version $VER</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$(plist CFBundleVersion)</sparkle:version>
      <sparkle:shortVersionString>$VER</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(plist LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <description><![CDATA[$NOTES]]></description>
      <enclosure url="https://github.com/Mstormer/Flick/releases/download/v$VER/Flick-$VER.dmg" type="application/x-apple-diskimage" $SIG/>
    </item>
ITEM
)
ITEM=$ITEM awk '{ print } /<!-- items: newest first -->/ { print ENVIRON["ITEM"] }' appcast.xml > appcast.xml.new && mv appcast.xml.new appcast.xml
xmllint --noout appcast.xml
echo "appcast.xml now lists $VER. Upload the dmg to the v$VER release, then commit and push appcast.xml."
