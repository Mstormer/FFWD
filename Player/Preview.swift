import AppKit
import VideoToolbox

/// Pictures for the seek bar's preview bubble; the Int is a key for the picture (same key, same picture).
protocol PreviewSource: AnyObject {
    var spacing: Double { get set }
    func request(seconds: Double, _ done: @escaping (CGImage, Int) -> Void)
}

/// Small pictures for the timeline preview, decoded by VideoToolbox straight to thumbnail size.
/// While the pointer is on the bar, up to `cap` pictures spread evenly over the video are decoded ahead on one session,
/// nearest the pointer first, in two passes: keyframes (one decode each), then pictures between keyframes, but only
/// in groups longer than `longGroup` (a picture there needs every one before it in its group, so the group is run
/// through, non-pictures skipped). Each move shows the decoded picture nearest the pointer at once; a keyframe under
/// the pointer not decoded yet goes first.
/// Owner, 2026-12-10: the picture should follow the pointer 50+ times a second, with the lowest memory and CPU. A clip
/// with a keyframe every 10 s (DJI_0856-h265: 74 s, 8 keyframes) gave 8 pictures, 2-4 changes a second; with 1 s
/// keyframes, keyframes alone suffice and running through groups only cost decoder memory. Runs are queued
/// `runLength` at a time without waiting (300 4K HEVC samples: 408 ms, against 2.5 s one by one with pictures).
/// No pause while the video plays: measured with a stand-in player decoding the same 4K H.264 clip at 2.4x on its own
/// session, 1-4 % of its pictures were late while hovering, against 2-5 % with no hovering (a 40 ms pause between runs
/// starved the preview to 2 changes a second on 10 s keyframes and protected nothing).
/// The session goes after 4 idle seconds, the pictures two minutes after the last hover.
final class Thumbnailer: PreviewSource {
    private let index: MediaIndex
    private let size: (w: Int, h: Int)
    private let q = DispatchQueue(label: "ffwd.thumbs", qos: .userInitiated)
    private static let cap = 240                    // pictures decoded ahead: ~80 MB at 384x216, one per ~4 pt of a wide bar
    private static let longGroup = 2.0              // seconds between keyframes above which in-between pictures are decoded
    private static let runLength = 8
    // all below on q
    private var session: VTDecompressionSession?
    private var cache: [Int: CGImage] = [:]          // by decode index
    private var order: [Int] = []                    // cached keyframes that are not targets, least recently used first
    private var wanted: Int?                         // keyframe under the pointer, not decoded yet
    private var busy = false
    private var idle: DispatchWorkItem?
    private var pos = -1                             // the pointer's frame, in display order
    private var lastAsk = 0.0
    private var reply: ((CGImage, Int) -> Void)?
    private var shown = -1
    private var gop = -1, nextD = -1, endD = -1      // the group being run through: its keyframe, next and last sample
    private var done = Set<Int>()                    // groups run through
    /// Display position of each decode index.
    private lazy var rank: [Int32] = {
        var r = [Int32](repeating: 0, count: index.samples.count)
        for (i, d) in index.byPTS.enumerated() { r[Int(d)] = Int32(i) }
        return r
    }()
    /// The pictures decoded ahead (decode indices): `cap` evenly spaced in display order (or every frame), each moved to
    /// its keyframe when that group is short. Keyframe targets are `keys`; the rest are grouped in `groups`.
    private lazy var plan: (keys: [Int], groups: [Int: Int], all: Set<Int>) = {
        let n = index.byPTS.count, syncs = index.samples.indices.filter { Int(index.syncOf[$0]) == $0 }
        var span: [Int: Double] = [:]                // group length in seconds, by keyframe
        let byTime = syncs.sorted { index.seconds($0) < index.seconds($1) }
        for (i, k) in byTime.enumerated() {
            span[k] = (i + 1 < byTime.count ? index.seconds(byTime[i + 1]) : index.duration) - index.seconds(k)
        }
        let picks = n <= Self.cap ? (0..<n).map { Int(index.byPTS[$0]) } : (0..<Self.cap).map { Int(index.byPTS[$0 * (n - 1) / (Self.cap - 1)]) }
        var all = Set<Int>(), keys = Set<Int>(), groups: [Int: Int] = [:]
        for d in picks {
            let k = Int(index.syncOf[d])
            if d == k || (span[k] ?? 0) <= Self.longGroup { all.insert(k); keys.insert(k) }
            else { all.insert(d); keys.insert(k); all.insert(k); groups[k] = max(groups[k] ?? d, d) }
        }
        return (Array(keys), groups, all)
    }()
    /// Seconds to leave between decodes (while the main picture is being dragged, so the two decoders
    /// don't compete for the hardware). Nothing is decoded ahead while it is set.
    var spacing: Double = 0

