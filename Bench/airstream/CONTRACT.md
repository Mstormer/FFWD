# AirPlay streams: the shared contract

AirPlay hands the file to Apple's AVPlayer, which can't open Matroska and many other files. So while such a file is on AirPlay, FFWD
serves it from the Mac as live-made HLS (fragmented MP4), and AVPlayer plays that address; the TV fetches the pieces from the Mac.

    file -> AirSource (AirMKVTable | AirFFSource) -> one AirMaker (AirCopy | AirConvert) -> AirStream (playlists, sound, clock) + AirSubtitles -> AirPlayServer

The declarations are in the sources (Player/AirSource.swift, AirMaker.swift, AirStream.swift, AirSubtitles.swift); what binds everyone:

- One stream has one maker. `piece(n, stop, out)`: AirCopy calls `out` once, a converter (`live`) every half second or so.
- Purity: whatever order pieces are asked for, piece n has the same pictures, times and parameter sets. Copied pieces and copied sound are
  byte-identical too. Encoded bytes may differ.
- Clock: t = FFWD film time; item = t - offset; media (inside the pieces) = item + lead. offset = source.first - source.zero, 0 for MKV on
  disk. lead is whole seconds and covers the deepest reordering. Only AirStream converts between them (`item(_:)`, `film(_:)`).
- `AirCopyTable`: all times are the container's own. `first` is the exact tick of the first shown picture (item time 0); `cuts[0].time` may
  differ from it. `bytes(ofPiece:)` counts what is sent: FragmentedMP4.overhead + 16 a picture + the pictures. Limits: `AirLimit`.
- For every n, the dts of a piece's first picture == dts + durations of the piece before.
- `respond(AirRequest) -> AirAnswer?`: nil is a 404. `.live` bodies return false when they failed or were stopped. `stop` turns true when
  the connection has gone. `fromHere`: the peer is this Mac, not the TV.
- A copy that meets something it can't carry fails with `.changed`; AirStream then calls `onTrouble(.convert)`, at most once.
- FRAME-RATE is always written (30 when unknown): AVPlayer refuses an HDR master without it (-1002).
- Paths: master.m3u8, v.m3u8, v.mp4, v12.m4s; sound a0.m3u8, a0.mp4, a0-12.m4s (surround s0…); text t0.m3u8, t0-12.vtt.
- `AirPlayPlan.canConvert` is false until `AirPlaySession.converter` is set (to `AirPlaySession.conversion`): `convert` then becomes `no(…)`
  in words, and `onTrouble` says `.fail` where it would say `.convert`.
- `AirPackets.until`: `next` gives false, reading no further, once nothing before it is left. Without it a silent track costs the whole film.
- `AirPackets.stop`: asked while a stretch is read, also one waiting for the network. `broken`: the last read failed or was stopped. Sound from
  a broken read is never sent or kept (it would be silence): the piece is a 404, and a later request reads again.
- `AirSoundTrack.delay` is 0 where packets carry the time of their own decoded sound (TS and most others). Copied sound sits on a grid
  counted from the track's first packets; each piece is read from a second before its start, so it is the same whatever came before.
  Gaps over 40 ms get silent frames. The rate of such a track is an estimate, on the high side.

Proven for the copy (Bench/airspike: 96 of 96 random seeks showed the exact frame, H.264 and HEVC open GOP with B-frames, in AVPlayer).
Pieces start at `MediaIndex.samples` with `sync` true, not at raw MKV keyframe flags or Cues, at least 4 s apart.

Server: `.live` bodies go out chunked, a chunk at a time as the client takes them. The connection is read while an answer is made: a client that
hangs up sets `stop` within a few ms (one that only half-closes along with its request still gets its answer). Range and HTTP/1.0 collect
the body first; HEAD doesn't make it. What fails before its first byte is a 404, later the connection ends without the last chunk.
