# Security

## Reporting a vulnerability

Please report security problems privately through GitHub: the **Security** tab › **Report a vulnerability**
(private vulnerability reporting). Don't open a public issue for one. Flick reads files you open and parses
untrusted media (MP4/MOV, Matroska, and the formats FFmpeg decodes), so a crash or memory error triggered by a crafted
file is in scope.

## What a release is

- Releases are built from this repository by `make-app.sh`, signed with an Apple **Developer ID** certificate with the
  **hardened runtime**, **notarized** by Apple and **stapled**, so Gatekeeper opens them without a warning, offline.
- Each release asset is a zip holding the disk image. The release page lists the zip's **SHA-256**; check it with
  `shasum -a 256 Flick-<version>.zip`.
- Flick makes no network connections, needs no camera or Accessibility permission, uses the microphone only for File › New Audio Recording (macOS asks first), captures the sound the Mac is playing only when a recording's Source is set to System Audio (macOS asks for Screen & System Audio Recording first; the picture that comes with it is two pixels wide and is thrown away), and is not sandboxed
  (a direct download rather than an App Store app). It carries the microphone entitlement (`com.apple.security.device.audio-input`) for that. Its only hardened-runtime exception is
  `com.apple.security.cs.disable-library-validation`, so the separately shipped FFmpeg and LAME libraries can be replaced
  (LGPL).
- The bundled FFmpeg and LAME (the MP3 encoder) are the unmodified upstream sources, built by `Tools/build-ffmpeg.sh` and `Tools/build-lame.sh`; both downloads are checked against a pinned SHA-256.

## Building a signed copy yourself

```bash
FLICK_SIGN_IDENTITY="Developer ID Application: …" ./make-app.sh
FLICK_SIGN_IDENTITY="Developer ID Application: …" FLICK_NOTARY_PROFILE=<profile> Tools/notarize.sh
```

`./make-app.sh` alone makes an ad-hoc signed build that runs on your own Mac only.