    init(index: MediaIndex, width: Int = 384) {
        self.index = index
        let d = CMVideoFormatDescriptionGetDimensions(index.format)
        let w = min(width, Int(d.width))
        size = (w & ~1, (w * Int(d.height) / max(1, Int(d.width))) & ~1)
    }

    deinit { if let session { VTDecompressionSessionInvalidate(session) } }

    func request(seconds: Double, _ done: @escaping (CGImage, Int) -> Void) { request(frame: index.frame(at: seconds), done) }

    /// The decoded picture nearest `frame` at once, on the main thread, and nearer ones as they are decoded.
    func request(frame d: Int, _ done: @escaping (CGImage, Int) -> Void) {
        let d = max(0, min(d, index.samples.count - 1))
        q.async { [self] in
            lastAsk = CACurrentMediaTime(); pos = Int(rank[d]); reply = done
            offer()
            let k = Int(index.syncOf[d])
            wanted = cache[k] == nil ? k : nil
            if !busy { busy = true; q.async { [self] in step() } }
        }
    }

    /// Hands over the decoded picture nearest the pointer, if it isn't the one showing.
    private func offer() {
        var best = -1, dist = Int.max
        for k in cache.keys { let x = abs(Int(rank[k]) - pos); if x < dist { dist = x; best = k } }
        guard best >= 0, best != shown, let img = cache[best], let reply else { return }
        shown = best
        DispatchQueue.main.async { reply(img, best) }
    }

    private func step() {
        if let k = wanted {
            wanted = nil
            keyframe(k)
            if !plan.all.contains(k) { order.removeAll { $0 == k }; order.append(k); while order.count > 24 { cache[order.removeFirst()] = nil } }
            return again(spacing)
        }
        // ahead: only while the pointer is on the bar (asked in the last 0.6 s) and nothing is being dragged
        guard spacing == 0, CACurrentMediaTime() - lastAsk < 0.6 else { busy = false; scheduleIdle(); return }
        if let k = nearest(plan.keys.filter { cache[$0] == nil }) { keyframe(k); return again(0) }
        if gop < 0 || nextD > endD {
            if gop >= 0 { done.insert(gop) }
            guard let g = nearestGroup() else { gop = -1; busy = false; scheduleIdle(); return }
            gop = g; nextD = g; endD = plan.groups[g]!
        }
        run()
        offer()
        again(0)
    }

    private func again(_ gap: Double) {
        if gap > 0 { q.asyncAfter(deadline: .now() + gap) { [self] in step() } } else { q.async { [self] in step() } }
    }

    private func nearest(_ ds: [Int]) -> Int? { ds.min { abs(Int(rank[$0]) - pos) < abs(Int(rank[$1]) - pos) } }

    /// The group not yet run through whose pictures are nearest the pointer.
    private func nearestGroup() -> Int? {
        var best: Int?, dist = Int.max
        for (k, last) in plan.groups where !done.contains(k) {
            let a = Int(rank[k]), b = Int(rank[last])
            let x = pos < a ? a - pos : pos > b ? pos - b : 0
            if x < dist { dist = x; best = k }
        }
        return best
    }

    /// Decodes keyframe `k` alone. It resets the session's references, so a group being run through starts again.
    private func keyframe(_ k: Int) {
        if gop >= 0 && nextD > gop { nextD = gop }
        if let img = decode([k]).first?.1 { cache[k] = img; offer() }
    }

    /// Runs the current group on from `nextD`, `runLength` samples; a failure starts the group again.
    private func run() {
        let end = min(nextD + Self.runLength, endD + 1)
        let r = nextD..<end
        nextD = end
        if session == nil && r.lowerBound != gop { nextD = gop; return }       // the references went with the session
        for (d, img) in decode(Array(r)) { cache[d] = img }
    }

