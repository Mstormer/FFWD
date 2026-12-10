<p align="center">
  <img src=".github/readme/icon.png" width="128" height="128" alt="FFWD app icon">
</p>

<h1 align="center">FFWD</h1>

<p align="center">
  A fast video player for macOS 14.2 or later (Apple silicon), built for quick seeking and smooth speed changes.<br>
  It plays nearly any video or sound file.
</p>

<p align="center">
  <a href="https://github.com/Mstormer/FFWD/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Mstormer/FFWD?label=release&color=8a3ffc"></a>
  <img alt="macOS 14.2 or later" src="https://img.shields.io/badge/macOS-14.2%2B-222">
  <img alt="Apple silicon" src="https://img.shields.io/badge/Apple_silicon-native-222">
  <a href="LICENSE"><img alt="License: GPL v3" src="https://img.shields.io/badge/license-GPL--3.0-222"></a>
</p>

<p align="center">
  <a href="https://github.com/Mstormer/FFWD/releases/latest"><b>Download</b></a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="https://amplifyinteractions.com/ffwd/">Website</a>
  &nbsp;&nbsp;|&nbsp;&nbsp;
  <a href="https://github.com/Mstormer/FFWD/releases">Release notes</a>
</p>

<p align="center">
  <a href="https://amplifyinteractions.com/ffwd/media/ffwd-promo-720p.mp4"><img src=".github/readme/promo.jpg" width="800" alt="FFWD promo film, 30 seconds: click to play"></a>
  <br><sub>Click to watch the 30-second promo.</sub>
</p>

<h3 align="center">A built-in audio recorder</h3>

<p align="center">
  <img src=".github/readme/recorder-recording-dark.png" width="760" alt="FFWD's recorder while recording two tracks: the microphone above, System Audio below, with a switch and menu button for each and Sensitivity">
  <br><sub><b>Record</b> a microphone, the Mac's sound, or both as two tracks.</sub>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: light)" srcset=".github/readme/recorder-selected-light.png">
    <img src=".github/readme/recorder-selected-dark.png" width="760" alt="FFWD's recorder after recording two tracks: a phrase on the microphone track is selected, with a level slider per track and Trim, Split, Delete and Save">
  </picture>
  <br><sub><b>Edit and save:</b> set each track's level, trim, split or delete, then save as M4A, MP3, Ogg or WAV.</sub>
</p>

## Install

Download the latest `FFWD-x.y.z.dmg` from [Releases](../../releases), open it and drag FFWD to Applications. Releases are signed with a Developer ID and notarized by Apple (see [SECURITY.md](SECURITY.md)).

To build it yourself:

```bash
./make-app.sh    # builds build/FFWD.app (builds the bundled FFmpeg first on a fresh checkout)
```

## Features

