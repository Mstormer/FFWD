<p align="center">
  <img src=".github/readme/icon.png" width="128" height="128" alt="Flick app icon">
</p>

<h1 align="center">Flick</h1>

<p align="center">
  A fast video player for macOS 14.2 or later (Apple silicon), built for quick seeking and smooth speed changes.<br>
  It plays nearly any video or sound file.
</p>

<p align="center">
  <a href="https://github.com/Mstormer/Flick/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Mstormer/Flick?label=release&color=8a3ffc"></a>
  <img alt="macOS 14.2 or later" src="https://img.shields.io/badge/macOS-14.2%2B-222">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple_silicon-native-222">
  <a href="LICENSE"><img alt="License: GPL v3" src="https://img.shields.io/badge/license-GPL--3.0-222"></a>
</p>

<p align="center">
  <a href="https://github.com/Mstormer/Flick/releases/latest"><b>Download</b></a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="https://amplifyinteractions.com/flick">Website</a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="https://github.com/Mstormer/Flick/releases">Release notes</a>
</p>

<p align="center">
  <a href="https://amplifyinteractions.com/flick/media/flick-promo-720p.mp4"><img src=".github/readme/promo.jpg" width="800" alt="Flick promo film, 31 seconds: click to play"></a>
  <br><sub>Click to watch the 31-second promo.</sub>
</p>

<h3 align="center">A built-in audio recorder</h3>

<p align="center">
  <img src=".github/readme/recorder-recording-dark.png" width="760" alt="Flick's recorder while recording: the waveform grows, with Source and Sensitivity below it">
  <br><sub><b>Record</b> from a microphone or the sound the Mac is playing.</sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset=".github/readme/recorder-selected-light.png">
    <img src=".github/readme/recorder-selected-dark.png" width="760" alt="Flick's recorder after recording: a phrase is selected, with Trim, Split, Delete and Save below the waveform">
  </picture>
  <br><sub><b>Edit and save:</b> trim, split or delete, then save as M4A, MP3, Ogg or WAV.</sub>
</p>

## Install

Download the latest `Flick-x.y.z.dmg` from [Releases](../../releases), open it and drag Flick to Applications. Releases are signed with a Developer ID and notarized by Apple (see [SECURITY.md](SECURITY.md)).

To build it yourself:

```bash
./make-app.sh    # builds build/Flick.app (builds the bundled FFmpeg first on a fresh checkout)
```

## Features

