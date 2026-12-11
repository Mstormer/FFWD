# FFWD roadmap

Planned work that is agreed but not started. Each item has enough to pick it up cold.

## Next major version

### HDR tone mapping choice (owner approved 2026-12-11, for the next major version)

**Why.** A user compared HDR MKV frames (Interstellar UHD remux) in IINA, Movist Pro, Optimus Player and FFWD. Released FFWD looked flat and grey because of a tagging bug. That was fixed 2026-12-11: `MKVCodecs.hevcColour` reads PQ/HLG tags from the HEVC parameter sets when the MKV header lacks them, and `CALayer.allowHDR()` is in `Codecs.swift`. Since the fix FFWD matches Apple's own rendering, like Movist and Optimus. IINA still looks richer, because mpv tone-maps HDR to SDR itself with a curve that lifts mid-tones and keeps saturation. People like that look.

**What to build.** A setting with four choices, on Settings › General or a new Video page. Each change shows a HUD badge (house rule). The setting is stored in defaults and applies live to the open video.

| Choice | Effect | How |
|---|---|---|
| HDR (default) | Full extra brightness on HDR screens; macOS maps the rest | `preferredDynamicRange = .high` (today's behaviour) |
| Limited HDR | Highlights held back, easier in a dark room | `.constrainedHigh` |
| SDR | Mapped into normal brightness, as on an SDR screen | `.standard` |
| Vivid (like IINA) | FFWD tone-maps each frame itself with an mpv-style curve to the display's peak (SDR on SDR screens) | GPU pass, see below |

The first three are cheap, about an hour:
- Set the property on every video layer: `NativePlayback.display`, `FFPlayback.display`, `PlayerView.scrubLayer`. All go through `allowHDR()` in `Codecs.swift`; turn that into `apply(mode)`.
- AVPlayer's layer gets the matching setting too.
- `preferredDynamicRange` is macOS 26+. On 14–25 fall back to `wantsExtendedDynamicRangeContent` (on for HDR, off for SDR). Constrained has no older equivalent, so hide that choice before 26.

**Vivid** is a few days of work:
- **Decode:** decode to pixel buffers instead of handing compressed samples to `AVSampleBufferDisplayLayer`. The scrub engine (`Engine.swift`) already decodes with VideoToolbox; FFmpeg pictures are pixel buffers already.
- **Tone map:** run a GPU tone map on each frame. Core Image (`CIFilter` chain, or `CIImage` with `.toneMapHeadroom` on macOS 15+) or a small Metal shader: PQ/HLG → linear → BT.2390 EETF or Hable/Mobius as mpv does → BT.709 gamut map → gamma.
- **Display:** enqueue the SDR result tagged BT.709, at the same pace through the existing synchronizer.
- **Only HDR is touched:** SDR video bypasses all of this.

**What IINA really does** (checked 2026-12-11 against IINA 1.5.2's source, `iina/VideoView.swift`, which is the version installed here). Defaults are `enableHdrSupport` true and `enableToneMapping` true.
- **On an EDR (HDR) display:**
  - It sets the video layer to `wantsExtendedDynamicRangeContent` with the `itur_2100_PQ` colour space, and sets mpv to `target-trc=pq`.
  - It also has mpv tone-map to `target-peak` = the display's own peak (`NonReferencePeakHDRLuminance` from CoreDisplay; about 1600 nits on a MacBook Pro XDR), with `tone-mapping=auto`.
  - So mpv's curve shapes the picture and macOS has nothing left to compress.
- **On an SDR display:** mpv tone-maps to SDR itself.
- **For Vivid this means:** on HDR screens, tone-map to the display's peak and output PQ/EDR, not plain SDR. Use `NSScreen.maximumPotentialExtendedDynamicRangeColorComponentValue` (public) × reference white, rather than IINA's private CoreDisplay call.

**Match IINA by measurement, not by eye:**
- Render the same frames in IINA (mpv defaults: `tone-mapping=auto`, which is bt.2390 or spline depending on the version; check `mpv --list-options` in the installed IINA) and in FFWD.
- Compare mid-grey, skin-tone and highlight patches. The clips are the generated HDR10/HLG test clips (smptehdbars; recipe in the scratch `make.sh`, worth moving into `Bench/make-hdr.sh`), plus a real film frame.
- `Bench/hdrtest` already captures and samples the bars per backend.

**Costs and risks:**
- GPU per frame at 4K60; measure with `Bench/perftest play`.
- Scrubbing must stay smooth: the scrub layer needs the same pass.
- Screenshots should apply the chosen look.
- Memory for intermediate textures.
- Dolby Vision profile 5 needs its own colour reshaping and would be wrong under Vivid; leave P5 on the system path.

**Done when:**
- All four choices switch live on HDR10, HLG, HDR10+ and DV 8.1, in MP4/MKV/TS.
- SDR files are unchanged (colortest still passes).
- Vivid's patches land close to IINA's on the test clips.
- perftest shows acceptable GPU/CPU at 4K60.
- README and Help say what each choice does.

**Open questions for the owner:** the exact menu names, whether Vivid becomes the default on SDR screens, and whether it needs a strength slider.
