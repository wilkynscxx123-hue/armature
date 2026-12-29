import Accelerate
import Foundation

/// Sound processing on whole clips. The results are cached, so playback only has to add them up.
enum SoundFX {
    static func process(_ l: [Float], _ r: [Float], _ fx: AudioFX) -> ([Float], [Float]) {
        var l = l, r = r
        if fx.denoise > 0 { (l, r) = denoise(l, r, fx.denoise) }
        var bands: [Biquad] = zip([60.0, 230, 910, 3600, 14000], fx.eq).filter { $0.1 != 0 }.map { .peak($0.0, $0.1, 0.9) }
        if fx.voice > 0 { bands += [.highPass(90), .peak(280, -3 * fx.voice, 1), .peak(3200, 5 * fx.voice, 0.8)] }
        for b in bands { b.run(&l); b.run(&r) }
        if fx.voice > 0 { compress(&l, &r, fx.voice) }
        if fx.echo > 0 { echo(&l, fx); echo(&r, fx) }
        if fx.reverb > 0 { l = reverb(l, fx.reverb, spread: 0); r = reverb(r, fx.reverb, spread: 23) }
        return (l, r)
    }

    struct Biquad {
        var b0, b1, b2, a1, a2: Double
        static func peak(_ f: Double, _ db: Double, _ q: Double) -> Biquad {
            let a = pow(10, db / 40), w = 2 * .pi * f / PCM.rate, s = sin(w) / (2 * q), c = cos(w), n = 1 + s / a
            return Biquad(b0: (1 + s * a) / n, b1: -2 * c / n, b2: (1 - s * a) / n, a1: -2 * c / n, a2: (1 - s / a) / n)
        }
        static func highPass(_ f: Double) -> Biquad {
            let w = 2 * .pi * f / PCM.rate, s = sin(w) / 1.4142, c = cos(w), n = 1 + s
            return Biquad(b0: (1 + c) / 2 / n, b1: -(1 + c) / n, b2: (1 + c) / 2 / n, a1: -2 * c / n, a2: (1 - s) / n)
        }
        func run(_ x: inout [Float]) {
            guard !x.isEmpty, let setup = vDSP_biquad_CreateSetup([b0, b1, b2, a1, a2], 1) else { return }
            defer { vDSP_biquad_DestroySetup(setup) }
            var state = [Float](repeating: 0, count: 4)
            let input = x
            vDSP_biquad(setup, &state, input, 1, &x, 1, vDSP_Length(x.count))
        }
    }

    private static func compress(_ l: inout [Float], _ r: inout [Float], _ amount: Double) {
        var level: Float = 0
        let attack: Float = 0.01, release: Float = 0.0004, limit: Float = 0.12, power = Float(0.55 * amount), lift = Float(1 + 0.9 * amount)
        l.withUnsafeMutableBufferPointer { l in r.withUnsafeMutableBufferPointer { r in
            for i in 0..<l.count {
                let x = max(abs(l[i]), abs(r[i]))
                level += (x - level) * (x > level ? attack : release)
                let g = (level > limit ? powf(limit / level, power) : 1) * lift
                l[i] = max(-1, min(1, l[i] * g)); r[i] = max(-1, min(1, r[i] * g))
            }
        } }
    }

    private static func echo(_ x: inout [Float], _ fx: AudioFX) {
        let d = max(1, Int(fx.echoTime * PCM.rate)), k = Float(min(0.85, fx.echo * 0.7))
        x.withUnsafeMutableBufferPointer { x in
            guard x.count > d else { return }
            for i in d..<x.count { x[i] += x[i - d] * k }
            for i in 0..<x.count { x[i] = max(-1, min(1, x[i])) }
        }
    }

    /// Eight combs and four all-passes, after Schroeder and Moorer.
    private static func reverb(_ x: [Float], _ amount: Double, spread: Int) -> [Float] {
        let room = Float(0.72 + 0.24 * amount), damp: Float = 0.25
        var wet = [Float](repeating: 0, count: x.count)
        for base in [1215, 1293, 1390, 1476, 1548, 1623, 1695, 1760] {
            let n = base + spread
            var line = [Float](repeating: 0, count: n), low: Float = 0, p = 0
            x.withUnsafeBufferPointer { x in wet.withUnsafeMutableBufferPointer { wet in line.withUnsafeMutableBufferPointer { line in
                for i in 0..<x.count {
                    let y = line[p]
                    low = y * (1 - damp) + low * damp
                    line[p] = x[i] * 0.03 + low * room
                    wet[i] += y
                    p += 1; if p == n { p = 0 }
                }
            } } }
        }
        for base in [605, 480, 371, 245] {
            let n = base + spread
            var line = [Float](repeating: 0, count: n), p = 0
            wet.withUnsafeMutableBufferPointer { wet in line.withUnsafeMutableBufferPointer { line in
                for i in 0..<wet.count {
                    let y = line[p], v = wet[i]
                    line[p] = v + y * 0.5
                    wet[i] = y - v
                    p += 1; if p == n { p = 0 }
                }
            } }
        }
        let k = Float(amount) * 2.2, dry = Float(1 - amount * 0.4)
        return zip(x, wet).map { max(-1, min(1, $0 * dry + $1 * k)) }
    }