    /// Decodes `ds` in order on the session, queued without waiting, then waits for all; returns the planned pictures
    /// (and a lone keyframe's). Pictures are made only for those. A failed decode drops the session; a group being run
    /// through then starts again from its keyframe.
    private func decode(_ ds: [Int]) -> [(Int, CGImage)] {
        if session == nil { session = makeSession() }
        guard let s = session else { return [] }
        final class Box { var out: [(Int, CGImage)] = []; var failed = false; let lock = NSLock() }
        let box = Box(), lone = ds.count == 1
        for d in ds {
            guard let sb = index.sampleBuffer(d) else { continue }
            let want = lone || (plan.all.contains(d) && cache[d] == nil)
            var flags: VTDecodeFrameFlags = [._EnableAsynchronousDecompression]
            if !want { flags.insert(._DoNotOutputFrame) }
            // -17694: a picture that can't decode from its keyframe (an open group's leading pictures); the session is fine
            let st = VTDecompressionSessionDecodeFrame(s, sampleBuffer: sb, flags: flags, infoFlagsOut: nil) { status, _, image, _, _ in
                if status != noErr && status != kVTVideoDecoderReferenceMissingErr { box.lock.lock(); box.failed = true; box.lock.unlock(); return }
                guard want, status == noErr, let image else { return }
                var img: CGImage?
                VTCreateCGImageFromCVPixelBuffer(image, options: nil, imageOut: &img)
                if let img { box.lock.lock(); box.out.append((d, img)); box.lock.unlock() }
            }
            if st != noErr && st != kVTVideoDecoderReferenceMissingErr { box.lock.lock(); box.failed = true; box.lock.unlock(); break }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(s)
        if box.failed { VTDecompressionSessionInvalidate(s); session = nil; if gop >= 0 { nextD = gop } }
        return box.out
    }

    private func makeSession() -> VTDecompressionSession? {
        let spec = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary
        let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                     kCVPixelBufferWidthKey: size.w, kCVPixelBufferHeightKey: size.h,
                     kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        var s: VTDecompressionSession?
        VTDecompressionSessionCreate(allocator: nil, formatDescription: index.format, decoderSpecification: spec,
                                     imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &s)
        return s
    }

    private func scheduleIdle() {
        idle?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, !self.busy else { return }
            if let s = self.session { VTDecompressionSessionInvalidate(s) }
            self.session = nil
            if self.gop >= 0 { self.nextD = self.gop }                         // the references are gone
            if CACurrentMediaTime() - self.lastAsk > 120 { self.cache = [:]; self.order = []; self.done = []; self.gop = -1; self.shown = -1 }
            else { self.q.asyncAfter(deadline: .now() + 30) { [weak self] in self?.scheduleIdle() } }
        }
        idle = w
        q.asyncAfter(deadline: .now() + 4, execute: w)
    }
}

/// The picture and time shown above the seek bar while hovering or dragging on it.
final class PreviewBubble: NSView {
    private let picture = CALayer()
    private let label = NSTextField(labelWithString: "0:00")
    var aspect: CGFloat = 16 / 9 { didSet { needsLayout = true } }
    static let width: CGFloat = 192

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.08, alpha: 0.92).cgColor
        layer?.cornerRadius = 7
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.25).cgColor
        layer?.masksToBounds = true
        picture.contentsGravity = .resizeAspectFill
        picture.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(picture)
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        addSubview(label)
        alphaValue = 0
        setAccessibilityElement(false)              // the seek bar already speaks the time
    }
    required init?(coder: NSCoder) { fatalError() }

    var height: CGFloat { (Self.width / aspect).rounded() + 22 }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.frame = NSRect(x: 0, y: 22, width: bounds.width, height: bounds.height - 22)
        picture.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
        label.frame = NSRect(x: 0, y: 3, width: bounds.width, height: 16)
    }

    func setTime(_ text: String) { if label.stringValue != text { label.stringValue = text } }

    func setPicture(_ img: CGImage?, key: Int) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        picture.contents = img
        CATransaction.commit()
    }

    func show(_ on: Bool) {
        guard on != (alphaValue > 0) else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = on ? 0.08 : 0.12; animator().alphaValue = on ? 1 : 0 }
    }
}

/// Hover pictures of a file whose track says to show it turned (iPhone portrait video): the decoder's pictures are the file's
/// own, so they are turned here (issue 22).
final class TurnedPreview: PreviewSource {
    private let base: PreviewSource, turn: CGImagePropertyOrientation
    private static let ctx = CIContext(options: [.cacheIntermediates: false])
    init(_ base: PreviewSource, _ turn: CGImagePropertyOrientation) { self.base = base; self.turn = turn }
    var spacing: Double { get { base.spacing } set { base.spacing = newValue } }
    func request(seconds: Double, _ done: @escaping (CGImage, Int) -> Void) {
        base.request(seconds: seconds) { [turn] img, n in
            let ci = CIImage(cgImage: img).oriented(turn)
            done(Self.ctx.createCGImage(ci, from: ci.extent) ?? img, n)
        }
    }
    /// nil for no turn; only quarter turns (what cameras write), mirrored ones included
    static func orientation(_ t: CGAffineTransform) -> CGImagePropertyOrientation? {
        let a = Int(t.a.rounded()), b = Int(t.b.rounded()), c = Int(t.c.rounded()), d = Int(t.d.rounded())
        switch (a, b, c, d) {
        case (1, 0, 0, 1): return nil
        case (0, 1, -1, 0): return .right
        case (-1, 0, 0, -1): return .down
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, 1): return .upMirrored
        case (1, 0, 0, -1): return .downMirrored
        case (0, 1, 1, 0): return .leftMirrored
        case (0, -1, -1, 0): return .rightMirrored
        default: return nil
        }
    }
}
