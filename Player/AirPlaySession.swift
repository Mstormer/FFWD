import Foundation

/// What the app asks a stream to be. `audio`: the track to send; `from`: where it will start, in film time; `convert`: don't copy, the
/// copy has failed; `small`: 1080p at most, this Mac couldn't keep up.
struct AirOptions { var audio: Int?; var texts: [AirText] = []; var from = 0.0; var convert = false; var small = false }

/// A file being sent to a TV: the stream made from it and the server that hands it out. AVPlayerPlayback holds it for as long
/// as its player has the stream as its item; when that goes, nothing is left listening.
final class AirPlaySession {
    let stream: AirStream
    private let server: AirPlayServer
    private var activity: NSObjectProtocol?
    var master: URL { server.address.appendingPathComponent("master.m3u8") }
    /// Harnesses never listen on the network.
    static var loopbackOnly = Bundle.main.bundleIdentifier == nil
    static let live = Locked(0)                        // servers up now (harnesses check it returns to 0)
    enum Failure: Error { case cancelled, unreadable, noNetwork, message(String /* localized */) }

    private init(_ s: AirStream, _ v: AirPlayServer) {
        stream = s; server = v; Self.live.mutate { $0 += 1 }
        // no App Nap while the TV is fetching from us; display and idle sleep are StayAwake's
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Sending a video with AirPlay")
    }

    /// Makes a picture a TV plays from any source: from which item time first, and at most 1080p or not.
    typealias Converter = (_ source: AirSource, _ from: Double, _ small: Bool, _ stop: Locked<Bool>) -> Result<AirMaker, Failure>
    /// nil (harnesses): what a TV can't play as it is gets refused in words. (`AirPlayPlan.canConvert`)
    static var converter: Converter? = conversion
    /// `AirConvert`.
    static let conversion: Converter = { source, from, small, stop in
        AirConvert.make(source, from: from, small: small, stop: stop).map { $0 as AirMaker }.mapError { f in
            switch f {
            case .cancelled: return .cancelled
            case .unreadable: return .unreadable
            case .tooSlow: return .message(L("This Mac can't convert this video fast enough for AirPlay"))
            case .noEncoder: return .message(L("AirPlay can't send this video yet"))
            }
        }
    }

    /// Reads the whole index (about a second for a 20 GB film on this Mac's disk), so never on the main thread.
    static func make(_ url: URL, _ o: AirOptions, stop: Locked<Bool>) async -> Result<AirPlaySession, Failure> {
        // (a queue's thread, not one of the few that every async function shares: a network can hold it for a minute)
        await withCheckedContinuation { c in DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: made(url, o, stop: stop)) } }
    }
    private static func made(_ url: URL, _ o: AirOptions, stop: Locked<Bool>) -> Result<AirPlaySession, Failure> {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let s: AirStream
        switch stream(url, o, stop: stop) {
        case .success(let made): s = made
        case .failure(let f): return .failure(stop.value ? .cancelled : f)
        }
        guard !stop.value else { s.close(); return .failure(.cancelled) }
        guard let v = AirPlayServer(loopbackOnly: loopbackOnly, respond: { [weak s] in s?.respond($0) }) else { s.close(); return .failure(.noNetwork) }
        Trace.log("airplay session ready after \((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000) ms at \(v.address.host ?? "?"):\(v.address.port ?? 0)")
        let session = AirPlaySession(s, v)
        if stop.value { session.end(); return .failure(.cancelled) }
        return .success(session)
    }

    /// The source and the maker for a file, and the stream of the two. Blocks, for a conversion about a second and more.
    static func stream(_ url: URL, _ o: AirOptions, stop: Locked<Bool>) -> Result<AirStream, Failure> {
        if o.convert, converter == nil { return .failure(.message(L("AirPlay can't send this video yet"))) }
        let source: AirSource, plan: AirPlayPlan
        if url.isFileURL, let m = AirMKVTable(url: url) {
            source = m
            let p = AirPlayPlan.plan(tracks: m.file.tracks, timecodeScale: m.file.timecodeScale)
            // interlaced Matroska is still copied while nothing can convert it; its headers don't say, so a few pictures are decoded
            plan = p == .copy && AirPlayPlan.canConvert && m.video.codec == .h264 && AirFFSource.describe(url)?.interlaced == true ? .convert : p
        } else {
            switch AirFFSource.open(url, copying: !o.convert, stop: stop) {
            case .success(let f):
                source = f
                plan = AirPlayPlan.plan(f.video, container: f.container, remote: !url.isFileURL)
            case .failure(.cancelled): return .failure(.cancelled)
            case .failure(.noSeekIndex): return .failure(.message(L("This file has no seek index, so AirPlay can't send it from the web")))
            case .failure(.brokenTiming): return .failure(.message(L("This recording's timing is broken, so AirPlay can't send it yet")))
            case .failure(.unreadable): return .failure(.unreadable)
            }
        }
        func fail(_ f: Failure) -> Result<AirStream, Failure> { source.close(); return .failure(f) }
        if case .no(let why) = plan { return fail(.message(why)) }
        guard !stop.value else { return fail(.cancelled) }
        var maker: AirMaker?
        if !o.convert, plan == .copy { maker = AirCopy(source) }
        if maker == nil {
            guard url.isFileURL else { return fail(.message(L("AirPlay can't send this kind of video from the web yet"))) }
            guard let converter else { return fail(.message(L("AirPlay can't send this video yet"))) }
            switch converter(source, max(0, min(source.duration, o.from - (source.first - source.zero))), o.small, stop) {
            case .success(let m): maker = m
            case .failure(let f): return fail(f)
            }
        }
        guard let maker else { return fail(.unreadable) }
        // It reads every track's first sound. From an address that can wait for a minute, so there it goes on by itself once nobody waits
        // any more, and closes what it made (as `AirFFSource.open` does).
        var assembled: AirStream?
        if url.isFileURL { assembled = AirStream(source: source, maker: maker, audio: o.audio, texts: o.texts) } else {
            let done = DispatchSemaphore(value: 0), box = Locked<(left: Bool, stream: AirStream?)>((false, nil))
            DispatchQueue.global(qos: .userInitiated).async {
                let s = AirStream(source: source, maker: maker, audio: o.audio, texts: o.texts)
                if box.mutate({ $0.stream = s; return $0.left }) { s?.close() }
                done.signal()
            }
            while done.wait(timeout: .now() + 0.05) == .timedOut {
                guard stop.value else { continue }
                box.mutate { $0.left = true; return $0.stream }?.close()
                maker.close()
                return fail(.cancelled)
            }
            assembled = box.value.stream
        }
        guard let s = assembled else { maker.close(); return fail(.unreadable) }
        if !o.small { maker.onSlow = { [weak s] in s?.slow() } }          // smaller than small there isn't
        return .success(s)
    }

    private let ended = Locked(false)
    /// Safe twice, from any thread.
    func end() {
        guard ended.mutate({ let was = $0; $0 = true; return !was }) else { return }
        server.stop(); stream.close()
        if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
        Self.live.mutate { $0 -= 1 }
        Trace.log("airplay session ended")
    }
    deinit { end() }
}
