# Security

## Reporting a vulnerability

Please report security problems privately through GitHub: the **Security** tab › **Report a vulnerability** (private vulnerability reporting). Don't open a public issue for one. Flick reads files you open and parses untrusted media (MP4/MOV, Matroska, and the formats FFmpeg decodes), so a crash or memory error triggered by a crafted file is in scope.

## What Flick can reach

- **Network.** Nothing connects unless you ask, apart from the update check. Every outgoing connection:
  - **The update check** (see Updates below), about once a day unless you turn it off.
  - **File › Open URL… (⌘U).** Flick fetches the http or https address you type, including HLS streams, through macOS's own player.
  - **Web pages such as YouTube links, only if you have installed yt-dlp yourself.** Flick gives the address to your yt-dlp, which contacts the website to find the video; Flick then plays the stream it returns. Flick asks once before the first time. yt-dlp is not bundled (`Player/YTDLP.swift`).
  - Online subtitle search is switched off in released builds (`OpenSubtitles.enabled` is `false`), so it makes no connection.
- **Microphone.** Used only while you record with File › New Audio Recording and the microphone is a source. macOS asks for Microphone permission the first time.
- **Sound from the Mac.** Captured only while a recording's Source is System Audio. macOS asks for Screen & System Audio Recording permission first. The capture goes through ScreenCaptureKit, which insists on a picture too: Flick asks for a 2×2-pixel picture once a second and throws it away.
- **Sound from one app.** Captured only while a recording's Source is that app. macOS asks for permission to record system audio first (`NSAudioCaptureUsageDescription`). Flick uses a Core Audio process tap on that app alone; where a tap can't be made it falls back to ScreenCaptureKit filtered to that app, with the same discarded 2×2-pixel picture.
- **Files you open.** Flick reads the videos, folders and subtitle files you open or drop on it, and subtitle files beside a video. It writes only what you save: recordings, screenshots (Pictures/Flick) and its own settings.
- **No camera, no Accessibility permission.** Flick asks for neither.
- **Not sandboxed.** Flick is a direct download, not an App Store app. It has two entitlements (`Tools/Flick.entitlements`):
  - `com.apple.security.device.audio-input`: the microphone, for recording.
  - `com.apple.security.cs.disable-library-validation`: the only hardened-runtime exception. The FFmpeg and LAME libraries ship as separate files so you can replace them with your own build (LGPL), and a replacement carries another signature.

## How a release is signed and checked

- **Apple has checked it for malware, so it opens without a warning, even offline.** Releases are built from this repository by `make-app.sh`, signed with an Apple Developer ID certificate with the hardened runtime, notarized by Apple and stapled.
- **Each release has one file, the disk image, and you can check it.** The release page lists its SHA-256; compare with `shasum -a 256 Flick-<version>.dmg`.
- **The bundled libraries are unmodified upstream code.** FFmpeg and LAME (the MP3 encoder) are built by `Tools/build-ffmpeg.sh` and `Tools/build-lame.sh`; both downloads are checked against a pinned SHA-256. Their source is in the [Third-party source](https://github.com/Mstormer/Flick/releases/tag/third-party-source) release.

## Updates

- **Flick checks for a new version about once a day, and never while a video plays or a recording runs.** The first check comes 45 seconds or more after launch. It uses [Sparkle](https://sparkle-project.org) 2 (MIT) and reads one file, `https://raw.githubusercontent.com/Mstormer/Flick/main/appcast.xml`. It sends nothing but what any web request carries and Sparkle's anonymous app-version header.
- **You can turn the automatic check off, and nothing is installed without asking.** The switch is in Settings › General; Flick › Check for Updates… still checks on request.
- **An update is only installed if it is signed by the same owner.** Each update is a notarized disk image from this repository's GitHub releases. Sparkle checks its EdDSA signature against the public key built into the app (`SUPublicEDKey`) before it unpacks anything, and Apple's code signature after. The private key stays in the owner's keychain.
- **The updater loads only when a check is due, and installs nothing in the background.** Sparkle is not linked into the app (`Player/Updater.swift`). Its helper tools (Autoupdate, Updater.app and two XPC services) sit in `Contents/Frameworks/Sparkle.framework` and are signed with the app's Developer ID. No background agent or daemon is installed.
- **A Homebrew install is updated by Flick itself, not by `brew upgrade`.** The cask (`brew install --cask mstormer/tap/flick-player`) is marked `auto_updates true`, so a plain `brew upgrade` skips it; `brew upgrade --greedy` includes it.

## Building a signed copy yourself

```bash
FLICK_SIGN_IDENTITY="Developer ID Application: …" ./make-app.sh
FLICK_SIGN_IDENTITY="Developer ID Application: …" FLICK_NOTARY_PROFILE=<profile> Tools/notarize.sh
```

`./make-app.sh` alone makes an ad-hoc signed build that runs on your own Mac only.
