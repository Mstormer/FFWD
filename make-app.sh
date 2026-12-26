#!/bin/zsh
# Builds build/FFWD.app from Player/*.swift
set -e
cd "${0:A:h}"
APP=build/FFWD.app
FF=Vendor/ffmpeg
LAME=Vendor/lame
DAV1D=Vendor/dav1d
SPARKLE=Vendor/sparkle
# Sparkle's public EdDSA key (the owner's, from Vendor/sparkle/bin/generate_keys --account flick; see CLAUDE.md "Updates").
# (Made 2026-12-03; the private key is in the login keychain, account flick: the account keeps its old name, a new one would be a
# new key no installed copy trusts.) FFWD_UPDATE_PUBLIC_KEY overrides it (FLICK_UPDATE_PUBLIC_KEY, the old name, still works). With anything other than
# 44 characters here, this build's updater is inert: it never loads Sparkle, and Check for Updates… says updates are not set up.
SU_PUBLIC_ED_KEY=${FFWD_UPDATE_PUBLIC_KEY:-${FLICK_UPDATE_PUBLIC_KEY:-/XUIPOFvyocSqoOXn0LZuE8SaxJTjwO+r3MXVSAzzc8=}}
SU_FEED_URL=https://raw.githubusercontent.com/Mstormer/FFWD/main/appcast.xml
# FFWD_SIGN_IDENTITY="Developer ID Application: …" (or the old FLICK_SIGN_IDENTITY) signs for distribution (hardened runtime, secure timestamp, Tools/FFWD.entitlements);
# without it the build is ad-hoc signed for this Mac only. Tools/notarize.sh then notarizes it (see SECURITY.md).
FFWD_SIGN_IDENTITY=${FFWD_SIGN_IDENTITY:-${FLICK_SIGN_IDENTITY:-}}
# A test build is signed with the same Developer ID when it is in the keychain (no timestamp, not notarized): macOS keeps
# folder permissions and the like against the signature, and an ad-hoc one is new every build, so it asked again each
# time (owner 2026-12-20). FFWD_TEST_IDENTITY=- forces ad-hoc. Only FFWD_SIGN_IDENTITY makes a release build.
TEST_ID=${FFWD_TEST_IDENTITY:-"Developer ID Application: Amplify Interactions LLC (778HVWJ6G4)"}
[[ $TEST_ID == - ]] || security find-identity -v -p codesigning | grep -qF "$TEST_ID" || TEST_ID=-
if [[ -n $FFWD_SIGN_IDENTITY ]]; then SIGN=(codesign --force --options runtime --timestamp -s "$FFWD_SIGN_IDENTITY")
elif [[ $TEST_ID != - ]]; then SIGN=(codesign --force --options runtime --timestamp=none -s "$TEST_ID"); else SIGN=(codesign --force -s -); fi
# FFWD's own OpenSubtitles API key (one per app, made by the owner on opensubtitles.com/consumers). It is never in git (the repo is
# public): FFWD_OPENSUBTITLES_KEY, else the login keychain item `security add-generic-password -a ffwd -s ffwd-opensubtitles-key -w`.
# Without one, File › Search Online Subtitles… and its Settings section are left out; a signed (release) build stops instead,
# unless FFWD_ALLOW_NO_SUBTITLES=1.
OS_KEY=${FFWD_OPENSUBTITLES_KEY:-$(security find-generic-password -a ffwd -s ffwd-opensubtitles-key -w 2>/dev/null || true)}
[[ -z $OS_KEY || $OS_KEY =~ ^[A-Za-z0-9_-]{8,128}$ ]] || { echo "error: the OpenSubtitles key holds characters an API key doesn't" >&2; exit 1; }
if [[ -z $OS_KEY ]]; then
  echo "warning: no OpenSubtitles key (FFWD_OPENSUBTITLES_KEY or keychain item ffwd-opensubtitles-key): online subtitles are left out of this build" >&2
  if [[ -n $FFWD_SIGN_IDENTITY && -z $FFWD_ALLOW_NO_SUBTITLES ]]; then echo "          A release build stops here (FFWD_ALLOW_NO_SUBTITLES=1 builds anyway)." >&2; exit 1; fi
