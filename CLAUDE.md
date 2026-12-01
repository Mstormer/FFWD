# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Flick is a macOS 14+ (Apple silicon) video player in Swift and AppKit (no SwiftUI, no Xcode project, no package manager). README.md is the feature list and must stay true to the code.

## Commands

```bash
./make-app.sh                       # builds build/Flick.app (runs Tools/build-ffmpeg.sh first if Vendor/ffmpeg is missing)
```

Type-check without building (fast, writes nothing):

```bash
swiftc -typecheck -swift-version 5 -target arm64-apple-macos14 Player/*.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include
```

There is no unit-test target. Tests are small command-line harnesses in `Bench/<name>/main.swift`, each compiled together with all of `Player/*.swift` except `Player/main.swift`. Build one (replace `opentest` with `colortest`; both need `Bench/Park.swift`):

```bash
swiftc -O -swift-version 5 -target arm64-apple-macos14 -o Bench/opentest/opentest $(print -l Player/*.swift | grep -v /main.swift) Bench/Park.swift Bench/opentest/main.swift -I Player/CFFmpeg -Xcc -IVendor/ffmpeg/include -L Vendor/ffmpeg/lib -Xlinker -rpath -Xlinker $PWD/Vendor/ffmpeg/lib
```

- `Bench/make-formats.sh` generates the test clips in `Media/formats` (FFmpeg-only formats, sound-only files, and `broken-*` truncated/corrupt/garbage files). `Bench/make-fftest.sh` and `Bench/make-media.sh` make the other corpora. `Media/`, `Results/`, `Vendor/` and `build/` are not in git.
- `Bench/opentest/opentest file…` opens each file as the app would and checks that the clock and the picture move, before and after a seek; one file is a single test. A `broken-*` file that reports "can't open" counts as a pass. Exits 1 on any failure. Two sample files are known failures, not regressions: `Test_1440x576_WVC1_6Mbps.wmv` and `VC1_interlaced_1080i60_with_artifacts_crashes.mkv`.
- `Bench/colortest/colortest Media/color/*` compares a grey ramp with mpv's values (expected: FFmpeg path max diff 1, native path mean 1).
- `Bench/shortcuttest/shortcuttest Media/formats/whole.mp4 Media/color/ramp709.mp4 [out-dir]` checks the shortcut table, the menus built from it, the saved-table migrations and the subtitle drop/rescan behaviour (first clip: 12 s or longer; second: no subtitle tracks). It writes its own defaults domain: run `defaults delete shortcuttest` before each run, or a rebound key from the last run fails the next. All checks must pass in one run.
- `Bench/perftest/perftest play file [seconds]` prints the CPU the process and its main thread use while a file plays; `perftest ui` times the menu bar, Settings and Help. Measure before and after any performance change; readings move by a third between runs on a busy machine, so compare several. Baseline 2026-11-30: playback 3–5 % of a core (FFmpeg MPEG-2 5–8 %), main thread 0.2 %; a Settings edit 17 ms.
- `Bench/suite.sh` is the seek/memory benchmark against other players. It drives the real keyboard and mouse, so run it only when asked.

Diagnostics: `FLICK_TRACE=/path/to/log` (or the `trace` user default) turns on `Trace.log`; `FLICK_NO_ENGINE=1` disables the scrub engine.

## Rules for test harnesses

- A harness that opens a window must keep it off the screen the mouse is on and never take focus: use `Bench/Park.swift` (`adopt`, `park`, `spin`, `capture`). The window is borderless, transparent except during a capture, with only a 2×2-pt corner on another screen. ScreenCaptureKit cannot capture a window that is fully off screen. The older harnesses (`captest`, `uitest`, `settingstest`) do not park their windows.
- Set `PlayerView.startMuted = true` so nothing is heard.
- `Bench/Park.swift` holds declarations only: globals outside `main.swift` initialise lazily, so each tool's process setup (activation policy, `beginActivity`) stays in its own `main.swift`.

## Architecture

All app code is in `Player/`. A file is played by one of four backends behind the `Playback` protocol (`Playback.swift`); `PlayerView.load` in `App.swift` picks one, in this order:

1. **AVFoundation can open it** (and it is not an MPEG program/transport stream with video): `NativePlayback` if `MediaIndex` can be built and VideoToolbox decodes it, else `AVPlayerPlayback` (HDR, rotation, several audio tracks, embedded captions, sound-only files).
2. **Matroska/WebM**: the built-in EBML parser (`MKV.swift`) feeds the same `NativePlayback`.
3. **`FFPlayback`** (`FFmpeg.swift`): software video through the bundled FFmpeg (AVI, VOB, TS, FLV, WMV, VC-1…).
4. **`FFAudioPlayback`**: sound only, when FFmpeg finds no video it can decode.
5. Otherwise `openFailed` is set and the window says it can't open the file.