- **Formats:** MP4, MOV, M4V and 3GP natively; MKV/WebM through a built-in parser; AVI, VOB, TS, FLV, WMV, RealMedia, MXF and more through FFmpeg. Sound-only files show a waveform.
- **Seeking:** exact frames, frame stepping, and a preview picture on the seek bar.
- **Speed:** change it while playing with no pause or mute and pitch kept. The right-hand time can show the time left at the current speed.
- **Captions:** embedded tracks, Matroska text tracks, and `.srt`/`.vtt`/`.ass` files beside the video or in `Subs`. Drop one on the video, or use File › Add Subtitle File… (⇧⌘O).
- **Audio tracks:** Playback › Audio Track lists every track of a file; B goes to the next. Some switch at once, others reopen on the same second.
- **Chapters:** MP4/MOV, Matroska and anything FFmpeg reads. Playback › Chapters lists them, ⌘→ / ⌘← move between them, and the seek bar marks each.
- **Delays:** J / K move the sound earlier or later, G / H the subtitles, 0.1 s a press; ⇧J and ⇧G reset. Remembered per file.
- **Screenshots:** P saves the exact frame at the video's own size as a PNG in Pictures/FFWD.
- **Web videos:** File › Open URL… (⌘U) plays an http or https address, HLS included. With yt-dlp installed, pages such as YouTube links play too, usually up to 720p.
- **Loop and A-B loop:** Playback › Loop (⇧L) repeats the video. Playback › A-B Loop (⇧A) takes three presses: set A, set B, clear.
- **Picture in Picture:** View › Picture in Picture (⌥P) shrinks the player above every app and Space. Hover for ✕ to return, or the touch button to lock gestures.
- **AirPlay:** View › AirPlay… (⌥A) for files macOS plays itself, and a playlist stays on the screen. Matroska, AVI and other FFmpeg formats can't be sent; Screen Mirroring still works.
- **Media keys:** play/pause, skip and the Now Playing widget control the video once one is playing.
- **Languages:** menus, Settings titles and messages in German, French, Spanish, Italian, Brazilian Portuguese, Japanese, Korean and Simplified Chinese (machine translations, not yet reviewed). Help and the recorder are English.
- **Playlists:** open or drop several files or a folder. They play in one window with a list on the left.
- **Default app:** Settings › General makes FFWD the app for each group of file types (MP4, MKV, AVI, MP3…), and Restore puts the old app back.
- **Updates:** FFWD › Check for Updates…, plus an optional daily check that never runs during playback or recording. Nothing installs without asking, and every update is signature-checked.
- **Audio recording:** File › New Audio Recording (⇧⌘N) records the microphone, the Mac's sound (System Audio or one app), or both. The button beside each switch changes the source mid-recording.
- **Two tracks:** with both on, the microphone and the Mac's sound get a waveform and level slider each. A drag inside one track selects only that track.
- **Editing recordings:** select a part, then Trim (⌘T) keeps it, Delete removes it, Split (⌘Y) cuts at the playhead and ⌘Z undoes. On one track, Delete and Trim silence instead.
- **Bleed reduction:** recorded over speakers? After deleting part of the Mac's track, tick “Reduce system audio bleed from mic track” to take that sound out of the microphone too.
- **Saving recordings:** Save (⌘S) writes M4A, MP3, Ogg (Opus) or WAV, as one file or one per clip. Start Over discards the take and readies a new one.
- **Quick recording:** the link `ffwd://record` starts recording at once; `Extras/FFWD Recording.alfredworkflow` adds the Alfred keyword `rec`. Pinch, swipe and scroll the waveform to zoom and move.
- **Onboarding:** a seven-step tour over the player the first time FFWD opens; Help › Onboarding shows it again, with or without a video open.
- **Opening FFWD by itself:** a blank player to drop a video or folder on, or click to choose one. A checkbox brings back the Open dialog at launch.
- **Resume:** every video reopens where you left it. Playback › Clear Playback Cache forgets them all.
- **File info (I):** container, codecs, resolution, frame rate, HDR, channels, bitrate, language and which decoder is playing.
- **Colour:** SDR video matches IINA and mpv instead of macOS's lighter default.
- **Damaged files:** a cut-short file plays up to where its data stops, broken stretches are skipped, and unreadable files say so at once.
- **Gestures and menus:** pinch to resize the window. Every command is in the menu bar, and Help › FFWD Help lists the shortcuts.

## Keys

Every command has a row in Settings (⌘,), where you can change its key, add more rows or restore the defaults. Only the system items (Settings, Hide, Quit, Minimize) keep their fixed keys.

| Key | Action |
| --- | --- |
| Space | Play / pause |
| ← / → | Skip back / forward 5 s (Shift 1 s, Option 30 s, Shift+Page Up/Down 10 min) |
| `,` / `.` | Step one frame back / forward |
| `[` / `]` | Slower / faster by one step; 1–4 set 1×–4×; ⌫ is normal speed |
| ↑ / ↓ | Volume, up to 200% (past 100% is FFWD's own gain behind a limiter; the Mac's volume is never touched); M mutes |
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
| ? | This list, in FFWD Help (every key above, one ruled row each) |

Also set in Settings by default: A and S change the speed by 0.1× and 0.2×, Z and X skip 10 s, D resets the speed (and goes back), R jumps to 2× (and back).

## How it plays

Each file is played by one of four backends, chosen when it opens:

1. **AVFoundation:** MP4/MOV/M4V. FFWD's own player is used when it can; AVPlayer takes over for HDR, rotated video and embedded captions.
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

FFWD is free software, copyright © 2026 Mstormer, under the [GNU General Public License v3](LICENSE) or any later version. It comes with no warranty.

## Third-party software

FFWD bundles [FFmpeg](https://ffmpeg.org) 9.0.2 (libavformat, libavcodec, libavutil, libswscale, libswresample), unmodified, under the [LGPL v2.1 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html). It is built without any GPL, version-3 or nonfree parts by `Tools/build-ffmpeg.sh`, limited to the demuxers and decoders FFWD needs, and shipped as separate dynamic libraries. Each release attaches the exact FFmpeg source tarball. The license text, build configuration and notice are in Help › Open-Source Licenses and the About box. FFmpeg is a trademark of Fabrice Bellard.

MP3 files are saved with the [LAME](https://lame.sourceforge.io) encoder 4.0 (libmp3lame, encoder only), unmodified, under the [LGPL v2 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.0.html). `Tools/build-lame.sh` builds it and it ships as its own dynamic library; each release attaches its source tarball too.

Updates use [Sparkle](https://sparkle-project.org) 2.10.1 (MIT licence), unmodified, in `Contents/Frameworks`; `Tools/fetch-sparkle.sh` fetches it by a pinned SHA-256. The licence is in Help › Open-Source Licenses.
