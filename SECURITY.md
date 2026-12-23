# Security

## Reporting a vulnerability

Please report security problems privately through GitHub: the **Security** tab › **Report a vulnerability** (private vulnerability reporting). Don't open a public issue for one. FFWD reads files you open and parses untrusted media (MP4/MOV, Matroska, and the formats FFmpeg decodes), so a crash or memory error triggered by a crafted file is in scope.

## What FFWD can reach

- **Network.** Nothing connects unless you ask, apart from the update check, and nothing can connect to FFWD except during AirPlay of a file FFWD has to send itself (below). Every outgoing connection:
  - **The update check** (see Updates below), about once a day unless you turn it off.
  - **File › Open URL… (⌘U).** FFWD fetches the http or https address you type, including HLS streams, through macOS's own player.
  - **Vimeo links.** FFWD asks Vimeo's embeddable player page (player.vimeo.com) for the public video's stream, without a login or cookies (`Player/Vimeo.swift`).
  - **Web pages such as YouTube links, only if you have installed yt-dlp yourself.** FFWD gives the address to your yt-dlp, which contacts the website to find the video; FFWD then plays the stream it returns. FFWD asks once before the first time. yt-dlp is not bundled (`Player/YTDLP.swift`).
  - **File › Search Online Subtitles… (⇧⌘D).** Only when you open it (it turns the Library panel to its Subtitles page and searches at once for the video in front, and again for each next video while the page shows), press Search, or download a subtitle, FFWD contacts `api.opensubtitles.com` with FFWD's own API key (built into the app; it identifies FFWD, not you). A search sends the words in the search field, the language and the video's OpenSubtitles hash (its size and a sum over its first and last 64 KB), never the video. A download sends the subtitle's id, then fetches the file from the https address OpenSubtitles returns. No account is used and nothing is kept in your Keychain (`Player/OpenSubtitles.swift`).
- **Incoming connections: AirPlay.** What macOS can send by itself (sound files, and MP4, MOV and M4V with H.264, HEVC or MPEG-4) goes to the TV through macOS alone. When you send any other video file with AirPlay (MKV, TS, AVI, or one FFWD converts), FFWD starts a small web server on this Mac's Ethernet or Wi-Fi address so the TV can fetch the video (`Player/AirPlayServer.swift`). Every address starts with a random 128-bit token, it answers only GET and HEAD, and it serves only the stream made from that file and its text subtitles. It closes when the player lets go of that stream; if you open AirPlay and never pick a screen, it can stay up until the view closes. It is plain HTTP, not encrypted, so someone able to watch your network's traffic could read the token and the video. macOS may ask you to let FFWD access your local network.
- **Microphone.** Used only while you record with File › New Audio Recording and the microphone is a source. macOS asks for Microphone permission the first time.
- **Sound from the Mac.** Captured only while a recording's Source is System Audio. macOS asks for Screen & System Audio Recording permission first. The capture goes through ScreenCaptureKit, which insists on a picture too: FFWD asks for a 2×2-pixel picture once a second and throws it away.
- **Sound from one app.** Captured only while a recording's Source is that app. macOS asks for permission to record system audio first (`NSAudioCaptureUsageDescription`). FFWD uses a Core Audio process tap on that app alone; where a tap can't be made it falls back to ScreenCaptureKit filtered to that app, with the same discarded 2×2-pixel picture.
- **Files you open.** FFWD reads the videos, folders and subtitle files you open or drop on it, and subtitle files beside a video. It writes only what you save: recordings, screenshots (Pictures/FFWD) and its own settings.
- **No camera, no Accessibility permission.** FFWD asks for neither.
- **Not sandboxed.** FFWD is a direct download, not an App Store app. It has two entitlements (`Tools/FFWD.entitlements`):
  - `com.apple.security.device.audio-input`: the microphone, for recording.
  - `com.apple.security.cs.disable-library-validation`: the only hardened-runtime exception. The FFmpeg and LAME libraries ship as separate files so you can replace them with your own build (LGPL), and a replacement carries another signature.

## How a release is signed and checked

- **Apple has checked it for malware, so it opens without a warning, even offline.** Releases are built from this repository by `make-app.sh`, signed with an Apple Developer ID certificate with the hardened runtime, notarized by Apple and stapled.
- **Each release has one file, the disk image, and you can check it.** The release page lists its SHA-256; compare with `shasum -a 256 FFWD-<version>.dmg`.
- **The bundled libraries are unmodified upstream code.** FFmpeg and LAME (the MP3 encoder) are built by `Tools/build-ffmpeg.sh` and `Tools/build-lame.sh`; both downloads are checked against a pinned SHA-256. Their source is in the [Third-party source](https://github.com/Mstormer/FFWD/releases/tag/third-party-source) release.

## Updates

- **FFWD checks for a new version about once a day, and never while a video plays or a recording runs.** The first check comes 45 seconds or more after launch. It uses [Sparkle](https://sparkle-project.org) 2 (MIT) and reads one file, `https://raw.githubusercontent.com/Mstormer/FFWD/main/appcast.xml`. It sends nothing but what any web request carries and Sparkle's anonymous app-version header.
- **You can turn the automatic check off, and nothing is installed without asking.** The switch is in Settings › General; FFWD › Check for Updates… still checks on request.
- **An update is only installed if it is signed by the same owner.** Each update is a notarized disk image from this repository's GitHub releases. Sparkle checks its EdDSA signature against the public key built into the app (`SUPublicEDKey`) before it unpacks anything, and Apple's code signature after. The private key stays in the owner's keychain.
- **The updater loads only when a check is due, and installs nothing in the background.** Sparkle is not linked into the app (`Player/Updater.swift`). Its helper tools (Autoupdate, Updater.app and two XPC services) sit in `Contents/Frameworks/Sparkle.framework` and are signed with the app's Developer ID. No background agent or daemon is installed.
- **A Homebrew install is updated by FFWD itself, not by `brew upgrade`.** The cask (`brew install --cask mstormer/tap/ffwd`) is marked `auto_updates true`, so a plain `brew upgrade` skips it; `brew upgrade --greedy` includes it.

## Building a signed copy yourself

```bash
FFWD_SIGN_IDENTITY="Developer ID Application: …" ./make-app.sh
FFWD_SIGN_IDENTITY="Developer ID Application: …" FFWD_NOTARY_PROFILE=<profile> Tools/notarize.sh
```

`./make-app.sh` alone makes an ad-hoc signed build that runs on your own Mac only.
