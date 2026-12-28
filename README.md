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
  <a href="https://amplifyinteractions.com/ffwd/media/ffwd-promo-720p.mp4"><img src=".github/readme/promo.jpg" width="800" alt="FFWD promo film, 29 seconds: click to play"></a>
  <br><sub>Click to watch the 29-second promo.</sub>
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

Or install with [Homebrew](https://brew.sh):

```bash
brew install --cask mstormer/tap/ffwd
```

To build it yourself:

```bash
./make-app.sh    # builds build/FFWD.app (builds the bundled FFmpeg first on a fresh checkout)
```

## Features

- **Formats:** MP4, MOV, MKV, WebM, AVI, VOB, TS, FLV, WMV, MXF and more. AV1 plays on every Apple silicon Mac. Sound-only files show a waveform.
- **Seeking:** exact frames, frame stepping, and a preview picture on the seek bar. The info panel (I) shows the frame number.
- **Speed:** change it while playing with no pause or mute, pitch kept.
- **Captions:** embedded tracks, Matroska text tracks, and `.srt`/`.vtt`/`.ass` files beside the video or in `Subs`. Search [OpenSubtitles.com](https://www.opensubtitles.com) from FFWD (⇧⌘D), no account needed.
- **Audio tracks:** Audio › Audio Track lists every track; B goes to the next.
- **Chapters:** MP4/MOV, Matroska and anything FFmpeg reads, listed in Playback › Chapters and marked on the seek bar.
- **Delays:** move the sound or the subtitles earlier or later, 0.1 s a press, remembered per file.
- **Screenshots:** P saves the exact frame at full size as a PNG in Pictures/FFWD.
- **Web videos:** File › Open URL… (⌘U) plays web addresses and HLS; public Vimeo and Loom links too (Loom needs yt-dlp); with yt-dlp, YouTube and other pages. Copies are cached for speeds above 2×.
- **Save Video As… (⇧⌘S):** keep a copy, convert to H.265 or H.264 MP4, or save only the sound as M4A or MP3.
- **Loop and A-B loop:** Loop (⌥L) repeats the video; A-B Loop (⇧A) sets A, sets B, then clears.
- **Quick Look:** press Space on a video or sound file in Finder to play it in FFWD’s own player, in every format FFWD opens.
- **Pinned:** ⌥P keeps a window above every app and Space, where and as big as it is. Pin as many as you like.
- **Several windows:** File › Open in New Window… (⌥⌘O) gives files a window and playlist of their own.
- **AirPlay:** ⌥A plays the video on a TV. MP4, MOV and M4V with H.264 or HEVC go as they are; MKV, TS, M2TS and AVI with the same video go unchanged from the Mac, and other formats are converted on the way. Those need the Mac awake on the same network.
- **Media keys:** play/pause, skip and Now Playing control the video, with the file's cover or a frame as artwork.
- **Screen stays on:** the display doesn't sleep while a visible video plays.
- **Languages:** German, French, Spanish, Italian, Brazilian Portuguese, Dutch, Polish, Russian, Ukrainian, Turkish, Indonesian, Vietnamese, Japanese, Korean, and Simplified and Traditional Chinese (machine translations, not yet reviewed).
- **Window size:** a new video opens at the width you last chose, in its own shape.
- **Playlists:** open or drop several files or a folder to play them in one window; shuffle them, and keep the list on either side.
- **Settings pages:** ← and → move between Settings pages.
- **Library:** ⌘L keeps a saved list of videos in a drawer beside the player or a window of its own. Search, sort, resume, play in order.
- **Default app:** Settings › General makes FFWD the app for each group of file types, and Restore puts the old app back.
- **Updates:** checked automatically, never during playback. Nothing installs without asking, and every update is signature-checked.
- **Rotate and flip:** ⇧⌘R and ⇧⌘L turn the picture a quarter at a time; Video › Flip mirrors it horizontally or vertically.
- **Audio files:** cover art, song tags in the info panel, a waveform seek bar, and File › Edit Audio… (⌘E) to trim, split and set volume, always on a copy.
- **Audio recording:** ⇧⌘N records the microphone, the Mac's sound, or both. Trim, split, save as M4A, MP3, Ogg or WAV.
- **Onboarding:** a short tour the first time FFWD opens; Help › Onboarding shows it again.
- **Opening FFWD by itself:** a blank player to drop a video on, or click to choose one.
- **Closing a video:** ⌘W in a playlist plays the next video. Closing the last window keeps FFWD in the Dock.
- **Undo and Redo for videos:** ⌘Z brings back a closed window or video at the same moment. ⌥R reopens the video before, web videos included.
- **Two subtitles at once:** a second track for learning a language, stacked above or below the first or at the top; size, distance and width in Settings.
- **Subtitle position:** a slider in Settings, or drag on the subtitles button, sets how high subtitles sit.
- **Subtitles on by themselves:** videos open with subtitles on, in your language when one matches.
- **Resume and autoplay:** videos reopen where you left off and play at once; Settings › General turns either off.
- **Opening another video:** pauses the one playing, or replaces it, joins its playlist, or plays side by side, as Settings › General chooses.
- **Drag out of the playlist:** drag a video out of the playlist or Library and it opens in a window of its own.
- **File info (I):** codecs, resolution, frame rate, HDR, bitrate and the decoder playing. Click a line to show only that line.
- **Colour:** SDR video matches IINA and mpv instead of macOS's lighter default.
- **Ambient mode:** `` ` `` darkens the screen around the window and lights it with the colours at the picture's edges. ⇧`` ` `` covers every screen.
- **Equalizer:** 10 bands with presets and your own saved ones, for every file and web video except live streams.
- **Spatial audio:** stereo and surround around you on AirPods and other headphones, with head tracking on macOS 15 and later.
- **Picture presets:** sliders for brightness, contrast, saturation, gamma and hue change the video as you move them, saved as presets.
- **Picture (Vivid):** ⇧H switches between Default, Vivid and your presets. Vivid tone-maps HDR like IINA and mpv; Dolby Vision profile 5 shows true colours.
- **Damaged files:** a cut-short file plays up to where its data stops, broken stretches are skipped, and unreadable files say so at once.
- **Gestures and menus:** pinch to resize or zoom, swipe to seek or set the volume. Every command is in the menu bar; Help › FFWD Help explains everything.

Sound Output, bug reports, web-video copies and the control style: see Help › FFWD Help.

## Add-ons

FFWD › Settings › Add-ons installs each of these, or get them here:

- **Browser extension** for [Firefox, Chrome and Safari](https://github.com/Mstormer/FFWD-Browser-Extension) ([releases](https://github.com/Mstormer/FFWD-Browser-Extension/releases/latest)): Open in FFWD sends the playing web video to FFWD, pauses it in the browser and carries on from the same moment. Speed keys for web video come with it. Get it from the [Chrome Web Store](https://chromewebstore.google.com/detail/aimdbccjlhmhfogokiggnffkddighghm) or [Firefox Add-ons](https://addons.mozilla.org/firefox/addon/ffwd/), where the browser keeps it up to date, or let Settings › Add-ons install the copy inside FFWD (Safari's comes only with FFWD).
- **[Alfred workflow](Extras/FFWD%20Recording.alfredworkflow)**: type `rec` to start an audio recording at once.
- **[yt-dlp](https://github.com/yt-dlp/yt-dlp)**: lets File › Open URL play pages such as YouTube links. Settings › Add-ons installs it with Homebrew, or downloads yt-dlp's own build and checks its SHA-256.
- **[HandBrake](https://handbrake.fr)** (its command-line tool, `HandBrakeCLI`): higher-quality H.265 conversion in File › Save Video As…, smaller than the Mac's own encoder makes, more slowly. Settings › Add-ons installs it with Homebrew (`brew install handbrake`). It is yours, not part of FFWD: FFWD only runs it.

Website: [amplifyinteractions.com/ffwd](https://amplifyinteractions.com/ffwd/)

## Keys

Settings › Shortcuts (⌘,) lists every command by kind (Playback, Speed, Sound, Subtitles, Picture and window, Panels, File, Audio recorder), with a search field: click a key box to change its key, and set the number for commands that take one (seconds, speed, ratio, window size). Restore Defaults puts every key back. Only the system items (Settings, Hide, Quit, Minimize) keep their fixed keys.

| Key | Action |
| --- | --- |
| Space | Play / pause |
| ← / → | Skip back / forward 5 s (Shift 1 s, Option 30 s, Shift+Page Up/Down 10 min) |
| `,` / `.` | Step one frame back / forward |
| `[` / `]` | Slower / faster by one step; 1–4 set 1×–4×; ⌫ is normal speed |
| ↑ / ↓ | Volume, up to 200%; M mutes |
| ⌥1–⌥9, ⌥0 | Jump to 10–90% of the video; to the start |
| F or ⌘F | Full screen (or double-click the video) |
| ⌘= / ⌘− | Bigger / smaller: the window grows until it fills the screen, then the picture zooms in (and back) |
| ⌘0 | Maximize: a zoomed picture back to whole, else the window to the largest size on the screen (again: back) |
| ⌘1 / ⌘2 / ⌘3 | Actual / double / half size (one video pixel per screen pixel) |
| `` ` ``, ⇧`` ` `` | Ambient mode; across every screen |
| ⇧F | Fit, fill or stretch the picture (stretch fills the whole window or screen; not on an AirPlay screen) |
| E | Next aspect ratio (Video › Aspect Ratio lists them) |
| I, ⇧I | File info; pin it so it stays up |
| `\` or L | Show / hide the playlist (↑/↓ switch videos while it shows, ⌥↑/⌥↓ set the volume) |
| C | Show / hide subtitles |
| ⇧C | Show / hide the second subtitles |
| V, ⇧V | Show / hide the controls; pin them so they stay up |
| ⌘O, ⌥⌘O, ⇧⌘O, ⌥R | Open, open in a new window, add a subtitle file, open the most recent video |
| ⇧⌘N, ⌘T, ⌘Y | New audio recording; trim and split it |
| B | Next audio track |
| J / K, ⇧J | Audio earlier / later by 0.1 s; reset |
| G / H, ⇧G | Subtitles earlier / later by 0.1 s; reset |
| = / −, 0 | Subtitles larger / smaller; default size |
| ⌘→ / ⌘← | Next / previous chapter |
| P | Save a screenshot |
| ⇧⌘S | Save the video as… (a copy, H.265, H.264, or only its sound) |
| ⌘E, ⇧⌘E | Edit an audio file; export it as M4A, MP3, Ogg or WAV |
| ⇧L | Pin the playlist (stays up while playing) |
| ⇧A | A-B loop (set A, set B, clear; A and B show as red lines on the seek bar) |
| ⌥P, ⌥A | Pinned; AirPlay |
| ⌘U, ⇧⌘D | Open a web address; search online subtitles |
| ⌘L | The Library |
| ? | This list, in FFWD Help (every key above, one ruled row each) |

Also set in Settings by default: A and S change the speed by 0.1× and 0.2×, Z and X skip 10 s, D resets the speed (and goes back), R jumps to 2× (and back).

## How it plays

Each file is played by one of four backends, chosen when it opens:

1. **AVFoundation:** MP4/MOV/M4V. FFWD's own player is used when it can; AVPlayer takes over for HDR, rotated video and embedded captions.
2. **Matroska/WebM:** read by a built-in parser, with H.264, HEVC, AV1 and VP9 decoded by the system. A large file with a seek index starts playing from the stretch around the playing point while the rest of its index is read in the background, so a 70 GB remux opens about as fast as a short clip; its subtitle tracks and exact scrubbing arrive when that read finishes. AV1 on a Mac without an AV1 hardware decoder (M1, M2) goes to FFmpeg's dav1d decoder instead (backend 3).
3. **FFmpeg:** software decoding for the rest (AVI, VOB, TS, FLV, WMV, VC-1…, and AV1 through dav1d on Macs without AV1 hardware), with exact seeking and previews. Dragging the seek bar shows pictures as the pointer moves: the nearest keyframe at once (H.264 and HEVC keyframes of large videos on the hardware decoder), decoding on to the exact frame where the pointer slows or rests.
4. **FFmpeg audio:** sound-only files.

Sound goes through AVAudioEngine with a time-pitch unit and the picture follows the audio being heard, which is what keeps speed changes smooth. AVPlayer files are the exception and can hitch briefly when the speed changes.

## Development

Tests are small command-line harnesses in `Bench/`.

```bash
Bench/make-formats.sh                    # test clips, including truncated and corrupt ones
Bench/opentest/opentest file…            # opens each file off screen and checks clock and picture move, before and after a seek
Bench/colortest/colortest Media/color/*  # compares colour with mpv
Bench/build-harness.sh featuretest      # audio tracks, chapters, delays, screenshots and web addresses (see its header)
Bench/build-harness.sh subsearchtest    # the OpenSubtitles client against a stand-in server (no network, no real key)
Bench/build-harness.sh subspagetest     # the Library's Subtitles page beside a parked player, same stand-in server (CFFIXED_USER_HOME=<scratch>)
Bench/build-harness.sh infoclicktest    # the info panel: a click shows one line or section, again shows all
Bench/build-harness.sh dovitest         # Dolby Vision in MKV: the record read, profile 5 as dvh1, others as HEVC (clips: see its header)
Bench/build-harness.sh awaketest        # the display and sleep holds while playing (with a clip: a parked, muted player; CFFIXED_USER_HOME=<scratch>)
```

## License

FFWD is free software, copyright © 2026 Mstormer, under the [GNU General Public License v3](LICENSE) or any later version. It comes with no warranty.

## Third-party software

FFWD bundles [FFmpeg](https://ffmpeg.org) 9.0.2 (libavformat, libavcodec, libavutil, libswscale, libswresample), unmodified, under the [LGPL v2.1 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html). It is built without any GPL, version-3 or nonfree parts by `Tools/build-ffmpeg.sh`, limited to the demuxers and decoders FFWD needs, and shipped as separate dynamic libraries. Its source tarball is on the [Third-party source](https://github.com/Mstormer/FFWD/releases/tag/third-party-source) release. The license text, build configuration and notice are in the About box, under Open-Source Licenses. FFmpeg is a trademark of Fabrice Bellard.

MP3 files are saved with the [LAME](https://lame.sourceforge.io) encoder 4.0 (libmp3lame, encoder only), unmodified, under the [LGPL v2 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.0.html). `Tools/build-lame.sh` builds it and it ships as its own dynamic library; its source tarball is on the same Third-party source release.

AV1 on Macs without an AV1 hardware decoder is decoded by [dav1d](https://code.videolan.org/videolan/dav1d) 1.5.5 (libdav1d, library only), unmodified, under the [BSD 2-Clause licence](https://opensource.org/license/bsd-2-clause). `Tools/build-dav1d.sh` builds it, FFmpeg loads it, and it ships as its own dynamic library; its source tarball is on the same Third-party source release.

Updates use [Sparkle](https://sparkle-project.org) 2.10.1 (MIT licence), unmodified, in `Contents/Frameworks`; `Tools/fetch-sparkle.sh` fetches it by a pinned SHA-256. The licence is in the About box, under Open-Source Licenses.
