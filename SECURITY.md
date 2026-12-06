# Security

## Reporting a vulnerability

Please report security problems privately through GitHub: the **Security** tab › **Report a vulnerability**
(private vulnerability reporting). Don't open a public issue for one. Flick reads files you open and parses
untrusted media (MP4/MOV, Matroska, and the formats FFmpeg decodes), so a crash or memory error triggered by a crafted
file is in scope.

## What a release is

- Releases are built from this repository by `make-app.sh`, signed with an Apple **Developer ID** certificate with the
  **hardened runtime**, **notarized** by Apple and **stapled**, so Gatekeeper opens them without a warning, offline.
- Each release has one file, the disk image. The release page lists its **SHA-256**; check it with
  `shasum -a 256 Flick-<version>.dmg`. The source of the bundled FFmpeg and LAME libraries is in the
  [Third-party source](https://github.com/Mstormer/Flick/releases/tag/third-party-source) release.
- Flick's only network connection is the update check (see Updates below); it needs no camera or Accessibility permission, uses the microphone only for File › New Audio Recording (macOS asks first), captures the sound the Mac is playing only when a recording's Source is set to System Audio (macOS asks for Screen & System Audio Recording first; the picture that comes with it is two pixels wide and is thrown away), and is not sandboxed
  (a direct download rather than an App Store app). It carries the microphone entitlement (`com.apple.security.device.audio-input`) for that. Its only hardened-runtime exception is
  `com.apple.security.cs.disable-library-validation`, so the separately shipped FFmpeg and LAME libraries can be replaced
  (LGPL).
- The bundled FFmpeg and LAME (the MP3 encoder) are the unmodified upstream sources, built by `Tools/build-ffmpeg.sh` and `Tools/build-lame.sh`; both downloads are checked against a pinned SHA-256.

## Updates

- Flick checks for a new version with [Sparkle](https://sparkle-project.org) 2 (MIT), about once a day and never while a video plays or a recording runs; the first check comes 45 seconds or more after launch. It reads one file, `https://raw.githubusercontent.com/Mstormer/Flick/main/appcast.xml`, and sends nothing but what any web request carries and Sparkle's anonymous app-version header. Settings › General turns the automatic check off; Flick › Check for Updates… still checks on request. Nothing is installed without asking.
- Each update is a notarized disk image from this repository's GitHub releases. Sparkle checks its EdDSA signature against the public key built into the app (`SUPublicEDKey`) before it unpacks anything, and Apple's code signature after. The private key stays in the owner's keychain.
- Sparkle is not linked into the app: it is opened only when a check is due (`Player/Updater.swift`). Its helper tools (Autoupdate, Updater.app and two XPC services) sit in `Contents/Frameworks/Sparkle.framework` and are signed with the app's Developer ID. No background agent or daemon is installed.
- A Homebrew install (`brew install --cask mstormer/tap/flick-player`) can update itself or be updated with `brew upgrade`; the cask is marked `auto_updates true`.

## Building a signed copy yourself

```bash
FLICK_SIGN_IDENTITY="Developer ID Application: …" ./make-app.sh
FLICK_SIGN_IDENTITY="Developer ID Application: …" FLICK_NOTARY_PROFILE=<profile> Tools/notarize.sh
```

`./make-app.sh` alone makes an ad-hoc signed build that runs on your own Mac only.
