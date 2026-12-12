import AppKit
import CoreImage
import CoreVideo
import Metal
import VideoToolbox

/// How HDR (PQ, HLG) video meets the screen (owner asked 2026-12-11, two choices). Default: macOS maps it, with the
/// display's extra brightness (`allowHDR`). Vivid: FFWD tone-maps each picture itself the way mpv/IINA do (BT.2390 EETF to
/// the display's peak, PQ out on an EDR screen; to SDR white, BT.1886 out on an SDR one), which lifts mid-tones and keeps
/// colour. SDR video is never touched. Stored in defaults (`hdrMode`), applied live (`changed`).
enum HDRMode: Int {
    case standard = 0, vivid = 1
    static let key = "hdrMode"
    static let changed = Notification.Name("FFWDHDRModeChanged")
    private static let cur = Locked(HDRMode(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .standard)
    /// Read on the decode threads; set on main.
    static var current: HDRMode {
        get { cur.value }
        set {
            guard newValue != cur.value else { return }
            cur.value = newValue
            if !forTest { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
    /// A harness sets this so its choice never reaches the app's own defaults.
    static var forTest = false
    var title: String { self == .vivid ? L("HDR: Vivid") : L("HDR: Default") }
    /// For standard video: the mode alone (Vivid changes its curve too, so it still applies).
    var plainTitle: String { self == .vivid ? L("Vivid") : L("Default") }
}

/// Pictures handed to the display layers, and how many arrived after their time (perftest; off unless a harness sets `on`).
enum FrameStats {
    static var on = false
    static let counts = Locked((queued: 0, late: 0))
    static func note(late: Bool) { guard on else { return }; var c = counts.value; c.queued += 1; if late { c.late += 1 }; counts.value = c }
}

/// The tone map pass. One per caller (each decode thread has its own texture cache and pool); the Metal pipeline is shared.
final class VividRenderer {
    /// What the pass maps to. `peak` in nits; `edr` false means SDR out (BT.709, SDR white = 203 nits as in mpv).
    struct Target: Equatable { var edr: Bool; var peak: Double }
    /// The screen the video is on, set from main (`update(for:)`); a harness can pin it with `pinned`.
    private static let target = Locked(Target(edr: false, peak: 203))
    static var pinned: Target?
    static var current: Target { pinned ?? target.value }
    /// macOS gives the screen's headroom over SDR white (16 on a MacBook Pro XDR); with SDR white at 100 nits, as Apple's
    /// own figures put it (1600 nits on that screen), that is the peak IINA reads from CoreDisplay.
    static func update(for screen: NSScreen?) {
        let h = Double((screen ?? NSScreen.main)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1)
        target.value = h > 1.5 ? Target(edr: true, peak: max(203, 100 * h)) : Target(edr: false, peak: 203)
    }
    /// A pass out of one of the decode paths last handed out (the bars a harness reads).
    static var probe: ((CVPixelBuffer, CVPixelBuffer) -> Void)?

    private static let shared: (MTLDevice, MTLCommandQueue, MTLComputePipelineState)? = {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue(),
              let lib = try? d.makeLibrary(source: shader, options: nil), let f = lib.makeFunction(name: "vivid"),
              let p = try? d.makeComputePipelineState(function: f) else { return nil }
        return (d, q, p)
    }()

    private var cache: CVMetalTextureCache?
    private var pool: CVPixelBufferPool?, plainPool: CVPixelBufferPool?
    private var poolKey = (0, 0), plainKey = (0, 0)
    private var transfer: VTPixelTransferSession?
    deinit { if let transfer { VTPixelTransferSessionInvalidate(transfer) }; if let rawTransfer { VTPixelTransferSessionInvalidate(rawTransfer) } }

    private static func makePool(_ w: Int, _ h: Int) -> CVPixelBufferPool? {
        let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                     kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                     kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                     kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary, attrs, &p)
        return p
    }

    /// VideoToolbox hands out 10-bit pictures in Apple's compressed layout ('&xv0'), which Metal can't read: unpacked first
    /// (a hardware copy), so the decoder itself is the same in both modes.
    private func plain(_ px: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        if plainPool == nil || plainKey != (w, h) { plainPool = Self.makePool(w, h); plainKey = (w, h) }
        if transfer == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer) }
        var o: CVPixelBuffer?
        guard let plainPool, let transfer, CVPixelBufferPoolCreatePixelBuffer(nil, plainPool, &o) == kCVReturnSuccess, let out = o,
              VTPixelTransferSessionTransferImage(transfer, from: px, to: out) == noErr else { return nil }
        return out
    }

    init() {}

    // MARK: ProRes RAW
    /// ProRes RAW decodes to scene-linear BT.2020 light with highlights far above white (about 15× on the FX6 sample). Shown
    /// as it was, everything came out about 1.55× brighter than QuickTime and 42 % of the bright sky clipped. Apple's own tone
    /// map (CIToneMapHeadroom) from a fixed headroom of 16 to white matched QuickTime within about 3 % on the same frame
    /// (owner 2026-12-12). Fixed, not measured per picture, so brightness never pumps and paused and playing pictures agree.
    /// In every HDR mode: QuickTime and Final Cut Pro show RAW this way.
    static let rawHeadroom: Float = 16
    /// A harness's A/B switch: the picture as decoded, for timing against the tone-mapped one.
    private var rawPool: CVPixelBufferPool?, rawKey = (0, 0)
    private var halfPool: CVPixelBufferPool?, halfKey = (0, 0), rawTransfer: VTPixelTransferSession?
    private func halfFloat(_ px: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        if halfPool == nil || halfKey != (w, h) {
            let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_64RGBAHalf, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                         kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
            halfPool = nil; CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary, attrs, &halfPool); halfKey = (w, h)
        }
        if rawTransfer == nil { VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &rawTransfer) }
        var o: CVPixelBuffer?
        guard let halfPool, let rawTransfer, CVPixelBufferPoolCreatePixelBuffer(nil, halfPool, &o) == kCVReturnSuccess, let out = o,
              VTPixelTransferSessionTransferImage(rawTransfer, from: px, to: out) == noErr else { Trace.log("raw: half-float copy failed"); return nil }
        CVBufferPropagateAttachments(px, out)
        return out
    }
    static func isSceneLinear(_ px: CVPixelBuffer) -> Bool {
        (CVBufferCopyAttachment(px, kCVImageBufferTransferFunctionKey, nil) as? String) == (kCVImageBufferTransferFunction_Linear as String)
    }
    /// Apple's curve (CIToneMapHeadroom, 16 to 1) sampled once on a grey ramp, as linear light out per linear light in (0…16).
    /// Applied on the GPU to a mix of each pixel's brightest channel (75 %) and its luminance (25 %), colour scaled alike: on the
    /// FX6 frame that matched Core Image's own result within 2.5 of 255 levels on 99 % of pixels (10 at worst, saturated highlights),
    /// at a fraction of its cost (Core Image took 3–4 ms a 4K picture, too slow at 120 pictures a second; owner 2026-12-12)
    private static let rawLUT: [Float] = {
        let n = 4096, lin = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        var ramp = [Float](); ramp.reserveCapacity(n * 4)
        for k in 0..<n { let v = Float(k) / Float(n - 1) * rawHeadroom; ramp += [v, v, v, 1] }
        let img = CIImage(bitmapData: Data(bytes: ramp, count: ramp.count * 4), bytesPerRow: n * 16, size: CGSize(width: n, height: 1), format: .RGBAf, colorSpace: lin)
        guard let f = CIFilter(name: "CIToneMapHeadroom", parameters: [kCIInputImageKey: img, "inputSourceHeadroom": rawHeadroom, "inputTargetHeadroom": Float(1)])?.outputImage
        else { return (0..<n).map { min(1, Float($0) / Float(n - 1) * rawHeadroom) } }
        var out = [Float](repeating: 0, count: n * 4)
        CIContext(options: [.workingColorSpace: lin]).render(f, toBitmap: &out, rowBytes: n * 16, bounds: img.extent, format: .RGBAf, colorSpace: lin)
        return (0..<n).map { max(0, out[$0 * 4]) }
    }()
    private static let rawPipe: MTLComputePipelineState? = {
        guard let d = shared?.0, let lib = try? d.makeLibrary(source: rawShader, options: nil), let f = lib.makeFunction(name: "rawtm") else { return nil }
        return try? d.makeComputePipelineState(function: f)
    }()
    private static let rawLUTBuffer: MTLBuffer? = shared?.0.makeBuffer(bytes: rawLUT, length: rawLUT.count * 4)
    private func rawToneMap(_ raw: CVPixelBuffer) -> CVPixelBuffer? {
        // the decoder hands half-float RGBA (asked for in makeSession); anything else (its own sensor layout) is converted first
        guard let px = CVPixelBufferGetPixelFormatType(raw) == kCVPixelFormatType_64RGBAHalf ? raw : halfFloat(raw), let (dev, queue, _) = Self.shared,
              let pipe = Self.rawPipe, let lut = Self.rawLUTBuffer else { return nil }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        if cache == nil { CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache) }
        if rawPool == nil || rawKey != (w, h) {
            let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
                         kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary
            rawPool = nil; CVPixelBufferPoolCreate(nil, [kCVPixelBufferPoolMinimumBufferCountKey: 3] as CFDictionary, attrs, &rawPool); rawKey = (w, h)
        }
        var o: CVPixelBuffer?, ti: CVMetalTexture?, to: CVMetalTexture?
        guard let cache, let rawPool, CVPixelBufferPoolCreatePixelBuffer(nil, rawPool, &o) == kCVReturnSuccess, let out = o else { return nil }
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, px, nil, .rgba16Float, w, h, 0, &ti)
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, out, nil, .bgra8Unorm, w, h, 0, &to)
        guard let ti, let to, let a = CVMetalTextureGetTexture(ti), let b = CVMetalTextureGetTexture(to),
              let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return nil }
        var scale = Float(Self.rawLUT.count - 1) / Self.rawHeadroom
        enc.setComputePipelineState(pipe)
        enc.setTextures([a, b], range: 0..<2)
        enc.setBuffer(lut, offset: 0, index: 0)
        enc.setBytes(&scale, length: 4, index: 1)
        enc.dispatchThreadgroups(MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }
        for k in [kCVImageBufferPixelAspectRatioKey, kCVImageBufferCleanApertureKey] {
            if let v = CVBufferCopyAttachment(px, k, nil) { CVBufferSetAttachment(out, k, v, .shouldPropagate) }
        }
        CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return out
    }
    private static let rawShader = """
    #include <metal_stdlib>
    using namespace metal;
    float enc(float v) { return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1.0 / 2.4) - 0.055; }
    kernel void rawtm(texture2d<float, access::read> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
                      constant float* lut [[buffer(0)]], constant float& scale [[buffer(1)]], uint2 g [[thread_position_in_grid]]) {
        if (g.x >= dst.get_width() || g.y >= dst.get_height()) return;
        float3 c = src.read(g).rgb;                                 // scene-linear BT.2020
        c = max(float3(1.6605 * c.r - 0.5876 * c.g - 0.0728 * c.b, -0.1246 * c.r + 1.1329 * c.g - 0.0083 * c.b,
                       -0.0182 * c.r - 0.1006 * c.g + 1.1187 * c.b), 0.0);   // to linear BT.709
        float n = 0.75 * max(c.r, max(c.g, c.b)) + 0.25 * dot(c, float3(0.2126, 0.7152, 0.0722));
        float x = clamp(n * scale, 0.0, 4095.0); uint i = uint(x); float f = x - float(i);
        float t = mix(lut[i], lut[min(i + 1, 4095u)], f);
        c = n > 0.0 ? min(c * (t / n), 1.0) : float3(0.0);
        dst.write(float4(enc(c.r), enc(c.g), enc(c.b), 1.0), g);
    }
    """
    static func isHDR(_ px: CVPixelBuffer) -> Bool { transfer(px) != nil }
    /// Standard video in Vivid: shown with the 2.4 curve (BT.1886, the TV and film standard) instead of Default's 2.2, so
    /// shadows and mid-tones sit lower and colour reads richer, as IINA shows it (owner's drone clip: IINA 7 to 9 levels
    /// darker across the picture, same hues). Only the tags change, no pixels. The picture's original tags are kept under
    /// `origKey`, so a picture cached in Vivid (the scrub engine's) shows as Default again after a switch back.
    private static let origKey = "FFWDOriginalTransfer" as CFString
    /// BT.709 primaries, D65, a pure 2.4 power curve.
    private static let bt1886: CGColorSpace = CGColorSpace(calibratedRGBWhitePoint: [0.9505, 1.0, 1.089], blackPoint: nil, gamma: [2.4, 2.4, 2.4],
        matrix: [0.4124, 0.2126, 0.0193, 0.3576, 0.7152, 0.1192, 0.1805, 0.0722, 0.9505]) ?? CGColorSpace(name: CGColorSpace.itur_709)!
    static func richSDR(_ px: CVPixelBuffer, _ on: Bool) {
        let t = CVBufferCopyAttachment(px, kCVImageBufferTransferFunctionKey, nil) as? String
        let saved = CVBufferCopyAttachment(px, origKey, nil) as? [String: Any]
        if on {
            guard saved == nil, let t, transfer(px) == nil else { return }
            var keep: [String: Any] = ["t": t]
            if let g = CVBufferCopyAttachment(px, kCVImageBufferGammaLevelKey, nil) { keep["g"] = g }
            if let c = CVBufferCopyAttachment(px, kCVImageBufferCGColorSpaceKey, nil) { keep["c"] = c }
            CVBufferSetAttachment(px, origKey, keep as CFDictionary, .shouldNotPropagate)
            CVBufferSetAttachment(px, kCVImageBufferCGColorSpaceKey, bt1886, .shouldPropagate)   // the colour space wins over the tags (see `map`)
            CVBufferSetAttachment(px, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_UseGamma, .shouldPropagate)
            CVBufferSetAttachment(px, kCVImageBufferGammaLevelKey, 2.4 as CFNumber, .shouldPropagate)
        } else if let saved, let ot = saved["t"] {
            CVBufferSetAttachment(px, kCVImageBufferTransferFunctionKey, ot as CFTypeRef, .shouldPropagate)
            if let g = saved["g"] { CVBufferSetAttachment(px, kCVImageBufferGammaLevelKey, g as CFTypeRef, .shouldPropagate) } else { CVBufferRemoveAttachment(px, kCVImageBufferGammaLevelKey) }
            if let c = saved["c"] { CVBufferSetAttachment(px, kCVImageBufferCGColorSpaceKey, c as CFTypeRef, .shouldPropagate) } else { CVBufferRemoveAttachment(px, kCVImageBufferCGColorSpaceKey) }
            CVBufferRemoveAttachment(px, origKey)
        }
    }

    private static func transfer(_ px: CVPixelBuffer) -> Int32? {
        guard let t = CVBufferCopyAttachment(px, kCVImageBufferTransferFunctionKey, nil) as? String else { return nil }
        if t == kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String { return 0 }
        if t == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String { return 1 }
        return nil
    }

    /// The picture to show: `px` itself unless the mode is Vivid and `px` is PQ or HLG. Waits for the GPU (call it off main).
    func process(_ px: CVPixelBuffer, to forced: Target? = nil) -> CVPixelBuffer {
        if forced == nil, Self.isSceneLinear(px), let out = rawToneMap(px) { return out }
        if forced == nil { Self.richSDR(px, HDRMode.current == .vivid) }
        guard forced != nil || HDRMode.current == .vivid, let trc = Self.transfer(px) else { return px }
        guard let out = map(px, trc: trc, to: forced ?? Self.current) else { return px }
        Self.probe?(px, out)
        return out
    }

    private struct Params {
        var inScale: Float, full: Int32, kr: Float, kb: Float, trc: Int32, srcPeak: Float, dstPeak: Float, outPQ: Int32
    }

    private func map(_ px: CVPixelBuffer, trc: Int32, to t: Target) -> CVPixelBuffer? {
        guard let (dev, queue, pipe) = Self.shared else { return nil }
        var src = px, fmt = CVPixelBufferGetPixelFormatType(px)
        let ten: Bool
        switch fmt {
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: ten = true
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: ten = false
        case kCVPixelFormatType_Lossless_420YpCbCr10PackedBiPlanarVideoRange, kCVPixelFormatType_Lossy_420YpCbCr10PackedBiPlanarVideoRange,
             kCVPixelFormatType_Lossless_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_Lossy_420YpCbCr8BiPlanarVideoRange:
            guard let p = plain(px) else { return nil }
            src = p; fmt = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange; ten = true
        default: return nil                                       // 4:2:2, 4:4:4, packed: left to macOS
        }
        let full = fmt == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange || fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px)
        if cache == nil { CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache) }
        if pool == nil || poolKey != (w, h) { pool = Self.makePool(w, h); poolKey = (w, h) }
        var o: CVPixelBuffer?
        guard let cache, let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &o) == kCVReturnSuccess, let out = o else { return nil }
        func tex(_ b: CVPixelBuffer, _ plane: Int, _ f: MTLPixelFormat) -> CVMetalTexture? {
            var t: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, b, nil, f, CVPixelBufferGetWidthOfPlane(b, plane), CVPixelBufferGetHeightOfPlane(b, plane), plane, &t)
            return t
        }
        guard let sy = tex(src, 0, ten ? .r16Unorm : .r8Unorm), let sc = tex(src, 1, ten ? .rg16Unorm : .rg8Unorm),
              let dy = tex(out, 0, .r16Unorm), let dc = tex(out, 1, .rg16Unorm),
              let a = CVMetalTextureGetTexture(sy), let b = CVMetalTextureGetTexture(sc),
              let c = CVMetalTextureGetTexture(dy), let d = CVMetalTextureGetTexture(dc),
              let cb = queue.makeCommandBuffer(), let enc = cb.makeComputeCommandEncoder() else { return nil }
        let m = CVBufferCopyAttachment(px, kCVImageBufferYCbCrMatrixKey, nil) as? String
        let bt709 = m == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String
        var p = Params(inScale: ten ? 65535.0 / 64 : 255 * 4, full: full ? 1 : 0, kr: bt709 ? 0.2126 : 0.2627, kb: bt709 ? 0.0722 : 0.0593,
                       trc: trc, srcPeak: Float(Self.sourcePeak(px, trc: trc)), dstPeak: Float(t.edr ? t.peak : 203), outPQ: t.edr ? 1 : 0)
        enc.setComputePipelineState(pipe)
        enc.setTextures([a, b, c, d], range: 0..<4)
        enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 0)
        let cw = d.width, ch = d.height
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        enc.dispatchThreadgroups(MTLSize(width: (cw + 15) / 16, height: (ch + 15) / 16, depth: 1), threadsPerThreadgroup: tg)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }
        // the source's shape, then the new colour tags (only these: VideoToolbox's pictures also carry a CGColorSpace, which wins over the tags)
        for k in [kCVImageBufferPixelAspectRatioKey, kCVImageBufferCleanApertureKey, kCVImageBufferFieldCountKey, kCVImageBufferFieldDetailKey] {
            if let v = CVBufferCopyAttachment(px, k, nil) { CVBufferSetAttachment(out, k, v, .shouldPropagate) }
        }
        if t.edr {
            CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
            // already within the screen's peak: say so, so macOS has nothing left to compress
            var cll = [UInt8](repeating: 0, count: 4)
            let n = UInt16(min(65535, t.peak.rounded()))
            cll[0] = UInt8(n >> 8); cll[1] = UInt8(n & 0xFF); cll[2] = cll[0]; cll[3] = cll[1]
            CVBufferSetAttachment(out, kCVImageBufferContentLightLevelInfoKey, Data(cll) as CFData, .shouldPropagate)
        } else {
            // BT.1886-encoded values meant for the display's own curve: tagged sRGB, which macOS passes through (see DisplayTone)
            CVBufferSetAttachment(out, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(out, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
            CVBufferSetAttachment(out, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        }
        return out
    }

    /// The brightest the source gets, in nits: its content light level (MaxCLL), else its mastering display's peak, else 1000
    /// (HLG's nominal peak; HDR10 without metadata is usually graded to 1000).
    static func sourcePeak(_ px: CVPixelBuffer, trc: Int32) -> Double {
        if trc == 1 { return 1000 }
        if let d = CVBufferCopyAttachment(px, kCVImageBufferContentLightLevelInfoKey, nil) as? Data, d.count >= 2 {
            let v = Double(UInt16(d[d.startIndex]) << 8 | UInt16(d[d.startIndex + 1]))
            if v >= 100 { return min(10000, v) }
        }
        if let d = CVBufferCopyAttachment(px, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data, d.count >= 24 {
            let b = [UInt8](d)
            let v = Double(UInt32(b[16]) << 24 | UInt32(b[17]) << 16 | UInt32(b[18]) << 8 | UInt32(b[19])) / 10000
            if v >= 100 { return min(10000, v) }
        }
        return 1000
    }

    /// One thread per chroma sample (a 2×2 block of luma). In: Y'CbCr, PQ or HLG. Linear light in nits (HLG through its
    /// 1000-nit OOTF), luminance tone-mapped with BT.2390's EETF in PQ space (mpv's default curve), colour scaled with it so
    /// saturation holds, then anything over the peak or outside the output gamut pulled toward grey at the same luminance.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct P { float inScale; int full; float kr; float kb; int trc; float srcPeak; float dstPeak; int outPQ; };
    constant float m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    float pqToNits(float e) { float p = pow(max(e, 0.0), 1.0 / m2); return 10000.0 * pow(max(p - c1, 0.0) / (c2 - c3 * p), 1.0 / m1); }
    float nitsToPQ(float n) { float y = pow(clamp(n / 10000.0, 0.0, 1.0), m1); return pow((c1 + c2 * y) / (1.0 + c3 * y), m2); }
    float hlgInv(float e) { const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
        return e <= 0.5 ? e * e / 3.0 : (exp((e - c) / a) + b) / 12.0; }
    float eetf(float nits, float src, float dst) {
        if (dst >= src) return nits;
        float sp = nitsToPQ(src), x = nitsToPQ(nits) / sp, ml = nitsToPQ(dst) / sp, ks = 1.5 * ml - 0.5;
        if (x > ks) { float t = (min(x, 1.0) - ks) / (1.0 - ks), t2 = t * t, t3 = t2 * t;
            x = (2 * t3 - 3 * t2 + 1) * ks + (t3 - 2 * t2 + t) * (1 - ks) + (-2 * t3 + 3 * t2) * ml; }
        return pqToNits(x * sp);
    }
    float3 pull(float3 c, float y, float hi) {          // toward grey at luminance y until within [0, hi]
        float k = 1.0, mx = max(c.r, max(c.g, c.b)), mn = min(c.r, min(c.g, c.b));
        if (mx > hi && mx > y) k = min(k, (hi - y) / (mx - y));
        if (mn < 0.0 && y > mn) k = min(k, y / (y - mn));
        return y + (c - y) * clamp(k, 0.0, 1.0);
    }
    kernel void vivid(texture2d<float, access::read> sy [[texture(0)]], texture2d<float, access::sample> sc [[texture(1)]],
                      texture2d<float, access::write> dy [[texture(2)]], texture2d<float, access::write> dc [[texture(3)]],
                      constant P& p [[buffer(0)]], uint2 g [[thread_position_in_grid]]) {
        if (g.x >= dc.get_width() || g.y >= dc.get_height()) return;
        constexpr sampler lin(coord::normalized, filter::linear, address::clamp_to_edge);
        uint W = sy.get_width(), H = sy.get_height();
        float kr = p.kr, kb = p.kb, kg = 1.0 - kr - kb;
        float3x3 to709 = float3x3(float3(1.6605, -0.1246, -0.0182), float3(-0.5876, 1.1329, -0.1006), float3(-0.0728, -0.0083, 1.1187));
        float2 csum = 0.0; float n = 0.0;
        for (uint j = 0; j < 2; j++) for (uint i = 0; i < 2; i++) {
            uint2 q = uint2(g.x * 2 + i, g.y * 2 + j);
            if (q.x >= W || q.y >= H) continue;
            float yc = sy.read(q).r * p.inScale;
            float2 cc = sc.sample(lin, (float2(q) + 0.5) / float2(W, H)).rg * p.inScale;
            float Y = p.full ? yc / 1023.0 : (yc - 64.0) / 876.0;
            float2 C = p.full ? (cc - 512.0) / 1023.0 : (cc - 512.0) / 896.0;
            float3 e = float3(Y + 2 * (1 - kr) * C.y, 0, Y + 2 * (1 - kb) * C.x);
            e.g = (Y - kr * e.r - kb * e.b) / kg;
            e = clamp(e, 0.0, 1.0);
            float3 l;                                       // BT.2020 linear, nits
            if (p.trc == 0) l = float3(pqToNits(e.r), pqToNits(e.g), pqToNits(e.b));
            else { float3 s = float3(hlgInv(e.r), hlgInv(e.g), hlgInv(e.b));
                   float ys = dot(s, float3(0.2627, 0.6780, 0.0593)); l = 1000.0 * pow(max(ys, 1e-6), 0.2) * s; }
            float lum = dot(l, float3(0.2627, 0.6780, 0.0593));
            float to = eetf(lum, p.srcPeak, p.dstPeak);
            l *= lum > 1e-6 ? to / lum : 0.0;
            float3 o; float okr, okb;
            if (p.outPQ) { l = pull(l, to, p.dstPeak); o = float3(nitsToPQ(l.r), nitsToPQ(l.g), nitsToPQ(l.b)); okr = 0.2627; okb = 0.0593; }
            else { float3 s = to709 * (l / 203.0); s = pull(s, min(to / 203.0, 1.0), 1.0); o = pow(clamp(s, 0.0, 1.0), 1.0 / 2.4); okr = 0.2126; okb = 0.0722; }
            float oy = okr * o.r + (1 - okr - okb) * o.g + okb * o.b;
            dy.write(float4((64.0 + 876.0 * oy) * 64.0 / 65535.0), q);
            csum += float2((o.b - oy) / (2 * (1 - okb)), (o.r - oy) / (2 * (1 - okr))); n += 1.0;
        }
        float2 oc = csum / max(n, 1.0);
        dc.write(float4((512.0 + 896.0 * oc) * 64.0 / 65535.0, 0, 0), g);
    }
    """
}
