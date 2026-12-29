import Foundation

/// A cubic Bezier easing from (0,0) to (1,1). The y values may leave 0...1 for overshoot.
struct Ease: Codable, Hashable {
    var x1, y1, x2, y2: Double

    static let linear = Ease(x1: 0, y1: 0, x2: 1, y2: 1)
    static let smooth = Ease(x1: 0.42, y1: 0, x2: 0.58, y2: 1)
    static let easeIn = Ease(x1: 0.55, y1: 0, x2: 1, y2: 0.45)
    static let easeOut = Ease(x1: 0, y1: 0.55, x2: 0.45, y2: 1)
    static let snap = Ease(x1: 0.85, y1: 0, x2: 0.1, y2: 1)
    static let overshoot = Ease(x1: 0.3, y1: 0, x2: 0.3, y2: 1.5)
    static let anticipate = Ease(x1: 0.6, y1: -0.5, x2: 0.7, y2: 1)
    static let presets: [(name: String, ease: Ease)] = [
        ("Linear", .linear), ("Smooth", .smooth), ("Ease in", .easeIn), ("Ease out", .easeOut),
        ("Snap", .snap), ("Overshoot", .overshoot), ("Anticipate", .anticipate),
    ]

    func value(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        return self == .linear ? x : Ease.bezier(solve(x), y1, y2)
    }

    /// The exact area under the curve from 0 to x. Along the curve it is a polynomial of degree five, which three Gauss points integrate without error.
    func area(_ x: Double) -> Double {
        if x <= 0 { return 0 }
        if self == .linear { return x * x / 2 }
        let u = x >= 1 ? 1 : solve(x), a = min(1, max(0, x1)), b = min(1, max(0, x2)), r = (0.6).squareRoot()
        let points: [(Double, Double)] = [(-r, 5.0 / 9), (0, 8.0 / 9), (r, 5.0 / 9)]
        var sum = 0.0
        for (at, weight) in points {
            let p: Double = u / 2 * (1 + at), v: Double = 1 - p
            var slope: Double = 3 * v * v * a
            slope += 6 * v * p * (b - a)
            slope += 3 * p * p * (1 - b)
            sum += u / 2 * weight * Ease.bezier(p, y1, y2) * slope
        }
        return sum
    }

    /// Where along the curve x lies.
    private func solve(_ x: Double) -> Double {
        // x(u) only rises while the handles stay in 0...1, so bisection always converges.
        let a = min(1, max(0, x1)), b = min(1, max(0, x2))
        var lo = 0.0, hi = 1.0, u = x
        for _ in 0..<40 {
            let e = Ease.bezier(u, a, b) - x
            if abs(e) < 1e-9 { break }
            if e > 0 { hi = u } else { lo = u }
            u = (lo + hi) / 2
        }
        return u
    }

    private static func bezier(_ u: Double, _ a: Double, _ b: Double) -> Double {
        let v = 1 - u
        return 3 * v * v * u * a + 3 * v * u * u * b + u * u * u
    }
}

struct Keyframe: Codable, Hashable, Identifiable {
    var id = UUID()
    var time: Double
    var value: Double
    /// Shape of the move from this keyframe to the next one.
    var ease = Ease.smooth
    /// Keeps this value until the next keyframe.
    var hold = false
}

/// A number that may change over a layer's content time.
struct Animated: Codable, Hashable {
    var base: Double
    private(set) var keys: [Keyframe] = []

    init(_ base: Double, keys: [Keyframe] = []) {
        self.base = base
        self.keys = keys.sorted { $0.time < $1.time }
    }

    static let sameTime = 0.0005
    var isAnimated: Bool { !keys.isEmpty }

    func at(_ t: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return base }
        if t <= first.time { return first.value }
        if t >= last.time { return last.value }
        let i = segment(at: t)
        let a = keys[i], b = keys[i + 1]
        if a.hold { return a.value }
        return a.value + (b.value - a.value) * a.ease.value((t - a.time) / (b.time - a.time))
    }

    /// Index of the keyframe that starts the segment holding `t`; `t` is strictly inside the keyed range.
    private func segment(at t: Double) -> Int {
        var lo = 0, hi = keys.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if keys[mid].time <= t { lo = mid } else { hi = mid }
        }
        return lo
    }

    func key(at t: Double) -> Keyframe? { keys.first { abs($0.time - t) < Self.sameTime } }

    /// Changes the value the user sees at `t`: a new or existing keyframe when animated, otherwise the constant.
    mutating func set(_ v: Double, at t: Double) {
        if isAnimated { setKey(v, at: t) } else { base = v }
    }

    mutating func setKey(_ v: Double, at t: Double, ease: Ease? = nil, hold: Bool? = nil) {
        if let i = keys.firstIndex(where: { abs($0.time - t) < Self.sameTime }) {
            keys[i].value = v
            if let ease { keys[i].ease = ease }
            if let hold { keys[i].hold = hold }
        } else {
            keys.append(Keyframe(time: t, value: v, ease: ease ?? .smooth, hold: hold ?? false))
            keys.sort { $0.time < $1.time }
        }
    }

    /// Removing the last keyframe keeps its value as the constant, so nothing jumps.
    mutating func removeKey(_ id: UUID) {
        guard let i = keys.firstIndex(where: { $0.id == id }) else { return }
        let gone = keys.remove(at: i)
        if keys.isEmpty { base = gone.value }
    }

    mutating func removeAllKeys(keeping t: Double) { base = at(t); keys = [] }

    mutating func update(_ id: UUID, _ change: (inout Keyframe) -> Void) {
        guard let i = keys.firstIndex(where: { $0.id == id }) else { return }
        change(&keys[i])
        let moved = keys[i]
        keys.removeAll { $0.id != id && abs($0.time - moved.time) < Self.sameTime }
        keys.sort { $0.time < $1.time }
    }

    /// Area under the curve from 0 to `t`. Speed curves use this to find the source time.
    func integral(to t: Double) -> Double {
        guard let first = keys.first, let last = keys.last else { return base * t }
        if t < 0 { return at(t) * t }
        var sum = first.value * min(t, max(0, first.time))
        for i in 0..<(keys.count - 1) {
            let lo = max(0, keys[i].time), hi = min(t, keys[i + 1].time)
            if hi <= lo { continue }
            if keys[i].hold { sum += keys[i].value * (hi - lo); continue }
            let from = keys[i].value, length = keys[i + 1].time - keys[i].time, e = keys[i].ease
            sum += from * (hi - lo) + (keys[i + 1].value - from) * length * (e.area((hi - keys[i].time) / length) - e.area((lo - keys[i].time) / length))
        }
        if t > last.time { sum += last.value * (t - max(0, last.time)) }
        return sum
    }
}