    /// Learns the steady noise in each frequency from the quietest moments, then turns down whatever is no louder than that.
    static func denoise(_ l: [Float], _ r: [Float], _ amount: Double) -> ([Float], [Float]) {
        let n = 1024, hop = 256
        guard l.count > n * 4, let f = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD), let b = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .INVERSE) else { return (l, r) }
        defer { vDSP_DFT_DestroySetup(f); vDSP_DFT_DestroySetup(b) }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let blocks = (l.count - n) / hop + 1
        // Left travels as the real part and right as the imaginary part, so one transform does both.
        func forward(_ k: Int, _ re: inout [Float], _ im: inout [Float]) {
            let at = k * hop
            let a = vDSP.multiply(window, l[at..<(at + n)]), c = vDSP.multiply(window, r[at..<(at + n)])
            vDSP_DFT_Execute(f, a, c, &re, &im)
        }
        var re = [Float](repeating: 0, count: n), im = re
        let looks = min(blocks, 400), half = n / 2 + 1
        var seen = [[Float]](repeating: [], count: half)
        for k in 0..<looks {
            forward(k * blocks / looks, &re, &im)
            for i in 0..<half { let j = (n - i) % n; seen[i].append(sqrt(re[i] * re[i] + im[i] * im[i] + re[j] * re[j] + im[j] * im[j])) }
        }
        let floor = seen.map { $0.sorted()[looks / 6] * 1.9 }
        var ol = [Float](repeating: 0, count: l.count), or = ol, gain = [Float](repeating: 1, count: half), ore = re, oim = im
        let least = Float(1 - amount * 0.97), scale = Float(1) / Float(n) / 1.5
        for k in 0..<blocks {
            forward(k, &re, &im)
            for i in 0..<half {
                let j = (n - i) % n, m = sqrt(re[i] * re[i] + im[i] * im[i] + re[j] * re[j] + im[j] * im[j])
                let want = max(least, 1 - Float(amount) * min(1, floor[i] / max(m, 1e-9)))
                gain[i] += (want - gain[i]) * (want > gain[i] ? 0.7 : 0.25)
                re[i] *= gain[i]; im[i] *= gain[i]
                if j != i { re[j] *= gain[i]; im[j] *= gain[i] }
            }
            vDSP_DFT_Execute(b, re, im, &ore, &oim)
            let at = k * hop
            for i in 0..<n { let w = window[i] * scale; ol[at + i] += ore[i] * w; or[at + i] += oim[i] * w }
        }
        return (ol, or)
    }

    /// Plays `count` samples of a clip whose source position is `position(sample)`. Overlapping grains follow the speed curve while each
    /// grain keeps its own pitch; `pitch` is a playback rate for the grains.
    static func stretch(_ s: UnsafeBufferPointer<Float>, frames: Int, count: Int, pitch: Double, position: (Int) -> Double) -> ([Float], [Float]) {
        let hop = 960, size = hop * 2, reach = 420
        var l = [Float](repeating: 0, count: count + size), r = l
        func read(_ p: Double, _ ch: Int) -> Float {
            let i = Int(p.rounded(.down))
            guard i >= 0, i + 1 < frames else { return 0 }
            let f = Float(p - Double(i))
            return s[i * 2 + ch] * (1 - f) + s[i * 2 + 2 + ch] * f
        }
        var before: Double?
        for g in 0...(count / hop + 1) {
            let centre = g * hop
            let want = position(min(centre, count))
            let rate = position(min(centre + hop, count)) < want ? -pitch : pitch
            var start = want - Double(hop) * rate
            if let b = before {
                // Line the grain up with how the last one would have gone on, or the overlap would sound hollow.
                let natural = b + Double(hop) * rate
                var best = -Float.infinity, shift = 0
                for d in stride(from: -reach, through: reach, by: 6) {
                    var c: Float = 0, e: Float = 1e-6
                    for i in stride(from: 0, to: hop, by: 12) {
                        let x = read(natural + Double(i) * rate, 0), y = read(start + Double(d + i) * rate, 0)
                        c += x * y; e += y * y
                    }
                    let score = c / sqrt(e)
                    if score > best { best = score; shift = d }
                }
                start += Double(shift) * rate
            }
            before = start
            for i in 0..<size {
                let at = centre - hop + i
                guard at >= 0, at < count else { continue }
                let w = Float(0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(size))), p = start + Double(i) * rate
                l[at] += read(p, 0) * w; r[at] += read(p, 1) * w
            }
        }
        l.removeLast(size); r.removeLast(size)
        return (l, r)
    }
}