- **Formats:** MP4, MOV, M4V and 3GP natively; MKV/WebM through a built-in parser; AVI, VOB/MPG, TS/M2TS, FLV, WMV/ASF, RealMedia, Ogg, MXF and more through the bundled FFmpeg. Sound-only files (MP3, AAC, FLAC, Opus, Vorbis, APE, WavPack, DTS, AC-3…) play with a waveform in place of the picture.
- **Seeking:** exact frames, frame stepping, and a preview picture on the seek bar.
- **Speed:** change it while playing with no pause or mute and pitch kept. The right-hand time can show the time left at the current speed.
- **Captions:** embedded tracks, Matroska text tracks (SRT/ASS/WebVTT), and `.srt`/`.vtt`/`.ass` files next to the video or in a `Subs` folder beside it. Drop a subtitle file on the video (loaded, playing or paused) to turn it on at once, or add one with File › Add Subtitle File… (⇧⌘O). Pressing C (or the captions button) looks in the folder again for files that appeared since the video opened. They follow System Settings › Accessibility › Captions.
- **Audio tracks:** Playback › Audio Track lists every track of a file (B goes to the next), on every backend. AVPlayer files switch at once; others reopen on the same second.
- **Chapters:** MP4/MOV, Matroska and anything FFmpeg reads. Playback › Chapters lists them, ⌘→ / ⌘← move between them, and the seek bar shows a mark at each.
- **Delays:** J / K move the sound earlier / later (0.1 s a press, ⇧J resets) and G / H do the same for subtitles (⇧G resets). Each is remembered per file. Audio delay works on every backend except AVPlayer's; built-in captions can't be delayed.
- **Screenshots:** P saves the exact frame at the video's own size as a PNG in Pictures/Flick.
- **Web videos:** File › Open URL… (⌘U) plays an http or https address, HLS included, through AVFoundation (no frame stepping or seek previews). `open -a Flick https://…` works too. A web page such as a YouTube link is played through yt-dlp when you have it installed (`brew install yt-dlp`; Flick bundles nothing and runs it only for an address macOS can't play), at the quality of one MP4 stream (usually up to 720p).
- **Loop and A-B loop:** Playback › Loop (⇧L) repeats the video (also inside a playlist). Playback › A-B Loop (⇧A) takes three presses: set A, set B (it loops between them), clear.
- **Picture in Picture:** View › Picture in Picture (⌥P) makes the player window small and keeps it above every app and Space, for every format, with all its gestures, keys and controls. Point at it for ✕ (top left; a double-click does the same) to put the window back as it was, and for the touch button (top right), which switches gestures and the controls off so nothing is set off by accident.
- **AirPlay:** View › AirPlay… (⌥A) and a button on the bar, for files macOS plays itself; a playlist stays on the AirPlay screen from one video to the next (an MP4/MOV/M4V that Flick plays itself is reopened through AVPlayer at the same second; seek previews and frame stepping are then AVPlayer's). Matroska, AVI and other FFmpeg formats can't be sent over AirPlay and say so; the Mac's Screen Mirroring still works for them.
- **Media keys:** play/pause, skip and the Now Playing widget control the video once one is playing.
- **Languages:** the menus, Settings titles and on-screen messages come in German, French, Spanish, Italian, Brazilian Portuguese, Japanese, Korean and Simplified Chinese (machine translations, not yet reviewed by native speakers). The rest of Settings, Help, the recorder and the tour are English for now. `Tools/translations.py` holds the tables.
- **Playlists:** open or drop several files or a folder. They play in one window with a list on the left.
- **Default app:** Settings › General sets Flick as the app that opens each group of file types (MP4, MKV, AVI, MP3, FLAC…), one group or all, and Restore puts back the app each had before. macOS may ask you to confirm each change.
- **Updates:** Flick › Check for Updates… looks for a new version (Sparkle), and Settings › General has a switch for a daily automatic check. It never checks while a video plays or a recording runs, and not at launch: the first check comes 45 s or more later, and Sparkle is loaded only then. Nothing is installed without asking, and every update is signature-checked. See SECURITY.md.
- **Audio recording:** File › New Audio Recording (⇧⌘N) has two switches: the microphone, and the sound the Mac is playing. Switching one on drops down its choices (which microphone; System Audio or the sound of one open app), and the small button beside a switch that is on opens the same choices again, also while recording, so you can change microphone or app without stopping. With both on, your microphone and the Mac's sound are recorded as two tracks with a waveform each; afterwards a slider per track sets how loud each is when played and saved (all the way left is off). One is always on. Sensitivity makes the recording louder or quieter. Space starts and stops. On the waveform, pinch to zoom, swipe sideways to move along and swipe up or down to change the height of the bars. Afterwards drag on the waveform to select a part, then Trim (⌘T) keeps it or Delete removes it; Split (⌘Y) cuts at the playhead; ⌘Z undoes. With two tracks, a drag that stays on one track selects only that track: Delete then silences that part of it and Trim silences the rest of it, while the other track and the length stay as they are; drag across both tracks to select both. If you recorded over the speakers, the microphone heard the Mac too: once you have deleted part of the Mac's track, “Reduce system audio bleed from mic track” appears under the level sliders (off by default; also in the Edit menu): tick it and a deleted part of the Mac's track is taken out of the microphone track as well, as far as it can be. Start Over discards the take (to the Trash, after asking, when it isn't saved) and readies a new one. Save (⌘S) writes M4A, MP3, Ogg (Opus) or WAV, as one file or one per clip. The link `flick://record` starts a recording at once: `Extras/Flick Recording.alfredworkflow` adds the Alfred keyword `rec` for it.
- **Onboarding:** a seven-step tour over the player the first time Flick opens; Help › Onboarding shows it again, with or without a video open.
- **Opening Flick by itself:** a blank player to drop a video or folder on, or click to choose one. The macOS Open dialog no longer comes up by itself; a checkbox on the blank player (also in Settings › General) brings that back.
- **Resume:** every video reopens where you left it. Playback › Clear Playback Cache forgets them all.
- **File info (I):** container, codecs, resolution, frame rate, HDR, channels, bitrate, language and which decoder is playing.
- **Colour:** SDR video matches IINA and mpv instead of macOS's lighter default.
- **Damaged files:** a cut-short file plays up to where its data stops, broken stretches are skipped, and unreadable files say so at once.
- **Gestures and menus:** pinch to resize the window. Every command is in the menu bar, and Help › Flick Help lists the shortcuts.

## Keys

Every command has a row in Settings (⌘,), where you can change its key, add more rows or restore the defaults. Only the system items (Settings, Hide, Quit, Minimize) keep their fixed keys.

| Key | Action |
| --- | --- |
| Space | Play / pause |
| ← / → | Skip back / forward 5 s (Shift 1 s, Option 30 s, Shift+Page Up/Down 10 min) |
| `,` / `.` | Step one frame back / forward |
| `[` / `]` | Slower / faster by one step; 1–4 set 1×–4×; ⌫ is normal speed |
| ↑ / ↓ | Volume, up to 200% (past 100% is Flick's own gain behind a limiter; the Mac's volume is never touched); M mutes |
| F or ⌃⌘F | Full screen |
| ⇧F | Fit, fill or stretch the picture (full screen; not on an AirPlay screen) |
| I, ⇧I | File info; pin it so it stays up |
| `\` or L | Show / hide the playlist (↑/↓ switch videos while it shows, ⌥↑/⌥↓ set the volume) |
| C | Show / hide subtitles |
| V, ⇧V | Show / hide the controls; pin them so they stay up |
| ⌘O, ⇧⌘O, ⌥R | Open, add a subtitle file, open the most recent video |
| ⇧⌘N, ⌘T, ⌘Y | New audio recording; trim and split it |
| B | Next audio track |
| J / K, ⇧J | Audio earlier / later by 0.1 s; reset |
| G / H, ⇧G | Subtitles earlier / later by 0.1 s; reset |
| ⌘→ / ⌘← | Next / previous chapter |
| P | Save a screenshot |
| ⇧L, ⇧A | Loop; A-B loop (set A, set B, clear) |
| ⌥P, ⌥A | Picture in Picture; AirPlay |
| ⌘U, ⇧⌘D | Open a web address; search online subtitles |
| ? | This list, in Flick Help (every key above, one ruled row each) |

Also set in Settings by default: A and S change the speed by 0.1× and 0.2×, Z and X skip 10 s, D resets the speed (and goes back), R jumps to 2× (and back).

## How it plays

Each file is played by one of four backends, chosen when it opens:

1. **AVFoundation:** MP4/MOV/M4V. Flick's own player is used when it can; AVPlayer takes over for HDR, rotated video, several audio tracks, embedded captions and sound-only files.
2. **Matroska/WebM:** read by a built-in parser, with H.264, HEVC, AV1 and VP9 decoded by the system.
3. **FFmpeg:** software decoding for the rest (AVI, VOB, TS, FLV, WMV, VC-1…), with exact seeking and previews.
4. **FFmpeg audio:** sound-only files.

Sound goes through AVAudioEngine with a time-pitch unit and the picture follows the audio being heard, which is what keeps speed changes smooth. AVPlayer files are the exception and can hitch briefly when the speed changes.

## Development

Tests are small command-line harnesses in `Bench/`. `CLAUDE.md` has the build commands and conventions.

```bash
Bench/make-formats.sh                    # test clips, including truncated and corrupt ones
Bench/opentest/opentest file…            # opens each file off screen and checks clock and picture move, before and after a seek
Bench/colortest/colortest Media/color/*  # compares colour with mpv
Bench/build-harness.sh featuretest      # audio tracks, chapters, delays, screenshots, web addresses and the OpenSubtitles client (see its header)
```

## License

Flick is free software, copyright © 2026 Mstormer, under the [GNU General Public License v3](LICENSE) or any later version. It comes with no warranty.

## Third-party software

Flick bundles [FFmpeg](https://ffmpeg.org) 9.0.2 (libavformat, libavcodec, libavutil, libswscale, libswresample), unmodified, under the [LGPL v2.1 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html). It is built without any GPL, version-3 or nonfree parts by `Tools/build-ffmpeg.sh`, limited to the demuxers and decoders Flick needs, and shipped as separate dynamic libraries. Each release attaches the exact FFmpeg source tarball. The license text, build configuration and notice are in Help › Open-Source Licenses and the About box. FFmpeg is a trademark of Fabrice Bellard.

MP3 files are saved with the [LAME](https://lame.sourceforge.io) encoder 4.0 (libmp3lame, encoder only), unmodified, under the [LGPL v2 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.0.html). `Tools/build-lame.sh` builds it and it ships as its own dynamic library; each release attaches its source tarball too.

Updates use [Sparkle](https://sparkle-project.org) 2.10.1 (MIT licence), unmodified, in `Contents/Frameworks`; `Tools/fetch-sparkle.sh` fetches it by a pinned SHA-256. The licence is in Help › Open-Source Licenses.
