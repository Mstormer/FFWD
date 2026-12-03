# Flick

A fast video player for macOS 14 or later (Apple silicon), built for quick seeking and smooth speed changes. It plays nearly any video or sound file.

## Install

Download the latest `Flick-x.y.z.zip` from [Releases](../../releases), unzip it, open the disk image and drag Flick to Applications. Releases are signed with a Developer ID and notarized by Apple (see [SECURITY.md](SECURITY.md)).

To build it yourself:

```bash
./make-app.sh    # builds build/Flick.app (builds the bundled FFmpeg first on a fresh checkout)
```

## Features

- **Formats:** MP4, MOV, M4V and 3GP natively; MKV/WebM through a built-in parser; AVI, VOB/MPG, TS/M2TS, FLV, WMV/ASF, RealMedia, Ogg, MXF and more through the bundled FFmpeg. Sound-only files (MP3, AAC, FLAC, Opus, Vorbis, APE, WavPack, DTS, AC-3…) play with a waveform in place of the picture.
- **Seeking:** exact frames, frame stepping, and a preview picture on the seek bar.
- **Speed:** change it while playing with no pause or mute and pitch kept. The right-hand time can show the time left at the current speed.
- **Captions:** embedded tracks, Matroska text tracks (SRT/ASS/WebVTT), and `.srt`/`.vtt`/`.ass` files next to the video or in a `Subs` folder beside it. Drop a subtitle file on the video (loaded, playing or paused) to turn it on at once, or add one with File › Add Subtitle File… (⇧⌘O). Pressing C (or the captions button) looks in the folder again for files that appeared since the video opened. They follow System Settings › Accessibility › Captions.
- **Playlists:** open or drop several files or a folder. They play in one window with a list on the left.
- **Default app:** Settings › General sets Flick as the app that opens each group of file types (MP4, MKV, AVI, MP3, FLAC…), one group or all, and Restore puts back the app each had before. macOS may ask you to confirm each change.
- **Updates:** Flick › Check for Updates… looks for a new version (Sparkle), and Settings › General has a switch for a daily automatic check. It never checks while a video plays or a recording runs, and not at launch: the first check comes 45 s or more later, and Sparkle is loaded only then. Nothing is installed without asking, and every update is signature-checked. See SECURITY.md.
- **Audio recording:** File › New Audio Recording (⌃⌥⌘N) records from a microphone or, with Source set to System Audio, the sound the Mac is playing; Sensitivity makes the recording louder or quieter. Space starts and stops. On the waveform, pinch to zoom, swipe sideways to move along and swipe up or down to change the height of the bars. Afterwards drag on the waveform to select a part, then Trim (⌘T) keeps it or Delete removes it; Split (⌘Y) cuts at the playhead; ⌘Z undoes. Save (⌘S) writes M4A, MP3, Ogg (Opus) or WAV, as one file or one per clip. The link `flick://record` starts a recording at once: `Extras/Flick Recording.alfredworkflow` adds the Alfred keyword `rec` for it.
- **Onboarding:** a six-step tour over the player the first time a video opens; Help › Onboarding shows it again.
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
| ↑ / ↓ | Volume (past 100% raises the Mac's own volume); M mutes |
| F or ⌃⌘F | Full screen |
| I | File info |
| `\` or L | Show / hide the playlist (↑/↓ switch videos while it shows, ⌥↑/⌥↓ set the volume) |
| C | Show / hide subtitles |
| V | Show / hide the controls |
| ⌘O, ⇧⌘O, ⌥R | Open, add a subtitle file, open the most recent video |
| ⌃⌥⌘N, ⌘T, ⌘Y | New audio recording; trim and split it |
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
```

## License

Flick is free software, copyright © 2026 Mstormer, under the [GNU General Public License v3](LICENSE) or any later version. It comes with no warranty.

## Third-party software

Flick bundles [FFmpeg](https://ffmpeg.org) 9.0.2 (libavformat, libavcodec, libavutil, libswscale, libswresample), unmodified, under the [LGPL v2.1 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html). It is built without any GPL, version-3 or nonfree parts by `Tools/build-ffmpeg.sh`, limited to the demuxers and decoders Flick needs, and shipped as separate dynamic libraries. Each release attaches the exact FFmpeg source tarball. The license text, build configuration and notice are in Help › Open-Source Licenses and the About box. FFmpeg is a trademark of Fabrice Bellard.

MP3 files are saved with the [LAME](https://lame.sourceforge.io) encoder 4.0 (libmp3lame, encoder only), unmodified, under the [LGPL v2 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.0.html). `Tools/build-lame.sh` builds it and it ships as its own dynamic library; each release attaches its source tarball too.

Updates use [Sparkle](https://sparkle-project.org) 2.10.1 (MIT licence), unmodified, in `Contents/Frameworks`; `Tools/fetch-sparkle.sh` fetches it by a pinned SHA-256. The licence is in Help › Open-Source Licenses.
