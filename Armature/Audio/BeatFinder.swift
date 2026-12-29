import Accelerate

/// Finds the tempo and every beat. Onset strength, then the most regular tempo, then the best path through the onsets (Ellis, 2007).
enum BeatFinder {
    struct Result { var bpm: Double; var beats: [Double] }

    static func find(_ mono: [Float], rate: Double = PCM.rate) -> Result? {
        let n = 1024, hop = 480, fps = rate / Double(hop)
        guard mono.count > Int(rate * 3), let f = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(n), .FORWARD) else { return nil }
        defer { vDSP_DFT_DestroySetup(f) }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let zero = [Float](repeating: 0, count: n)
        var re = zero, im = zero, old = [Float](repeating: 0, count: 40), onset: [Double] = []
        // 40 bands, narrow at the bottom like hearing.
        let edges = (0...40).map { Int(pow(Double(n / 2 - 1), Double($0) / 40).rounded()) }
        for at in stride(from: 0, to: mono.count - n, by: hop) {
            vDSP_DFT_Execute(f, vDSP.multiply(window, mono[at..<(at + n)]), zero, &re, &im)
            var rise = 0.0
            for b in 0..<40 {
                var e: Float = 0
                for k in edges[b]...max(edges[b], edges[b + 1] - 1) { e += re[k] * re[k] + im[k] * im[k] }
                let v = log(1 + e * 10)
                rise += Double(max(0, v - old[b])); old[b] = v
            }
            onset.append(rise)
        }
        onset[0] = 0
        // Compare with the surroundings, so loud parts do not win over quiet ones.
        var smooth = onset, sum = 0.0
        let half = Int(fps * 0.5)
        var prefix = [0.0]; for v in onset { sum += v; prefix.append(sum) }
        for i in onset.indices { let a = max(0, i - half), b = min(onset.count, i + half); smooth[i] = max(0, onset[i] - (prefix[b] - prefix[a]) / Double(b - a)) }
        let power = sqrt(smooth.reduce(0) { $0 + $1 * $1 } / Double(smooth.count))
        guard power > 0.05 else { return nil }
        let x = smooth.map { $0 / power }

        func match(_ lag: Double) -> Double {
            let l = Int(lag), k = lag - Double(l)
            guard l + 1 < x.count else { return 0 }
            var s = 0.0
            for i in 0..<(x.count - l - 1) { s += x[i] * (x[i + l] * (1 - k) + x[i + l + 1] * k) }
            return s / Double(x.count - l - 1)
        }
        var best = (score: 0.0, lag: 0.0)
        for bpm in stride(from: 60.0, through: 200, by: 0.5) {
            let lag = 60 / bpm * fps
            // People tap near 120, so half and double tempo lose close calls.
            let prior = exp(-0.5 * pow(log2(bpm / 120) / 0.9, 2))
            let s = (match(lag) + 0.5 * match(lag * 2) + 0.25 * match(lag * 4)) * prior
            if s > best.score { best = (s, lag) }
        }
        guard best.score > 0.25 else { return nil }
        let period = best.lag
        var score = x, from = [Int](repeating: -1, count: x.count)
        for i in x.indices {
            var top = 0.0, at = -1
            for j in max(0, i - Int(period * 2))...max(0, i - max(1, Int(period / 2))) where j < i {
                let v = score[j] - 100 * pow(log(Double(i - j) / period), 2)
                if v > top { top = v; at = j }
            }
            score[i] = x[i] + top; from[i] = at
        }
        guard var i = score.indices.suffix(Int(period * 1.5)).max(by: { score[$0] < score[$1] }) else { return nil }
        var beats: [Double] = []
        while i >= 0 { beats.append((Double(i * hop) + Double(n) / 2) / rate); i = from[i] }
        beats.reverse()
        guard beats.count > 3 else { return nil }
        let gaps = zip(beats.dropFirst(), beats).map { $0 - $1 }.sorted()
        return Result(bpm: 60 / (gaps.reduce(0, +) / Double(gaps.count)), beats: beats)
    }
}