Things that span files:

- **Every file gets a new `PlayerView`.** `load` runs once per view, in a main-actor `Task` with many `await`s; `teardown()` sets `tornDown`, and anything that resumes after an `await` must check it before starting playback. `adopt(_:)` is the one place a backend is installed.
- **`MediaIndex` (`Engine.swift`)** is the sample table over an mmap of the file. It hands byte ranges straight to VideoToolbox, so it is only valid where a sample is one contiguous frame: MP4/MOV/3GP (`readsSamplesDirectly`) and Matroska. Samples past the end of a truncated file are trimmed.
- **Two decoders share one video.** `NativePlayback` plays; `ScrubEngine` (`Engine.swift`) decodes exact frames for seeking, stepping and previews onto a separate scrub layer. `PlayerView` hands the screen between them (`target`, `settle`, `pendingTrim`), and the backend's pending seeks are cancelled first because both use the hardware decoder.
- **Clock and sound.** Native and FFmpeg backends show pictures on an `AVSampleBufferDisplayLayer` driven by an `AVSampleBufferRenderSynchronizer`; audio goes through `SyncedAudio` (`AudioOut.swift`) from an `AudioSource` (`MKVAudio`, `FFAudio`, …). Each backend has its own serial queue; state crossing between it and main goes through `Locked` or a generation counter (`gen`, `wanted`).
- **Damaged files.** `FFDemux` skips read errors and checks that a seek landed on a keyframe near its target. `FFDecoder` skips decode errors and gives up only after a long run of them. After 3 hardware decode errors in a row, `NativePlayback.onDamaged` makes `PlayerView.decodeDamaged` switch to `FFPlayback` at the same moment.
- **Colour (`DisplayTone` in `Codecs.swift`).** macOS renders BT.709-tagged SDR lighter than mpv/IINA. FFmpeg-decoded pixel buffers are tagged with the sRGB transfer; VideoToolbox format descriptions get gamma 2.2 (each path ignores the other tag). PQ and HLG are left alone. AVPlayer's pictures cannot be retagged, which is why MPEG-PS/TS video is sent to FFmpeg.
- **Untrusted input.** `MKV.swift` and the FFmpeg wrappers parse hostile files: every size, count, timestamp and time base from a file must be bounds-checked or clamped before arithmetic or `Int32(...)` conversions, which trap.

## FFmpeg

`Tools/build-ffmpeg.sh` builds FFmpeg 9.0.2 from the unmodified tarball into `Vendor/ffmpeg`, LGPL only (no `--enable-gpl`, `--enable-version3` or `--enable-nonfree`), limited to an explicit list of demuxers and decoders. Swift calls the C API directly through the `CFFmpeg` module (`Player/CFFmpeg/shim.h`, `module.modulemap`). `make-app.sh` bundles five dylibs separately in `Contents/Frameworks` so users can replace them.

Adding a format touches several places that must agree: the `--enable-demuxer`/`--enable-decoder` lists in `Tools/build-ffmpeg.sh`, `Playlist.extraExtensions`, the document types and imported UTIs in the Info.plist inside `make-app.sh`, and the lists in `README.md`, `Player/Licenses.txt` and the Help text in `Menus.swift`. A new library also needs `shim.h`, `module.modulemap` and the dylib loop in `make-app.sh`.

## Conventions

- Only public, non-deprecated Apple APIs.
- The code is deliberately dense: long lines, short names, and comments that say why in plain words. Keep that style; don't reformat.
- Every command must be reachable from the menu bar (`Menus.swift`). Every key except the system items (Settings, Hide, Quit, Minimize, ⌘?) is a row of the shortcut table in `Settings.swift` (`Shortcuts.defaults`): the menu is built from the table, `PlayerView.keyDown` matches against it, and Flick Help lists the menu. Adding a command means a `ShortcutAction` case, a default row, a menu title in `Shortcuts.title`, its place in `MainMenu.build` and its case in `PlayerView.perform`. Never add a hard-coded key. A command whose row the user removed keeps a keyless menu item (`MainMenu.entries`). Settings reuses its row views (`ShortcutRow.show`): on macOS 26 and later the first layout of a new control costs milliseconds, so never rebuild a list of controls per edit. Raw values of `ShortcutAction` must never change (saved tables decode by name). `Bench/shortcuttest` checks all of this.
- The version and build number are in the Info.plist inside `make-app.sh`.
- Bundle identifier: `com.amplifyinteractions.flick` (owner, 2026-11-25: every app is `com.amplifyinteractions.<appname>`; Flick was `app.flick.player` until 0.2.9, and `Player/main.swift` migrates the old defaults once).
- Releases: `FLICK_SIGN_IDENTITY=… ./make-app.sh`, then `FLICK_SIGN_IDENTITY=… FLICK_NOTARY_PROFILE=flick-notary Tools/notarize.sh` (Developer ID, hardened runtime, notarized and stapled; see SECURITY.md). The owner makes all certificates, keys and passwords.
- Commit messages are past tense ("Added X"), and commits are made only when asked.

