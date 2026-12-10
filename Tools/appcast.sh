#!/bin/zsh
# Adds a release to appcast.xml (the feed Sparkle reads: https://raw.githubusercontent.com/Mstormer/FFWD/main/appcast.xml).
# usage: Tools/appcast.sh <version> <release-notes.html>      run after Tools/notarize.sh, before `gh release create`
# Signs build/FFWD-<version>.dmg (the stapled, notarized image) with the owner's Sparkle private key (login keychain,
# account "flick"; see CLAUDE.md "Updates"), then puts a new <item> at the top of appcast.xml. Commit and push appcast.xml
# only after the GitHub release with that dmg is up: Sparkle offers the update as soon as the feed shows it.
# The feed's enclosure is not the dmg but build/FFWD-<version>-update.zip, with the dmg's app in it twice, as FFWD.app and
# Flick.app: Sparkle finds the app to install by the installed app's file name (or bundle ID), so a Flick 0.4.7 copy found
# nothing in an FFWD-only update ("No suitable install is found", owner hit it on 0.4.8, 2026-12-10). Renaming the bundle
# folder leaves the code signature and the stapled ticket valid. Upload the zip to the `update-files` pre-release
# (`gh release upload update-files build/FFWD-<version>-update.zip -R Mstormer/FFWD`), never to the version's release,
# which carries only the dmg (owner, 2026-12-06).
# The release notes are required (owner, 2026-12-03): "Release Notes/<version>.html", major new features each with a short heading and one or two
# plain sentences, fixes as one short bulleted list; no internals or model names. There is no default text.
set -eu
cd "${0:A:h}/.."
VER=${1:?usage: Tools/appcast.sh <version> <release-notes.html>}
NOTES_FILE=${2:?usage: Tools/appcast.sh <version> <release-notes.html>  (release notes are required: write Release Notes/$VER.html first)}
[[ -s $NOTES_FILE ]] || { echo "$NOTES_FILE is missing or empty: write the release notes first" >&2; exit 1; }
DMG=build/FFWD-$VER.dmg APP=build/FFWD.app SP=Vendor/sparkle/bin
[[ -f $DMG ]] || { echo "no $DMG (run Tools/notarize.sh first)" >&2; exit 1; }
plist() { /usr/libexec/PlistBuddy -c "Print $1" $APP/Contents/Info.plist; }
[[ $(plist CFBundleShortVersionString) == $VER ]] || { echo "build/FFWD.app is not version $VER" >&2; exit 1; }
KEY=$(plist SUPublicEDKey)
[[ ${#KEY} == 44 ]] || { echo "the app has no real SUPublicEDKey (still the placeholder in make-app.sh): users could never install this update" >&2; exit 1; }
[[ $($SP/generate_keys --account flick -p) == $KEY ]] || { echo "the key in the keychain (account flick) is not the one built into the app" >&2; exit 1; }
grep -q "<sparkle:shortVersionString>$VER<" appcast.xml && { echo "appcast.xml already has $VER" >&2; exit 1; }
ZIP=build/FFWD-$VER-update.zip W=$(mktemp -d)
mkdir $W/m $W/pack
hdiutil attach -nobrowse -readonly -mountpoint $W/m $DMG >/dev/null
ditto $W/m/FFWD.app $W/pack/FFWD.app && ditto $W/m/FFWD.app $W/pack/Flick.app
hdiutil detach $W/m >/dev/null
for a in FFWD Flick; do codesign --verify --deep --strict $W/pack/$a.app; done
rm -f $ZIP; ditto -c -k --norsrc --noextattr --noqtn $W/pack $ZIP      # no __MACOSX folders: Sparkle could match __MACOSX/Flick.app
rm -rf $W
SIG=$($SP/sign_update --account flick $ZIP)            # sparkle:edSignature="…" length="…"
NOTES=$(<$NOTES_FILE)
ITEM=$(cat <<ITEM
    <item>
      <title>Version $VER</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$(plist CFBundleVersion)</sparkle:version>
      <sparkle:shortVersionString>$VER</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(plist LSMinimumSystemVersion)</sparkle:minimumSystemVersion>
      <description><![CDATA[$NOTES]]></description>
      <enclosure url="https://github.com/Mstormer/FFWD/releases/download/update-files/FFWD-$VER-update.zip" type="application/zip" $SIG/>
    </item>
ITEM
)
ITEM=$ITEM awk '{ print } /<!-- items: newest first -->/ { print ENVIRON["ITEM"] }' appcast.xml > appcast.xml.new && mv appcast.xml.new appcast.xml
xmllint --noout appcast.xml
echo "appcast.xml now lists $VER. Upload the dmg to the v$VER release and $ZIP to the update-files pre-release, then commit and push appcast.xml."
