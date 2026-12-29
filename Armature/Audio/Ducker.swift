import Foundation

/// Turns other sounds down while someone speaks.
enum Ducker {
    static let step = 0.05, down = 0.25, up = 0.5

    /// Where there is sound, in seconds. `level` holds one loudness for every step. Short pauses belong to the speech; clicks do not count.
    static func spans(_ level: [Float]) -> [ClosedRange<Double>] {
        guard !level.isEmpty else { return [] }
        let loud = level.sorted()[level.count * 95 / 100], floor = max(0.006, loud * 0.12)
        var out: [ClosedRange<Double>] = [], from: Int?
        for i in 0...level.count {
            if i < level.count, level[i] > floor { if from == nil { from = i } } else if let f = from {
                let a = Double(f) * step, b = Double(i) * step
                if let l = out.last, a - l.upperBound < 0.7 { out[out.count - 1] = l.lowerBound...b } else { out.append(a...b) }
                from = nil
            }
        }
        return out.filter { $0.upperBound - $0.lowerBound > 0.15 }
    }

    /// The same volume, multiplied by `to` during the spans, with ramps before and after. Keyframes that were there stay.
    static func lower(_ v: Animated, during spans: [ClosedRange<Double>], to: Double) -> Animated {
        func factor(_ t: Double) -> Double {
            spans.reduce(1) { k, s in
                if t <= s.lowerBound - down || t >= s.upperBound + up { return k }
                if t < s.lowerBound { return min(k, 1 - (1 - to) * (t - s.lowerBound + down) / down) }
                if t > s.upperBound { return min(k, to + (1 - to) * (t - s.upperBound) / up) }
                return min(k, to)
            }
        }
        let times = Set(v.keys.map(\.time) + spans.flatMap { [$0.lowerBound - down, $0.lowerBound, $0.upperBound, $0.upperBound + up] })
        return Animated(v.base, keys: times.sorted().map { Keyframe(time: $0, value: v.at($0) * factor($0), ease: .linear) })
    }
}
