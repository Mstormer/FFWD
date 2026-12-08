import Accelerate
import Foundation

/// Takes the Mac's sound out of a microphone track that heard it from the speakers (a two-track recording made without
/// headphones). The Mac's side is known exactly, so how the room carried it into the microphone can be measured: per
/// stretch of about ten seconds, first how far apart the two tracks are (`lag`), then for every pitch how loud and how
/// late each speaker channel arrives (`h`, a least-squares fit over the stretch's overlapping windows, each explained from
/// the Mac's window at the same place and the ones beside it). That copy is then subtracted. In a simulated room this
/// takes out about 18 dB with a voice as loud as the Mac's sound and over 30 dB without one (measured 2026-12-07); a real
/// speaker also distorts, which no such fit can follow, so expect less. A voice in the microphone has nothing to do with the Mac's sound, so it averages out of the fit and stays.
/// Where the fit finds no trace of the Mac's sound (headphones), the stretch is left exactly as it was.
enum EchoRemover {
    static let n = 16384, hop = 4096, stretch = 112            // windows of 0.34 s, a quarter apart; about 9.6 s a stretch
    private static let lagN = 65536                            // lags up to ±0.68 s are found

    typealias Mono = (_ start: Int, _ count: Int) -> [Float]                   // silence outside the recording
    typealias Stereo = (_ start: Int, _ count: Int) -> ([Float], [Float])

    struct Plan {
        /// Per stretch: microphone frame i goes with the Mac's frame i + lag.
        var lags: [Int] = []
        /// Per stretch: for each pitch, for each tap left then right speaker, real then imaginary; empty leaves the stretch alone.
        var h: [[Float]] = []
        /// Per stretch: how much of the microphone's power the fit explains (0…1), for reports.
        var share: [Float] = []
        /// Per stretch, per pitch: how much of the Mac's power is still in the microphone after the subtraction (see `suppress`).
        var g: [[Float]] = []
        var changesNothing: Bool { h.allSatisfy(\.isEmpty) }
    }

