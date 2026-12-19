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

- **Formats:** MP4, MOV, M4V and 3GP natively; MKV/WebM through a built-in parser; AVI, VOB, TS, FLV, WMV, RealMedia, MXF and more through FFmpeg. AV1 (MP4, MKV, WebM, IVF) plays on every Apple silicon Mac: the hardware decoder on M3 and later, the bundled dav1d decoder on M1 and M2. Sound-only files show a waveform.
- **Seeking:** exact frames, frame stepping, and a preview picture on the seek bar. The info panel (I) shows the frame number, "Frame 53 of 247", and follows each step; files played through FFmpeg show an estimate marked ≈.
- **Speed:** change it while playing with no pause or mute and pitch kept. The right-hand time can show the time left at the current speed.
- **Captions:** embedded tracks, Matroska text tracks, and `.srt`/`.vtt`/`.ass` files beside the video or in `Subs`. Drop one on the video, or use File › Add Subtitle File… (⇧⌘O). File › Search Online Subtitles… (⇧⌘D), also in the subtitles button's menu, turns the Library panel to its Subtitles page and looks on [OpenSubtitles.com](https://www.opensubtitles.com), with the words from the file name: ↓ and Return (or a double-click) save the one you pick beside the video and turn it on, ★ marks those made for this exact file, and the page follows the next video. No account needed: 5 downloads a day. Nothing is sent until you open the page; then the words, the language and the video's OpenSubtitles fingerprint (its size and a sum over its first and last 64 KB), never the video. = and − make subtitles larger or smaller (50–300 %, kept), 0 resets. The subtitles button also lists the audio tracks.
- **Audio tracks:** Playback › Audio Track lists every track of a file; B goes to the next. Some switch at once, others reopen on the same second.
- **Chapters:** MP4/MOV, Matroska and anything FFmpeg reads. Playback › Chapters lists them, ⌘→ / ⌘← move between them, and the seek bar marks each.
- **Delays:** J / K move the sound earlier or later, G / H the subtitles, 0.1 s a press; ⇧J and ⇧G reset. Remembered per file.
- **Screenshots:** P saves the exact frame at the video's own size as a PNG in Pictures/FFWD.
- **Web videos:** File › Open URL… (⌘U) plays an http or https address, HLS included. With yt-dlp installed, pages such as YouTube links play too, as an HLS stream; the quality button beside the subtitles button caps the resolution. Above 2× FFWD saves a copy in the background and switches to it; Settings › General › Web videos sets how long copies are kept and how much space they may take (a preset, or Other… for any size from 1 to 1000 GB), lists them, shows them in Finder and clears them. A video file on a server that can't stream (it ignores byte ranges, as some static hosts do) is downloaded first, with its progress shown, and plays from that copy; yt-dlp isn't needed for it.
- **Save Video As… (⇧⌘S):** File › Save Video As… saves the open video where you choose. *Same as original* moves a web video's saved copy out of the cache (a file of your own is copied), with no conversion. *H.265 MP4, fast* converts with the Mac's own hardware encoder. *H.265 MP4, smallest* uses [HandBrake](https://handbrake.fr)'s command-line tool when it is installed (Settings › Add-ons installs it with Homebrew; FFWD never bundles it): x265 at quality 22, no cropping, the first sound track copied. More Options sets the quality, HandBrake's speed and a largest size (2160p, 1080p, 720p, 480p). A small window shows progress, the time left and Cancel. Both conversions keep one sound track and no subtitles.
- **Loop and A-B loop:** Playback › Loop (⇧L) repeats the video. Playback › A-B Loop (⇧A) takes three presses: set A, set B, clear.
- **Picture in Picture:** View › Picture in Picture (⌥P) shrinks the player above every app and Space. Hover for ✕ to return, or the touch button to lock gestures.
- **AirPlay:** View › AirPlay… (⌥A) for files macOS plays itself, and a playlist stays on the screen. Matroska, AVI and other FFmpeg formats can't be sent; Screen Mirroring still works.
- **Media keys:** play/pause, skip and the Now Playing widget control the video once one is playing. Now Playing shows the file's own cover (MP4/M4V cover art, a Matroska cover attachment, album art), else a frame a tenth of the way in; nothing is looked up online.
- **Screen stays on:** while a video plays in a window you can see, the display doesn't sleep; playing in a minimised or hidden window keeps only the Mac awake, so the sound goes on. Paused, the usual sleep settings apply.
- **Languages:** menus, Settings titles and messages in German, French, Spanish, Italian, Brazilian Portuguese, Japanese, Korean and Simplified Chinese (machine translations, not yet reviewed). Help and the recorder are English.
- **Window size:** a new video opens at the width you last sized the player to, in its own shape (never taller than the screen).
- **Playlists:** open or drop several files or a folder. They play in one window with a list on the left.
- **Settings pages:** with Settings in front, ← and → move to the page before or after (a text field, a slider or a key box keeps its arrows).
- **Library:** View › Library (⌘L) slides a saved list of files out of the player's left, right or bottom edge, or shows it in a small window of its own (the ⋯ button or View › Library Options chooses; one more button moves it out and back). It stays between launches. Add files with +, by dropping them, or with Add the Current Video; search by name; remove one (Delete) or Clear All. Right-click a column title to choose what shows: Name, Path, Kind, Duration, Last Position, Date Added. Double-click or Return plays the file in place of the video in the front player window (or the one in Picture in Picture), on its own rather than as a playlist; with Play All in Order the files after it, as listed, follow one by one. A file left partway through asks whether to resume or start from the beginning (tick "Always do this", or choose in the options, to stop asking). A moved or renamed file is found again; a missing one is dimmed. Keep on Top holds the separate window above FFWD's windows, and above every app while a video is in Picture in Picture. The Library comes back at launch if it was open when FFWD quit.
- **Default app:** Settings › General makes FFWD the app for each group of file types (MP4, MKV, AVI, MP3…), and Restore puts the old app back.
- **Updates:** FFWD › Check for Updates…, plus an optional daily check that never runs during playback or recording. Nothing installs without asking, and every update is signature-checked.
- **Rotate:** View › Rotate Clockwise (⇧⌘R) and Rotate Counterclockwise (⇧⌘L) turn the picture a quarter at a time for the video that is open; the window takes the turned shape. Screenshots and saved copies stay as the file is.
- **Audio files:** an audio file shows its cover, and pointing at the seek bar shows the waveform around that moment. ⌥-click the seek bar (or View › Waveform Seek Bar) to draw the bar itself as the file's waveform, filled as it plays; a video with sound gets the same bar. Hold ⌥ while pointing at a video's seek bar to see the waveform there in place of the picture. File › Edit Audio… (⌘E) opens it in the recorder's editor: trim, split, delete, and a Volume slider for the selection, the clip under the playhead or the whole file (+12 dB down to Off), with undo. File › Export Audio As… (⇧⌘E) saves it as M4A, MP3, Ogg (Opus) or WAV. Both work on a copy, so the file itself is never changed; more than two channels are mixed to stereo and rates above 48 kHz brought down to it.
- **Audio recording:** File › New Audio Recording (⇧⌘N) or `ffwd://record` ([Alfred workflow](Extras/FFWD%20Recording.alfredworkflow)) records the microphone, the Mac's sound, or both. Trim, split or delete, save M4A, MP3, Ogg or WAV.
- **Onboarding:** a short tour over the player the first time FFWD opens; Help › Onboarding shows it again, with or without a video open.
- **Opening FFWD by itself:** a blank player to drop a video or folder on, or click to choose one. A checkbox brings back the Open dialog at launch.
- **Closing a video:** File › Close (⌘W) in a playlist takes the video out of the list and plays the next one. On the last video it closes the window; an open Library stays open in its own window, right where it was. Closing the last window doesn't quit FFWD (⌘Q does): it waits in the Dock holding no video, and a click on its Dock icon brings up an empty player.
- **Undo and Redo for videos:** Edit › Undo (⌘Z) and Redo (⇧⌘Z) take back opening, switching and closing videos: a closed window comes back where it was, with the same video at the same moment. ⌘W with only the Library open closes it. ⌥R (Open Most Recent) replaces the video in front with the one opened before it, web videos included (played again from the page, where you left off); File › Open Recent › Clear Menu clears that list too.
- **Subtitle position:** Settings › Subtitles has a Lower…Higher slider for how far subtitles sit from the bottom edge; the preview there shows the place. In a large window they sit nearer the edge than before. Dragging on the subtitles button does the same from the player: sideways for lower or higher, up or down for size. Dragging sideways on the speed figure steps the speed.
- **Subtitles on by themselves:** a video with subtitles (its own text tracks, or a `.srt`/`.vtt`/`.ass` beside it or in `Subs`) opens with them on, in your language when one matches; files beside the video come first unless Settings › General says otherwise.
- **Resume and autoplay:** every video reopens where you left it and starts playing. Settings › General turns either off: Play videos when they open, Resume where you left off. Playback › Clear Playback Cache forgets every place.
- **Opening another video:** while a video is open, opening another (from Finder, File › Open or the browser extension) opens it in a new window and pauses the one playing. Settings › General › Opening another video can instead replace the open video, add the new one to its playlist, or open side by side with all playing: choosing several files at once then opens a window each, tiled across the screen, to compare them. Any number of windows can play at once; pressing play is never blocked.
- **Drag out of the playlist:** drag a video from the playlist out of the window and it opens in a window of its own where you let go. The video that was playing carries on from the same moment, and the window it left shows the next one, paused. Library rows drag out the same way (several at once open as one window's playlist); hold ⌥ as you start the drag to hand the file to Finder or another app instead. Right-click a row in either list for **Open in New Window**.
- **File info (I):** container, codecs, resolution, frame rate, HDR and Dolby Vision profile, channels, bitrate, language and which decoder is playing. Click a line to show only that line, compact (the file name alone, other lines with their label); click a heading to show only that section; click again, or hide the info, to show everything. A pinned frame number keeps counting as you step.
- **Colour:** SDR video matches IINA and mpv instead of macOS's lighter default, also in files macOS plays itself (rotated phone videos, built-in captions); web videos and AirPlay keep macOS's look.
- **Ambient mode:** `` ` `` (View › Ambient Mode) darkens the screen around the player window and lights it with the colours at the edges of the picture, each spreading outward from the middle of the picture, soft and out to the edges of the screen. It follows the video while it plays (Settings › Audio/Visual › Ambient, 1 to 60 times a second, 10 by default) and holds still while paused. ⇧`` ` `` spreads it over every screen. While it shows and FFWD is in front, the menu bar and the Dock hide until the pointer reaches them. It is for a window: full screen and Picture in Picture hide it, and a click on the dark area brings the player forward.
- **Equalizer:** Settings › Audio/Visual › Sound has a 10-band equalizer (31 Hz to 16 kHz, 12 dB up or down) with presets (Flat, Bass Boost, Bass Reducer, Treble Boost, Treble Reducer, Voice, Loudness, Small Speakers) and your own saved ones. It works on every file and web video except live streams (HLS).
- **Spatial audio:** Settings › Audio/Visual › Sound › Spatial audio with head tracking puts stereo and surround sound around you on AirPods and other headphones, through Apple's spatial audio renderer; with head tracking (macOS 15 and later) the sound stays put as you turn your head. Files macOS plays itself (web videos, AirPlay, files with built-in captions) follow the Spatial Audio choice in Control Center.
- **Picture presets:** Settings › Audio/Visual › Picture has sliders for brightness, contrast, saturation, gamma and hue that change the playing video as you move them. Moving a slider in Default or Vivid makes a preset; one made from Vivid starts with the sliders where Vivid puts standard video (Gamma −8, Saturation +3). View › Picture lists Default, Vivid and your presets, and View › Next Picture Mode (⇧H) steps through them. Web videos, AirPlay, rotated files, files with built-in captions and screenshots stay unadjusted.
- **Picture (Vivid):** Settings › Audio/Visual › Picture, View › Picture, or View › Next Picture Mode (⇧H). Default lets macOS show HDR10, HLG and HDR10+ with the screen's extra brightness. Dolby Vision: profile 5 in MP4 and MKV plays through macOS's Dolby Vision decoder; in TS and other files FFmpeg plays, and for hover pictures and screenshots, FFWD applies the Dolby Vision colour data itself (as IINA and mpv do), so the picture is no longer green and purple, and then shows it like any HDR10 video: macOS's look in Default, FFWD's own mapping in Vivid. Profiles 7 and 8 show their HDR10 (or HLG) picture. Vivid tone-maps them in FFWD the way IINA and mpv do (BT.2390 curve): on a normal screen mid-tones come out brighter and colours fuller; on an HDR screen highlights are fitted to the screen's peak. Vivid also shows standard video with the 2.4 curve (BT.1886): deeper shadows and richer colour. Rotated files and files with built-in captions get Vivid's 2.4 curve too (their HDR stays macOS's); web addresses and AirPlay keep the Default look, and so does Dolby Vision profile 5 that macOS decodes. Screenshots in Vivid save the Vivid look.
- **Damaged files:** a cut-short file plays up to where its data stops, broken stretches are skipped, and unreadable files say so at once.
- **Gestures and menus:** pinch to resize the window; once it fills the screen, pinch again to zoom into the picture (drag to look around, two-finger double tap for the whole picture). Right-click while playing pauses and opens the Playback and View commands; right-click while paused plays again. Every command is in the menu bar, and Help › FFWD Help lists the shortcuts.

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
| ↑ / ↓ | Volume, up to 200% (past 100% is FFWD's own gain behind a limiter; the Mac's volume is never touched); M mutes; double-click the volume slider for 100%. The last volume you set is kept for the next video and the next launch |
| F or ⌘F | Full screen (or double-click the video) |
| ⌘= / ⌘− | Bigger / smaller: the window grows until it fills the screen, then the picture zooms in (and back) |
| ⌘0 | Whole picture (zoom back to 1×) |
| ⌘1 / ⌘2 / ⌘3 | Actual size / double size / half size: at actual size one video pixel is one pixel of the screen (on a Retina screen a 1080p video is 540 points tall and pixel-sharp); a size the screen can't hold becomes the largest that fits |
| `` ` `` | Ambient mode (View › Ambient Mode): outside full screen the screen around the window goes dark and glows with the colours of the picture's edges, spread outward from its middle; it follows the video while it plays (10 times a second, set in Settings › Audio/Visual) and stays still while paused. Press it again to turn it off. ⇧`` ` `` spreads it over every screen, the rays carried on from the picture's middle. While it shows and FFWD is in front, the menu bar and the Dock hide until the pointer reaches them |

Zoomed in, drag or swipe with two fingers to move around the picture. **Playback › Sound Output** sends FFWD's sound to any output, or to two or more at once (tick each: two sets of Bluetooth headphones, say) without setting up a Multi-Output Device; the Mac's own output setting is left alone. Q and W go to the previous and next video in a playlist; with **Settings › General › Autoplay next video in folder** on (off by default), a single video that ends opens the next video in its folder. If FFWD hangs or won't quit, it keeps a record in `~/Library/Logs/FFWD`, and **Help › Submit Bug Report…** gathers it into a file you can attach, with a list of sound devices and which apps are using the microphone at that moment (nothing is sent on its own). Web videos (YouTube and other pages, through yt-dlp) play at up to 2× while FFWD saves a copy in the background, then switch to the copy at the same spot for faster speeds; **Settings › General › Web videos** sets how long copies are kept and how much room they take, lists them and clears them. **Settings › Audio/Visual** switches the controls between Standard and FFWD (the speed and the played part of the seek bar in coral).
| ⇧F | Fit, fill or stretch the picture (stretch fills the whole window or screen; not on an AirPlay screen) |
| E | Next aspect ratio: Default, 4:3, 16:9, 16:10, 1.85:1, 2.35:1, 2.39:1, 1:1, 5:4, 21:9, back to Default (View › Aspect Ratio lists them, with Custom… for any W:H; the window takes the shape, full screen letterboxes it in Fit and fills in Stretch; for this video only) |
| I, ⇧I | File info; pin it so it stays up |
| `\` or L | Show / hide the playlist (↑/↓ switch videos while it shows, ⌥↑/⌥↓ set the volume) |
| C | Show / hide subtitles |
| ⇧C | Next subtitles (files beside the video first, or the video's own: Settings › General) |
| V, ⇧V | Show / hide the controls; pin them so they stay up |
| ⌘O, ⇧⌘O, ⌥R | Open, add a subtitle file, open the most recent video (press ⌥R again for the one before it, back through Open Recent and the web videos you watched) |
| ⇧⌘N, ⌘T, ⌘Y | New audio recording; trim and split it |
| B | Next audio track |
| J / K, ⇧J | Audio earlier / later by 0.1 s; reset |
| G / H, ⇧G | Subtitles earlier / later by 0.1 s; reset |
| = / −, 0 | Subtitles larger / smaller; default size |
| ⌘→ / ⌘← | Next / previous chapter |
| P | Save a screenshot |
| ⇧⌘S | Save the video as… (a copy, or converted to H.265) |
| ⌘E, ⇧⌘E | Edit an audio file; export it as M4A, MP3, Ogg or WAV |
| ⇧L, ⇧A | Loop; A-B loop (set A, set B, clear; A and B show as red lines on the seek bar) |
| ⌥P, ⌥A | Picture in Picture; AirPlay |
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

FFWD bundles [FFmpeg](https://ffmpeg.org) 9.0.2 (libavformat, libavcodec, libavutil, libswscale, libswresample), unmodified, under the [LGPL v2.1 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html). It is built without any GPL, version-3 or nonfree parts by `Tools/build-ffmpeg.sh`, limited to the demuxers and decoders FFWD needs, and shipped as separate dynamic libraries. Its source tarball is on the [Third-party source](https://github.com/Mstormer/FFWD/releases/tag/third-party-source) release. The license text, build configuration and notice are in Help › Open-Source Licenses and the About box. FFmpeg is a trademark of Fabrice Bellard.

MP3 files are saved with the [LAME](https://lame.sourceforge.io) encoder 4.0 (libmp3lame, encoder only), unmodified, under the [LGPL v2 or later](https://www.gnu.org/licenses/old-licenses/lgpl-2.0.html). `Tools/build-lame.sh` builds it and it ships as its own dynamic library; its source tarball is on the same Third-party source release.

AV1 on Macs without an AV1 hardware decoder is decoded by [dav1d](https://code.videolan.org/videolan/dav1d) 1.5.5 (libdav1d, library only), unmodified, under the [BSD 2-Clause licence](https://opensource.org/license/bsd-2-clause). `Tools/build-dav1d.sh` builds it, FFmpeg loads it, and it ships as its own dynamic library; its source tarball is on the same Third-party source release.

Updates use [Sparkle](https://sparkle-project.org) 2.10.1 (MIT licence), unmodified, in `Contents/Frameworks`; `Tools/fetch-sparkle.sh` fetches it by a pinned SHA-256. The licence is in Help › Open-Source Licenses.