## Release and distribution state (handoff, 2026-11-30)

- **Latest release: 0.2.11** (2026-11-30). Settings has General and Shortcuts pages; General sets and restores Flick as the default app per group of file types (`Player/GeneralSettings.swift`; whether macOS asks for confirmation per type is unverified); a subtitle file dropped on the video turns on at once; C and the captions button look in the video's folder and its `Subs` folder again. It also carries the fixes from a review of 0.2.10: commands vanished from the menu when their row was removed, every Settings edit rebuilt all rows (0.5–1 s), subtitle-scan races, a stale restore record for default apps, ⌫ not assignable, and the saved-table migration skipping formerly built-in keys (fixed for tables not migrated yet; tables already at version 2 are left alone). Earlier: 0.2.10 made every command a row of the shortcut table; 0.2.9 changed the bundle ID to `com.amplifyinteractions.flick`; 0.2.8 and older carry the old ID `app.flick.player`.
- **Not verified with real keys or clicks in 0.2.11:** recording keys in the reused Settings rows, the ⌫ rule, a real default-app change, and ⌘? (on a hidden menu item; off screen it answers until a plain ? has gone through the menu bar, after which AppKit has cleared its key).
- **Release steps** (owner approved the whole chain on 2026-11-30): check `df`; bump the version and build in `make-app.sh`; `FLICK_SIGN_IDENTITY="Developer ID Application: Amplify Interactions LLC (778HVWJ6G4)" ./make-app.sh`; then the same variable plus `FLICK_NOTARY_PROFILE=flick-notary Tools/notarize.sh` (identity and profile live in the owner's login keychain; other apps use `Amplify-notary`). Output in `build/` (not in git): `Flick-x.y.z.dmg`, `.zip` (holds the dmg), `.zip.sha256`. Then `gh release create vX -R Mstormer/Flick` attaching the dmg, zip, `.sha256`, `Vendor/src/ffmpeg-9.0.2.tar.xz` and its `.asc`, and update the Homebrew cask (below). Commits: author Mstormer noreply, past tense, no co-author trailer.
- **Homebrew:** the cask lives in the public tap `Mstormer/homebrew-tap` (shared with Docuria, which another chat pushes to: `git pull --rebase` first). File `Casks/flick-player.rb`, install `brew install --cask mstormer/tap/flick-player`. It must be named `flick-player`: the official `homebrew/cask` already has a different app called `flick`. Per release set `version` and `sha256` (of the **dmg**, `shasum -a 256 build/Flick-x.y.z.dmg`). `brew install --cask` by full name trusts that cask on its own. The official repo needs 225 stars, 90 forks or 90 watchers for a self-submission (Flick has about 1 star).
- **Security posture (see SECURITY.md):** hardened runtime with one entitlement, `disable-library-validation`, kept so users can replace the FFmpeg dylibs (LGPL). Not sandboxed. Both show orange in Apple's safety checks and Gatekeeper accepts either way. Options discussed, not chosen: drop the entitlement (one line, then test the FFmpeg backends), or a sandbox with a read-only absolute-path exception for `/`, no network entitlement and a settings migration into the container. Test all four backends, sidecar subtitles, playlists and volume past 100% before releasing either. Turn on GitHub Private vulnerability reporting for the repo.
- **Known failure, not from this work:** `Bench/opentest/opentest Media/formats/broken-corrupt.mkv` fails (one picture change while playing); the 0.2.9 build fails it too. The README's claim about damaged files does not hold for that clip.
- **Known limit:** files that take the AVPlayer path (embedded captions, HDR, rotation, several audio tracks) still hitch briefly on a speed change; fixing that means routing their audio through the engine.
- **Never press ↑ in a test with the player volume at 100%:** it raises the Mac's own volume (`Bench/shortcuttest` sets 50% first).