fi
[[ -f $DAV1D/lib/libdav1d.dylib ]] || Tools/build-dav1d.sh
[[ -f $FF/lib/libavcodec.dylib ]] || Tools/build-ffmpeg.sh
[[ -f $LAME/lib/libmp3lame.0.dylib ]] || Tools/build-lame.sh
[[ -d $SPARKLE/Sparkle.framework ]] || Tools/fetch-sparkle.sh
rm -rf $APP; mkdir -p $APP/Contents/{MacOS,Resources,Frameworks}
# The player code is FFWDKit.framework, shared by the app and its Quick Look extension (owner 2026-12-20: Quick Look only if
# it adds almost nothing). -enable-testing lets the two small executables reach its internal types (@testable import)
# without making the whole player public. The app's own executable is Player/main.swift alone.
KIT=$APP/Contents/Frameworks/FFWDKit.framework; KITTMP=build/kit-module; rm -rf $KITTMP; mkdir -p $KIT/Versions/A/Resources $KITTMP
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -emit-library -enable-testing -module-name FFWDKit \
  -emit-module -emit-module-path $KITTMP/FFWDKit.swiftmodule -o $KIT/Versions/A/FFWDKit \
  -Xlinker -install_name -Xlinker @rpath/FFWDKit.framework/Versions/A/FFWDKit $(print -l Player/*.swift | grep -v /main.swift) \
  -I Player/CFFmpeg -Xcc -I$FF/include -Xcc -I$LAME/include -L $FF/lib -L $LAME/lib -Xlinker -rpath -Xlinker @loader_path/../../..
ln -s A $KIT/Versions/Current; ln -s Versions/Current/FFWDKit $KIT/FFWDKit; ln -s Versions/Current/Resources $KIT/Resources
{ echo 'import AppKit'; echo '@testable import FFWDKit'; grep -v '^import AppKit$' Player/main.swift; } > $KITTMP/main.swift
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o $APP/Contents/MacOS/FFWD $KITTMP/main.swift -I $KITTMP -F $APP/Contents/Frameworks -framework FFWDKit \
  -I Player/CFFmpeg -Xcc -I$FF/include -Xcc -I$LAME/include -Xlinker -rpath -Xlinker @executable_path/../Frameworks
# the browser extensions' helper (Bridge/): FFWD copies it out for Firefox and Chrome, so no Python is needed
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -o $APP/Contents/MacOS/ffwd-bridge Bridge/Bridge.swift Bridge/main.swift
# Quick Look preview extension: QuickLook/Preview.swift on the same framework
QLX=$APP/Contents/PlugIns/FFWDPreview.appex; mkdir -p $QLX/Contents/MacOS
swiftc -O -swift-version 5 -target arm64-apple-macos14.2 -parse-as-library -module-name FFWDPreview -o $QLX/Contents/MacOS/FFWDPreview QuickLook/Preview.swift \
  -I $KITTMP -F $APP/Contents/Frameworks -framework FFWDKit -framework Quartz -I Player/CFFmpeg -Xcc -I$FF/include -Xcc -I$LAME/include \
  -Xlinker -e -Xlinker _NSExtensionMain -Xlinker -rpath -Xlinker @executable_path/../../../../Frameworks
# the LGPL FFmpeg libraries, as separate dylibs (users may replace them with their own build)
for l in libavformat.63 libavcodec.63 libavutil.61 libswscale.10 libswresample.7; do
  cp -L $FF/lib/$l.dylib $APP/Contents/Frameworks/
  # libavcodec finds libdav1d beside itself (@loader_path); drop the build tree's path to it (the harnesses use that one)
  [[ $l == libavcodec.63 ]] && install_name_tool -delete_rpath $PWD/$DAV1D/lib $APP/Contents/Frameworks/$l.dylib
  strip -x $APP/Contents/Frameworks/$l.dylib
  "${SIGN[@]}" $APP/Contents/Frameworks/$l.dylib
done
# the BSD dav1d AV1 decoder FFmpeg's libavcodec loads, a separate dylib too
cp -L $DAV1D/lib/libdav1d.7.dylib $APP/Contents/Frameworks/
strip -x $APP/Contents/Frameworks/libdav1d.7.dylib
"${SIGN[@]}" $APP/Contents/Frameworks/libdav1d.7.dylib
# the LGPL LAME MP3 encoder, a separate dylib for the same reason
cp -L $LAME/lib/libmp3lame.0.dylib $APP/Contents/Frameworks/
strip -x $APP/Contents/Frameworks/libmp3lame.0.dylib
"${SIGN[@]}" $APP/Contents/Frameworks/libmp3lame.0.dylib
# Sparkle (MIT), kept whole (symlinks and all: ditto) but never linked: Updater.swift opens it by hand when an update check is due.
# Signed inside out as Sparkle's documentation orders (the Downloader keeps its own entitlements), then the framework itself.
ditto $SPARKLE/Sparkle.framework $APP/Contents/Frameworks/Sparkle.framework
SF=$APP/Contents/Frameworks/Sparkle.framework/Versions/B
"${SIGN[@]}" $SF/XPCServices/Installer.xpc
"${SIGN[@]}" --preserve-metadata=entitlements $SF/XPCServices/Downloader.xpc
"${SIGN[@]}" $SF/Autoupdate
"${SIGN[@]}" $SF/Updater.app
"${SIGN[@]}" $APP/Contents/Frameworks/Sparkle.framework
# the license notice carries the exact FFmpeg build configuration (with local paths made relative)
# (the tree of the version build-ffmpeg.sh builds: an older extracted tree would add its own, stale line)
VER=$(sed -n 's/^VER=//p' Tools/build-ffmpeg.sh)
CONF=$(sed -n 's/^#define FFMPEG_CONFIGURATION "\(.*\)"$/\1/p' Vendor/src/ffmpeg-$VER/config.h | sed "s#$PWD/##g")
[[ -n $CONF ]] || { echo "no FFmpeg build configuration found" >&2; exit 1; }
CONF="$CONF" awk '{ gsub("@FFMPEG_CONFIGURATION@", ENVIRON["CONF"]); print }' Player/Licenses.txt > $APP/Contents/Resources/Licenses.txt
LAMEVER=$(sed -n 's/^VER=//p' Tools/build-lame.sh)
{ printf '\n------------------------------------------------------------------------------\nLAME: GNU Library General Public License version 2 (COPYING)\n------------------------------------------------------------------------------\n\n'; cat Vendor/src/lame-$LAMEVER/COPYING; } >> $APP/Contents/Resources/Licenses.txt
DAV1DVER=$(sed -n 's/^VER=//p' Tools/build-dav1d.sh)
{ printf '\n------------------------------------------------------------------------------\ndav1d: BSD 2-Clause licence (COPYING)\n------------------------------------------------------------------------------\n\n'; cat Vendor/src/dav1d-$DAV1DVER/COPYING; } >> $APP/Contents/Resources/Licenses.txt
{ printf '\n------------------------------------------------------------------------------\nSparkle: MIT licence (LICENSE, with the licences of the code it includes)\n------------------------------------------------------------------------------\n\n'; cat $SPARKLE/LICENSE; } >> $APP/Contents/Resources/Licenses.txt
{ printf '\n------------------------------------------------------------------------------\nFFWD: GNU General Public License version 3\n\n'; cat LICENSE; } >> $APP/Contents/Resources/Licenses.txt
cp "Extras/FFWD Recording.alfredworkflow" $APP/Contents/Resources/    # Settings › Add-ons installs it into Alfred
EXT=${FFWD_EXTENSION_DIR:-../FFWD-Browser-Extension}               # the browser extension's build (python3 build.py there), for Settings › Add-ons
if [[ -f $EXT/native/host.py ]]; then
  # Every build embeds the extension as its source stands now (owner, 2026-12-13: an old copy must never ship in a new version).
  # Chrome and the folders are remade from source each time; the Safari app is rebuilt when its files or signature are behind;
  # the Firefox .xpi can only be signed by Mozilla, so a build with one that is behind warns, and a release build stops.
  python3 $EXT/build.py
  ext_same() {   # $1 = a folder of built extension files, $2 = the folder made from source: same files, apart from the manifest's version
    diff -rq -x manifest.json -x META-INF -x .amo-upload-uuid -x .DS_Store -x _CodeSignature "$1" "$2" >/dev/null &&
      python3 -c 'import json,sys; a,b=[json.load(open(f+"/manifest.json")) for f in sys.argv[1:3]]; a.pop("version",0); b.pop("version",0); sys.exit(a!=b)' "$1" "$2"
  }
  SAFARI="$EXT/build/Safari-App/FFWD Extension.app"
  SAFARI_RES="$SAFARI/Contents/PlugIns/FFWD Extension Extension.appex/Contents/Resources"
  safari_ok() {
    [[ -d $SAFARI_RES ]] && ext_same "$SAFARI_RES" $EXT/build/Safari || return 1
    [[ -z $FFWD_SIGN_IDENTITY ]] || codesign -dvv "$SAFARI" 2>&1 | grep -qF "Authority=$FFWD_SIGN_IDENTITY"
  }
  if ! safari_ok; then
    echo "make-app: the Safari extension is behind its source (or signed differently): rebuilding it"
    TEAM=${${FFWD_SIGN_IDENTITY##*\(}%\)*}
    CODE_SIGN_IDENTITY=${FFWD_SIGN_IDENTITY:--} DEVELOPMENT_TEAM=${FFWD_SIGN_IDENTITY:+$TEAM} bash $EXT/native/build-safari.sh
    safari_ok || { echo "make-app: the rebuilt Safari extension still differs from its source" >&2; exit 1; }
  fi
  XPI=$EXT/build/FFWD-Firefox.xpi
  if [[ -f $XPI ]]; then
    XDIR=$(mktemp -d); unzip -q $XPI -d $XDIR
    if ! ext_same $XDIR $EXT/build/Firefox; then
      echo "make-app: build/FFWD-Firefox.xpi (signed by Mozilla) is behind the extension's source." >&2
      echo "          Sign build/Firefox.zip again (unlisted, with a version Mozilla has not seen) and save it as $XPI." >&2
      [[ -n $FFWD_SIGN_IDENTITY && -z $FFWD_ALLOW_OLD_XPI ]] && { echo "          A release build stops here (FFWD_ALLOW_OLD_XPI=1 builds anyway)." >&2; exit 1; }
    fi
    /usr/bin/trash $XDIR
  fi
  mkdir -p $APP/Contents/Resources/Extensions
  [[ -d "$EXT/build/Safari-App/FFWD Extension.app" ]] && ditto "$EXT/build/Safari-App/FFWD Extension.app" "$APP/Contents/Resources/Extensions/FFWD Extension.app"
  for f in FFWD-Firefox.xpi Firefox.zip Chrome; do [[ -e $EXT/build/$f ]] && cp -R "$EXT/build/$f" $APP/Contents/Resources/Extensions/; done
  [[ -f $EXT/LICENSE ]] && { printf '\n------------------------------------------------------------------------------\nFFWD browser extension (from Video Speed Controller): MIT licence\n------------------------------------------------------------------------------\n\n'; cat $EXT/LICENSE; } >> $APP/Contents/Resources/Licenses.txt
fi
[[ -f Player/AppIcon.icns ]] && cp Player/AppIcon.icns $APP/Contents/Resources/
cp -R Player/AddOnLogos $APP/Contents/Resources/     # Settings › Add-ons: logos of tools that come without an app
cp "Player/Festive/Docuria-festive-44.png" "Player/Festive/Docuria-festive-44@2x.png" $APP/Contents/Resources/   # Sale.swift
cp -R Player/Localization/*.lproj $APP/Contents/Resources/     # interface languages (Localizable.strings; see Tools/extract-strings.py)
LANGS=$(cd Player/Localization && for d in *.lproj; do printf '<string>%s</string>' "${d%.lproj}"; done)
cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>FFWD</string>
<key>CFBundleDisplayName</key><string>FFWD</string>
<key>CFBundleIdentifier</key><string>com.amplifyinteractions.ffwd</string>
<key>CFBundleExecutable</key><string>FFWD</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.6.10</string>
<key>CFBundleVersion</key><string>60</string>
<key>NSHumanReadableCopyright</key><string>© AmplifyInteractions.com</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>NSHighResolutionCapable</key><true/>
<key>SUFeedURL</key><string>$SU_FEED_URL</string>
<key>SUPublicEDKey</key><string>$SU_PUBLIC_ED_KEY</string>
<key>SUEnableAutomaticChecks</key><true/>
<key>FFWDOpenSubtitlesKey</key><string>$OS_KEY</string>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>CFBundleLocalizations</key><array>$LANGS</array>
<key>NSLocalNetworkUsageDescription</key><string>FFWD looks for your TV on your own network, and sends MKV video to it, when you use AirPlay.</string>
<key>NSBonjourServices</key><array><string>_airplay._tcp</string></array>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsForMedia</key><true/></dict>
<key>NSAudioCaptureUsageDescription</key><string>FFWD records the sound of the app you choose when you start an audio recording.</string>
<key>NSMicrophoneUsageDescription</key><string>FFWD records sound from the microphone when you start an audio recording.</string>
<key>CFBundleURLTypes</key><array><dict>
  <key>CFBundleURLName</key><string>com.amplifyinteractions.ffwd</string>
  <key>CFBundleURLSchemes</key><array><string>ffwd</string><string>flick</string></array>
</dict></array>
<key>CFBundleDocumentTypes</key><array><dict>
  <key>CFBundleTypeName</key><string>Video</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array><string>public.movie</string><string>public.video</string><string>org.matroska.mkv</string><string>org.webmproject.webm</string><string>com.microsoft.advanced-systems-format</string><string>com.microsoft.windows-media-wmv</string><string>app.flick.divx</string><string>app.flick.vob</string><string>app.flick.mpeg-video</string><string>app.flick.transport-stream</string><string>org.xiph.ogv</string><string>com.adobe.flash.video</string><string>com.real.realmedia</string><string>org.smpte.mxf</string><string>app.flick.nut</string><string>app.flick.ivf</string><string>app.flick.y4m</string><string>app.flick.wtv</string><string>app.flick.h264</string><string>app.flick.hevc</string><string>app.flick.mjpeg</string></array>
</dict><dict>
  <key>CFBundleTypeName</key><string>Audio</string>
  <key>CFBundleTypeRole</key><string>Viewer</string>
  <key>LSHandlerRank</key><string>Alternate</string>
  <key>LSItemContentTypes</key><array><string>public.audio</string><string>org.matroska.mka</string><string>com.microsoft.windows-media-wma</string><string>org.xiph.ogg-audio</string><string>org.xiph.opus</string><string>org.xiph.flac</string><string>com.real.realaudio</string><string>app.flick.ape</string><string>app.flick.wavpack</string><string>app.flick.tta</string><string>app.flick.musepack</string><string>app.flick.tak</string><string>app.flick.dts</string><string>app.flick.truehd</string><string>app.flick.dsf</string><string>app.flick.wave64</string><string>app.flick.voc</string><string>app.flick.shorten</string><string>app.flick.xwma</string></array>
</dict></array>
<!-- formats macOS has no type for (another player may declare them too; either way they open here) -->
<key>UTImportedTypeDeclarations</key><array>
  <dict><key>UTTypeIdentifier</key><string>org.matroska.mkv</string><key>UTTypeDescription</key><string>Matroska video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>mkv</string><string>mk3d</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>org.matroska.mka</string><key>UTTypeDescription</key><string>Matroska audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>mka</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>org.webmproject.webm</string><key>UTTypeDescription</key><string>WebM video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>webm</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>com.microsoft.advanced-systems-format</string><key>UTTypeDescription</key><string>Windows Media file</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>asf</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>com.microsoft.windows-media-wmv</string><key>UTTypeDescription</key><string>Windows Media video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>wmv</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>com.microsoft.windows-media-wma</string><key>UTTypeDescription</key><string>Windows Media audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>wma</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.divx</string><key>UTTypeDescription</key><string>DivX video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>divx</string><string>xvid</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.vob</string><key>UTTypeDescription</key><string>DVD video object</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>vob</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.mpeg-video</string><key>UTTypeDescription</key><string>MPEG video stream</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>m1v</string><string>mpv</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.transport-stream</string><key>UTTypeDescription</key><string>MPEG transport stream</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>m2t</string><string>tp</string><string>trp</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>org.xiph.ogv</string><key>UTTypeDescription</key><string>Ogg video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>ogv</string><string>ogm</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>org.xiph.ogg-audio</string><key>UTTypeDescription</key><string>Ogg audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>ogg</string><string>oga</string><string>spx</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>org.xiph.opus</string><key>UTTypeDescription</key><string>Opus audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>opus</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>org.xiph.flac</string><key>UTTypeDescription</key><string>FLAC audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>flac</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>com.adobe.flash.video</string><key>UTTypeDescription</key><string>Flash video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>flv</string><string>f4v</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>com.real.realmedia</string><key>UTTypeDescription</key><string>RealMedia</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>rm</string><string>rmvb</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>com.real.realaudio</string><key>UTTypeDescription</key><string>RealAudio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>ra</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>org.smpte.mxf</string><key>UTTypeDescription</key><string>MXF video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>mxf</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.nut</string><key>UTTypeDescription</key><string>NUT video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>nut</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.ivf</string><key>UTTypeDescription</key><string>IVF video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>ivf</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.y4m</string><key>UTTypeDescription</key><string>YUV4MPEG video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>y4m</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.wtv</string><key>UTTypeDescription</key><string>Windows recorded TV</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>wtv</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.h264</string><key>UTTypeDescription</key><string>H.264 video stream</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>h264</string><string>264</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.hevc</string><key>UTTypeDescription</key><string>HEVC video stream</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>h265</string><string>265</string><string>hevc</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.mjpeg</string><key>UTTypeDescription</key><string>Motion JPEG video</string>
    <key>UTTypeConformsTo</key><array><string>public.movie</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>mjpg</string><string>mjpeg</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.ape</string><key>UTTypeDescription</key><string>Monkey's Audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>ape</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.wavpack</string><key>UTTypeDescription</key><string>WavPack audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>wv</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.tta</string><key>UTTypeDescription</key><string>True Audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>tta</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.musepack</string><key>UTTypeDescription</key><string>Musepack audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>mpc</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.tak</string><key>UTTypeDescription</key><string>TAK audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>tak</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.dts</string><key>UTTypeDescription</key><string>DTS audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>dts</string><string>dtshd</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.truehd</string><key>UTTypeDescription</key><string>Dolby TrueHD audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>thd</string><string>mlp</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.dsf</string><key>UTTypeDescription</key><string>DSD audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>dsf</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.wave64</string><key>UTTypeDescription</key><string>Wave64 audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>w64</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.voc</string><key>UTTypeDescription</key><string>Creative Voice audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>voc</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.shorten</string><key>UTTypeDescription</key><string>Shorten audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>shn</string></array></dict></dict>
  <dict><key>UTTypeIdentifier</key><string>app.flick.xwma</string><key>UTTypeDescription</key><string>XWMA audio</string>
    <key>UTTypeConformsTo</key><array><string>public.audio</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>xwma</string></array></dict></dict>
</array>
</dict></plist>
PLIST
VER=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' $APP/Contents/Info.plist)
BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' $APP/Contents/Info.plist)
cat > $KIT/Versions/A/Resources/Info.plist <<KPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.amplifyinteractions.ffwd.kit</string><key>CFBundleName</key><string>FFWDKit</string>
<key>CFBundleExecutable</key><string>FFWDKit</string><key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>$VER</string><key>CFBundleVersion</key><string>$BUILD</string>
</dict></plist>
KPLIST
# the Quick Look types: every type the app opens (the two LSItemContentTypes arrays above)
QLTYPES=$(grep -o '<key>LSItemContentTypes</key><array>.*</array>' $APP/Contents/Info.plist | sed 's/<key>LSItemContentTypes<\/key><array>//; s/<\/array>//' | tr -d '\n')
# Quick Look matches the file's exact type, not what it conforms to: AVI (public.avi) and the rest are named one by one
# (owner 2026-12-20: AVI showed nothing). MP4/MOV/M4V stay with macOS's own previewer, which wins for its types.
QLTYPES="$QLTYPES<string>public.avi</string><string>public.mpeg</string><string>public.mpeg-2-video</string><string>public.mpeg-2-transport-stream</string><string>public.mpeg-4</string><string>com.apple.quicktime-movie</string><string>com.apple.m4v-video</string><string>public.3gpp</string><string>public.3gpp2</string><string>public.dv-movie</string><string>org.videolan.vob</string><string>org.videolan.avi</string><string>org.videolan.flv</string><string>org.videolan.ts</string><string>org.videolan.m2ts</string><string>org.videolan.mkv</string><string>org.videolan.webm</string><string>org.videolan.wmv</string><string>org.videolan.rm</string><string>org.videolan.ogg</string><string>public.mp3</string><string>public.mpeg-4-audio</string><string>com.apple.m4a-audio</string><string>public.aiff-audio</string><string>public.aifc-audio</string><string>com.microsoft.waveform-audio</string><string>public.ac3-audio</string><string>public.enhanced-ac3-audio</string>"
# ...and what other players declare for the same extensions (IINA, VLC: a file takes their type when they are installed), and
# every type this Mac declares for each extension FFWD plays (Playlist.extraExtensions and the common ones)
QLTYPES="$QLTYPES$(for t in com.real.realaudio io.iina.3gpp io.iina.3gpp2 io.iina.aac io.iina.ac3 io.iina.aiff io.iina.ape io.iina.asf io.iina.avi io.iina.divx io.iina.dsf io.iina.dv io.iina.flac io.iina.flash io.iina.mka io.iina.mkv io.iina.mpeg-audio io.iina.mpeg-stream io.iina.mpeg-video io.iina.mpeg3-audio io.iina.mpeg4-audio io.iina.mpeg4-video io.iina.ogg-audio io.iina.ogg-video io.iina.opus io.iina.quicktime io.iina.realmedia io.iina.vob io.iina.wav io.iina.webm io.iina.wma io.iina.wmv io.iina.wtv io.iina.wv org.videolan.amr org.videolan.ape org.videolan.divx org.videolan.dts org.videolan.mlp org.videolan.mpc org.videolan.mpeg-stream org.videolan.mxf org.videolan.ogg-audio org.videolan.spx org.videolan.tta org.videolan.voc org.videolan.webm org.videolan.wtv org.videolan.wv org.xiph.ogg-video; do printf '<string>%s</string>' $t; done)"
QLEXTS="$(sed -n '/static let extraExtensions/,/]/p' Player/Playlist.swift | grep -oE '"[a-z0-9]+"' | tr -d '"') mp4 m4v mov 3gp mp3 m4a wav aiff aif caf"
QLTYPES="$QLTYPES$(swift -e 'import UniformTypeIdentifiers; for e in CommandLine.arguments.dropFirst() { for t in UTType.types(tag: e, tagClass: .filenameExtension, conformingTo: nil) where !t.identifier.hasPrefix("dyn.") { print("<string>\(t.identifier)</string>", terminator: "") } }' $QLEXTS 2>/dev/null)"
QLTYPES=$(echo "$QLTYPES" | grep -oE '<string>[^<]*</string>' | sort -u | tr -d '\n')
cat > $QLX/Contents/Info.plist <<QPLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.amplifyinteractions.ffwd.preview</string><key>CFBundleName</key><string>FFWD Preview</string>
<key>CFBundleDisplayName</key><string>FFWD</string><key>CFBundleExecutable</key><string>FFWDPreview</string>
<key>CFBundlePackageType</key><string>XPC!</string><key>CFBundleShortVersionString</key><string>$VER</string><key>CFBundleVersion</key><string>$BUILD</string>
<key>LSMinimumSystemVersion</key><string>14.2</string>
<key>NSExtension</key><dict>
  <key>NSExtensionPointIdentifier</key><string>com.apple.quicklook.preview</string>
  <key>NSExtensionPrincipalClass</key><string>FFWDPreview.PreviewController</string>
  <key>NSExtensionAttributes</key><dict><key>QLIsDataBasedPreview</key><false/><key>QLSupportsSearchableItems</key><false/>
    <key>QLSupportedContentTypes</key><array>$QLTYPES</array></dict>
</dict>
</dict></plist>
QPLIST
"${SIGN[@]}" $KIT
"${SIGN[@]}" $APP/Contents/MacOS/ffwd-bridge
"${SIGN[@]}" --entitlements Tools/FFWDPreview.entitlements $QLX
"${SIGN[@]}" --entitlements Tools/FFWD.entitlements $APP
codesign --verify --strict $APP
echo built $APP