    private final class DFT {
        let n: Int
        private let f: vDSP_DFT_Setup, b: vDSP_DFT_Setup
        private var zero: [Float]
        init(_ n: Int) { self.n = n; f = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD)!; b = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE)!; zero = [Float](repeating: 0, count: n) }
        deinit { vDSP_DFT_DestroySetup(f); vDSP_DFT_DestroySetup(b) }
        func forward(_ x: [Float], _ re: inout [Float], _ im: inout [Float]) { vDSP_DFT_Execute(f, x, zero, &re, &im) }
        func inverse(_ re: [Float], _ im: [Float], _ outRe: inout [Float], _ outIm: inout [Float]) { vDSP_DFT_Execute(b, re, im, &outRe, &outIm) }
    }

    private static func window(_ n: Int) -> [Float] { (0..<n).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / Float(n)) } }
    static func frames(_ length: Int) -> Int { length <= 0 ? 0 : (length + n - hop + hop - 1) / hop }
    private static func start(_ k: Int) -> Int { k * hop - (n - hop) }
    static func stretches(_ length: Int) -> Int { max(1, (frames(length) + stretch / 2) / stretch) }
    private static func stretchOf(_ k: Int, _ count: Int) -> Int { min(count - 1, k / stretch) }

    /// The lag at which the two tracks agree best over the frames `r` (nil: no clear agreement), and how clear it is.
    private static func lag(_ r: Range<Int>, mic: Mono, side: Stereo, dft: DFT, sum: inout ([Float], [Float])) -> Int? {
        let m = lagN, w = window(m)
        var re = [Float](repeating: 0, count: m), im = re, xr = re, xi = re, yr = re, yi = re
        var at = r.lowerBound
        while at < r.upperBound {
            var a = mic(at, m); let (l, rr) = side(at, m)
            var b = [Float](repeating: 0, count: m)
            vDSP_vadd(l, 1, rr, 1, &b, 1, vDSP_Length(m)); vDSP_vmul(a, 1, w, 1, &a, 1, vDSP_Length(m)); vDSP_vmul(b, 1, w, 1, &b, 1, vDSP_Length(m))
            dft.forward(a, &xr, &xi); dft.forward(b, &yr, &yi)
            for i in 0..<m {                                   // conj(X)·Y, each pitch counted alike (PHAT)
                let cr = xr[i] * yr[i] + xi[i] * yi[i], ci = xr[i] * yi[i] - xi[i] * yr[i], mag = (cr * cr + ci * ci).squareRoot()
                if mag > 1e-9 { re[i] += cr / mag; im[i] += ci / mag }
            }
            at += m / 2
        }
        vDSP_vadd(re, 1, sum.0, 1, &sum.0, 1, vDSP_Length(m)); vDSP_vadd(im, 1, sum.1, 1, &sum.1, 1, vDSP_Length(m))
        return peak(re, im, dft)
    }
    private static func peak(_ re: [Float], _ im: [Float], _ dft: DFT) -> Int? {
        let m = lagN
        var cr = [Float](repeating: 0, count: m), ci = cr
        dft.inverse(re, im, &cr, &ci)
        var best: Float = 0, at = vDSP_Length(0), rms: Float = 0
        vDSP_maxvi(cr, 1, &best, &at, vDSP_Length(m)); vDSP_rmsqv(cr, 1, &rms, vDSP_Length(m))
        guard rms > 0, best > 10 * rms else { return nil }
        return Int(at) > m / 2 ? Int(at) - m : Int(at)
    }

    /// Measures the recording: per stretch the lag and, per pitch, how the Mac's sound arrives in the microphone.
    static func plan(length: Int, mic: @escaping Mono, side: @escaping Stereo, lag known: Int? = nil) -> Plan {
        let count = frames(length), parts = stretches(length), half = n / 2 + 1
        guard count > 0 else { return Plan() }
        // the lags: each stretch's own where it is clear, else the whole recording's
        let big = DFT(lagN)
        var sum = ([Float](repeating: 0, count: lagN), [Float](repeating: 0, count: lagN)), own: [Int?] = []
        for s in 0..<parts {
            let lo = max(0, start(s * stretch)), hi = s == parts - 1 ? length : min(length, start((s + 1) * stretch) + n - hop)
            own.append(lag(lo..<max(lo + 1, hi), mic: mic, side: side, dft: big, sum: &sum))
        }
        if let known { own = own.map { _ in known } }
        guard let whole = known ?? peak(sum.0, sum.1, big) ?? own.compactMap({ $0 }).first else { return Plan(lags: [Int](repeating: 0, count: parts), h: [[Float]](repeating: [], count: parts), share: [Float](repeating: 0, count: parts)) }
        var lags: [Int] = []
        for s in 0..<parts {
            var v = own[s] ?? whole
            if let last = lags.last, abs(v - last) <= 8 { v = last }       // the same lag, heard a sample or two apart
            lags.append(v)
        }
        // the fit, from a stretch and its neighbours with the same lag
        let spectra = Spectra(mic: mic, side: side)
        var plan = Plan(lags: lags), stats: [Int: ([Float], Int)] = [:]
        let p = taps.count * 2, width = p * p * 2 + p * 2 + 1
        func measure(_ s: Int) -> ([Float], Int) {
            if let v = stats[s] { return v }
            var sum = [Float](repeating: 0, count: half * width), seen = 0
            for k in 0..<count where stretchOf(k, parts) == s {
                let x = spectra.frame(k, lag: lags[s])
                guard x.power > 1e-9 else { continue }             // the Mac played nothing here: the microphone's sound would only count against the fit
                seen += 1
                sum.withUnsafeMutableBufferPointer { q in
                    for b in 1..<half {
                        let o = b * width, mr = x.mr[b], mi = x.mi[b]
                        for i in 0..<p {
                            let ir = x.re[i][b], ii = x.im[i][b]
                            for j in 0..<p { let jr = x.re[j][b], ji = x.im[j][b]; q[o + (i * p + j) * 2] += ir * jr + ii * ji; q[o + (i * p + j) * 2 + 1] += ii * jr - ir * ji }      // Xi·conj(Xj)
                            q[o + p * p * 2 + i * 2] += mr * ir + mi * ii; q[o + p * p * 2 + i * 2 + 1] += mi * ir - mr * ii                                                       // M·conj(Xi)
                        }
                        q[o + width - 1] += mr * mr + mi * mi
                    }
                }
            }
            stats[s] = (sum, seen); return (sum, seen)
        }
        for s in 0..<parts {
            var (pool, windows) = measure(s)
            for t in [s - 1, s + 1] where t >= 0 && t < parts && lags[t] == lags[s] { let o = measure(t); vDSP_vadd(pool, 1, o.0, 1, &pool, 1, vDSP_Length(pool.count)); windows += o.1 }
            stats[s - 1] = nil
            let floor = min(0.5, Double(p) * 3 / max(1, Double(windows) / 2))      // what chance alone explains, three times over
            var h = [Float](repeating: 0, count: half * p * 2), explained = 0.0, total = 0.0
            var a = [Double](repeating: 0, count: p * (p + 1) * 2)                  // rows of [A | g], complex
            for b in 1..<half {
                let o = b * width, mm = Double(pool[o + width - 1])
                guard mm > 0 else { continue }
                for i in 0..<p {
                    for j in 0..<p { a[(i * (p + 1) + j) * 2] = Double(pool[o + (j * p + i) * 2]) * (i == j ? 1.001 : 1) + (i == j ? 1e-12 : 0); a[(i * (p + 1) + j) * 2 + 1] = Double(pool[o + (j * p + i) * 2 + 1]) }
                    a[(i * (p + 1) + p) * 2] = Double(pool[o + p * p * 2 + i * 2]); a[(i * (p + 1) + p) * 2 + 1] = Double(pool[o + p * p * 2 + i * 2 + 1])
                }
                guard let x = solve(&a, p) else { continue }
                var part = 0.0
                for i in 0..<p { part += x[i * 2] * Double(pool[o + p * p * 2 + i * 2]) + x[i * 2 + 1] * Double(pool[o + p * p * 2 + i * 2 + 1]) }
                part = max(0, min(1, part / mm))                                    // how much of this pitch is the Mac's sound
                let keep = min(1, max(0, (part - floor) / floor))                   // all of it once it is plainly more than chance
                for i in 0..<p * 2 { h[b * p * 2 + i] = Float(x[i] * keep) }
                explained += part * keep * mm; total += mm
            }
            let share = total > 0 ? explained / total : 0
            plan.share.append(Float(share))
            guard share > 0.01 else { plan.h.append([]); plan.g.append([]); continue }   // under a hundredth: nothing of the Mac's sound is in there
            plan.h.append(h)
            // what the subtraction leaves: per pitch, how the power left in the microphone goes up and down with the Mac's power
            var sxy = [Double](repeating: 0, count: half), sx = sxy, sy = sxy, sxx = sxy, syy = sxy, used = 0.0
            var er = [Float](repeating: 0, count: half), ei = er
            for k in 0..<count where stretchOf(k, parts) == s && start(k) >= 0 && start(k) + n <= length {     // whole windows only: at the ends both sounds fade in together
                let x = spectra.frame(k, lag: lags[s])
                guard x.power > 1e-9 else { continue }
                residual(x, h, p, &er, &ei)
                let (pe, px) = powers(x, er, ei, p)
                used += 1
                for b in 0..<half { let a = Double(px[b]), c = Double(pe[b]); sxy[b] += a * c; sx[b] += a; sy[b] += c; sxx[b] += a * a; syy[b] += c * c }
            }
            var g = [Float](repeating: 0, count: half)
            if used > 8 {
                let chance = max(0.02, 4 / used)
                for b in 1..<half {
                    let vx = sxx[b] - sx[b] * sx[b] / used, vy = syy[b] - sy[b] * sy[b] / used, c = sxy[b] - sx[b] * sy[b] / used
                    guard vx > 0, vy > 0, c > 0, sx[b] > 0 else { continue }
                    let sure = min(1, max(0, (c * c / (vx * vy) - chance) / chance))      // only where what is left plainly rises and falls with the Mac's sound
                    g[b] = Float(min(c / vx * sure, sy[b] / sx[b]))                        // and never more than is left on average
                }
            }
            plan.g.append(g)
        }
        return plan
    }

    /// The second step, for what a straight copy can't follow (the speakers' own processing and distortion): where the
    /// Mac's sound is loud at a pitch at that moment, the microphone is turned down at that pitch by as much as the Mac's
    /// power predicts is left (`g`), twice over, to a twentieth at most. This also thins a voice that talks over the Mac's
    /// sound at the same pitches. Off: only the subtraction.
    static var suppress = true
    private static let over: Float = 2, least: Float = 0.05, spread = 8

    /// The microphone's window less the fitted copy of the Mac's sound, for the lower half of the pitches.
    private static func residual(_ x: Spectra.Frame, _ h: [Float], _ p: Int, _ er: inout [Float], _ ei: inout [Float]) {
        let half = n / 2 + 1
        h.withUnsafeBufferPointer { h in
            for b in 0..<half {
                var r = x.mr[b], i = x.mi[b]
                for j in 0..<p { let hr = h[(b * p + j) * 2], hi = h[(b * p + j) * 2 + 1]; r -= hr * x.re[j][b] - hi * x.im[j][b]; i -= hr * x.im[j][b] + hi * x.re[j][b] }
                er[b] = r; ei[b] = i
            }
        }
    }
    /// The power left and the Mac's power per pitch, each averaged over the pitches next to it (about ±23 Hz).
    private static func powers(_ x: Spectra.Frame, _ er: [Float], _ ei: [Float], _ p: Int) -> ([Float], [Float]) {
        let half = n / 2 + 1
        var pe = [Float](repeating: 0, count: half), px = pe
        for b in 0..<half { pe[b] = er[b] * er[b] + ei[b] * ei[b]; var v: Float = 0; for j in 0..<p { v += x.re[j][b] * x.re[j][b] + x.im[j][b] * x.im[j][b] }; px[b] = v }
        func smooth(_ a: [Float]) -> [Float] {
            var out = a, sum: Float = 0, lo = 0, hi = 0                             // the window is [lo, hi)
            for b in 0..<half {
                while hi < min(half, b + spread + 1) { sum += a[hi]; hi += 1 }
                while lo < b - spread { sum -= a[lo]; lo += 1 }
                out[b] = max(0, sum) / Float(hi - lo)
            }
            return out
        }
        return (smooth(pe), smooth(px))
    }

    /// Solves the p×p complex system in `a` (rows of p + 1 complex numbers, the last the right-hand side); nil if it has no clear answer.
    private static func solve(_ a: inout [Double], _ p: Int) -> [Double]? {
        let w = (p + 1) * 2
        for c in 0..<p {
            var best = c, size = 0.0
            for r in c..<p { let m = a[r * w + c * 2] * a[r * w + c * 2] + a[r * w + c * 2 + 1] * a[r * w + c * 2 + 1]; if m > size { size = m; best = r } }
            guard size > 1e-30 else { return nil }
            if best != c { for i in 0..<w { a.swapAt(c * w + i, best * w + i) } }
            let pr = a[c * w + c * 2], pi = a[c * w + c * 2 + 1]
            for r in c + 1..<p {
                let fr = (a[r * w + c * 2] * pr + a[r * w + c * 2 + 1] * pi) / size, fi = (a[r * w + c * 2 + 1] * pr - a[r * w + c * 2] * pi) / size
                guard fr != 0 || fi != 0 else { continue }
                for j in c...p { a[r * w + j * 2] -= fr * a[c * w + j * 2] - fi * a[c * w + j * 2 + 1]; a[r * w + j * 2 + 1] -= fr * a[c * w + j * 2 + 1] + fi * a[c * w + j * 2] }
            }
        }
        var x = [Double](repeating: 0, count: p * 2)
        for c in stride(from: p - 1, through: 0, by: -1) {
            var sr = a[c * w + p * 2], si = a[c * w + p * 2 + 1]
            for j in c + 1..<p { sr -= a[c * w + j * 2] * x[j * 2] - a[c * w + j * 2 + 1] * x[j * 2 + 1]; si -= a[c * w + j * 2] * x[j * 2 + 1] + a[c * w + j * 2 + 1] * x[j * 2] }
            let pr = a[c * w + c * 2], pi = a[c * w + c * 2 + 1], d = pr * pr + pi * pi
            x[c * 2] = (sr * pr + si * pi) / d; x[c * 2 + 1] = (si * pr - sr * pi) / d
        }
        return x
    }

    /// Which windows of the Mac's sound a window of the microphone is explained from: its own, the one before and the
    /// one after (sound that arrives late, off the walls, falls partly in the next window).
    static let taps = [0, -1, 1]

    /// The windows' spectra, each worked out once while it is needed.
    private final class Spectra {
        struct Frame { var mr: [Float], mi: [Float], re: [[Float]], im: [[Float]], power: Float }
        private let mic: Mono, side: Stereo, dft = DFT(EchoRemover.n), w = EchoRemover.window(EchoRemover.n)
        private var kept: [Int: ([Float], [Float], [Float], [Float], Float)] = [:], keptLag = Int.min
        init(mic: @escaping Mono, side: @escaping Stereo) { self.mic = mic; self.side = side }
        private func sideSpectrum(_ k: Int, _ lag: Int) -> ([Float], [Float], [Float], [Float], Float) {
            if lag != keptLag { kept.removeAll(); keptLag = lag }
            if let v = kept[k] { return v }
            let n = EchoRemover.n
            var (l, r) = side(EchoRemover.start(k) + lag, n)
            vDSP_vmul(l, 1, w, 1, &l, 1, vDSP_Length(n)); vDSP_vmul(r, 1, w, 1, &r, 1, vDSP_Length(n))
            var lr = [Float](repeating: 0, count: n), li = lr, rr = lr, ri = lr
            dft.forward(l, &lr, &li); dft.forward(r, &rr, &ri)
            for old in kept.keys where old < k - 4 { kept[old] = nil }
            var pl: Float = 0, pr: Float = 0
            vDSP_measqv(l, 1, &pl, vDSP_Length(n)); vDSP_measqv(r, 1, &pr, vDSP_Length(n))
            kept[k] = (lr, li, rr, ri, pl + pr); return kept[k]!
        }
        /// The microphone's window `k`, as it is and as a spectrum, with the Mac's windows that explain it.
        func frame(_ k: Int, lag: Int) -> Frame {
            let n = EchoRemover.n
            var m = mic(EchoRemover.start(k), n)
            vDSP_vmul(m, 1, w, 1, &m, 1, vDSP_Length(n))
            var f = Frame(mr: [Float](repeating: 0, count: n), mi: [Float](repeating: 0, count: n), re: [], im: [], power: 0)
            dft.forward(m, &f.mr, &f.mi)
            for t in EchoRemover.taps { let s = sideSpectrum(k + t, lag); f.re += [s.0, s.2]; f.im += [s.1, s.3]; f.power += s.4 }
            return f
        }
        func plain(_ k: Int) -> [Float] { let n = EchoRemover.n; var m = mic(EchoRemover.start(k), n); vDSP_vmul(m, 1, w, 1, &m, 1, vDSP_Length(n)); return m }
    }

    /// The microphone with the Mac's sound taken out, handed on in order a piece at a time (`length` frames in all).
    static func apply(_ plan: Plan, length: Int, mic: @escaping Mono, side: @escaping Stereo, write: ([Float]) -> Void) {
        let count = frames(length), parts = plan.h.count, half = n / 2 + 1, p = taps.count * 2
        guard count > 0, parts > 0 else { return }
        let dft = DFT(n), w = window(n), spectra = Spectra(mic: mic, side: side)
        var er = [Float](repeating: 0, count: n), ei = er, xr = er, xi = er, hr = [Float](repeating: 0, count: half), hi = hr
        var acc = [Float](repeating: 0, count: n), written = 0
        for k in 0..<count {
            let s = stretchOf(k, parts), at = start(k), h = plan.h[s]
            var m: [Float]
            if h.isEmpty { m = spectra.plain(k) } else {
                let x = spectra.frame(k, lag: plan.lags[s])
                residual(x, h, p, &hr, &hi)
                if suppress, s < plan.g.count, !plan.g[s].isEmpty {
                    let (pe, px) = powers(x, hr, hi, p), g = plan.g[s]
                    for b in 0..<half where pe[b] > 0 { let keep = max(least, (1 - over * g[b] * px[b] / pe[b]).squareRoot()); hr[b] *= keep; hi[b] *= keep }
                }
                for b in 0..<half { er[b] = hr[b]; ei[b] = hi[b]; if b > 0, b < n / 2 { er[n - b] = hr[b]; ei[n - b] = -hi[b] } }
                dft.inverse(er, ei, &xr, &xi)
                m = [Float](repeating: 0, count: n)
                var scale = 1 / Float(n)
                vDSP_vsmul(xr, 1, &scale, &m, 1, vDSP_Length(n))
            }
            vDSP_vmul(m, 1, w, 1, &m, 1, vDSP_Length(n))                        // the same window again: four overlapping squares add up to 1.5
            vDSP_vadd(acc, 1, m, 1, &acc, 1, vDSP_Length(n))
            if at >= 0, written < length {
                let take = min(hop, length - written)
                var piece = Array(acc[0..<take]), scale: Float = 1 / 1.5
                vDSP_vsmul(piece, 1, &scale, &piece, 1, vDSP_Length(take))
                write(piece); written += take
            }
            acc.removeFirst(hop); acc.append(contentsOf: [Float](repeating: 0, count: hop))
        }
    }
}
