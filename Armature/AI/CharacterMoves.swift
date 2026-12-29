import Foundation

/// Ready-made movement for a separated figure. Every one writes ordinary keyframes, so all of it can be changed afterwards.
enum CharacterMove: String, CaseIterable, Identifiable {
    case idle, breathing, headTurn, nod, headBob, hair, blink, eyes, talk, wave, arms, walk, run, bounce, dance
    var id: String { rawValue }
    var title: String {
        switch self {
        case .headTurn: return "Head tilt"
        case .headBob: return "Head bob"
        case .hair: return "Hair sway"
        case .eyes: return "Look around"
        case .arms: return "Arm swing"
        default: return rawValue.capitalizedFirst
        }
    }
    /// Parts it needs at least one of.
    var needs: Set<BodyPart> {
        switch self {
        case .headTurn, .nod, .headBob: return [.head, .face]
        case .hair: return [.hair]
        case .blink, .eyes: return [.eyes]
        case .talk: return [.mouth]
        case .wave, .arms: return [.leftUpperArm, .rightUpperArm, .leftForearm, .rightForearm]
        case .walk, .run: return [.leftUpperLeg, .rightUpperLeg]
        case .breathing: return [.upperTorso]
        case .idle, .bounce, .dance: return Set(BodyPart.allCases)
        }
    }

    /// A movement of one property over a loop: phase 0...1 to a change from the resting value. Degrees, part heights or factors.
    private struct Track { var part: BodyPart, prop: Prop, steps = 4, f: (Double) -> Double }

    /// Seconds for one loop at normal speed.
    var loop: Double {
        switch self {
        case .walk: return 1.1
        case .run: return 0.62
        case .bounce, .headBob: return 0.7
        case .dance: return 1.2
        case .talk: return 0.42
        case .wave: return 0.8
        case .blink: return 3.2
        case .idle: return 3.6
        case .breathing: return 3.4
        case .eyes: return 3
        default: return 2.4
        }
    }

    private var tracks: [Track] {
        func s(_ a: Double, _ shift: Double = 0) -> (Double) -> Double { { sin(($0 + shift) * 2 * .pi) * a } }
        func c2(_ a: Double, _ shift: Double = 0) -> (Double) -> Double { { (1 - cos(($0 + shift) * 4 * .pi)) / 2 * a } }
        // Knees and elbows only bend one way.
        func bend(_ a: Double, _ shift: Double) -> (Double) -> Double { { max(0, sin(($0 + shift) * 2 * .pi)) * a } }
        let breath = [Track(part: .upperTorso, prop: .scaleY, f: s(0.018)), Track(part: .upperTorso, prop: .scaleX, f: s(0.01))]
        switch self {
        case .breathing: return breath + [Track(part: .leftUpperArm, prop: .rotation, f: s(-1.2, -0.05)), Track(part: .rightUpperArm, prop: .rotation, f: s(1.2, -0.05))]
        case .idle: return breath + [Track(part: .head, prop: .rotation, f: s(1.8, -0.2)), Track(part: .hair, prop: .rotation, f: s(1.6, -0.35)), Track(part: .leftUpperArm, prop: .rotation, f: s(-2.4, -0.1)), Track(part: .rightUpperArm, prop: .rotation, f: s(2.4, -0.1)), Track(part: .leftForearm, prop: .rotation, f: s(-2, -0.2)), Track(part: .rightForearm, prop: .rotation, f: s(2, -0.2)), Track(part: .upperTorso, prop: .rotation, f: s(0.7, 0.25))]
        case .headTurn: return [Track(part: .head, prop: .rotation, f: s(9)), Track(part: .hair, prop: .rotation, f: s(3, -0.12))]
        case .nod: return [Track(part: .head, prop: .y, f: c2(0.05)), Track(part: .head, prop: .scaleY, f: { -0.04 * (1 - cos($0 * 4 * .pi)) / 2 })]
        case .headBob: return [Track(part: .head, prop: .y, f: c2(0.045)), Track(part: .head, prop: .rotation, f: s(4)), Track(part: .hair, prop: .rotation, f: s(3, -0.15))]
        case .hair: return [Track(part: .hair, prop: .rotation, f: { sin($0 * 2 * .pi) * 3.4 + sin($0 * 4 * .pi + 0.6) * 1.1 }), Track(part: .hair, prop: .scaleX, f: s(0.02, -0.1))]
        case .blink: return [Track(part: .eyes, prop: .scaleY, steps: 0, f: { _ in 0 })]
        case .eyes: return [Track(part: .eyes, prop: .x, steps: 8, f: { p in p < 0.2 ? 0 : p < 0.45 ? 0.16 : p < 0.55 ? 0 : p < 0.85 ? -0.16 : 0 })]
        case .talk: return [Track(part: .mouth, prop: .scaleY, steps: 6, f: { p in abs(sin(p * 2 * .pi)) * 0.5 - 0.1 }), Track(part: .mouth, prop: .scaleX, steps: 6, f: { p in -abs(sin(p * 2 * .pi)) * 0.12 })]
        case .wave: return [Track(part: .leftUpperArm, prop: .rotation, steps: 1, f: { _ in -112 }), Track(part: .leftForearm, prop: .rotation, f: { -28 + sin($0 * 2 * .pi) * 24 }), Track(part: .leftHand, prop: .rotation, f: s(12, -0.12))]
        case .arms: return [Track(part: .leftUpperArm, prop: .rotation, f: s(18)), Track(part: .rightUpperArm, prop: .rotation, f: s(18)), Track(part: .leftForearm, prop: .rotation, f: s(9, -0.12)), Track(part: .rightForearm, prop: .rotation, f: s(9, -0.12))]
        case .walk, .run:
            let k = self == .run ? 1.55 : 1, arm = self == .run ? 34.0 : 20, elbow = self == .run ? 70.0 : 12
            return [Track(part: .leftUpperLeg, prop: .rotation, steps: 8, f: s(23 * k)), Track(part: .rightUpperLeg, prop: .rotation, steps: 8, f: s(-23 * k)), Track(part: .leftLowerLeg, prop: .rotation, steps: 8, f: bend(36 * k, -0.24)), Track(part: .rightLowerLeg, prop: .rotation, steps: 8, f: bend(36 * k, 0.26)),
                    Track(part: .leftFoot, prop: .rotation, steps: 8, f: s(-9, -0.1)), Track(part: .rightFoot, prop: .rotation, steps: 8, f: s(9, -0.1)),
                    Track(part: .leftUpperArm, prop: .rotation, f: s(-arm)), Track(part: .rightUpperArm, prop: .rotation, f: s(arm)), Track(part: .leftForearm, prop: .rotation, f: { -elbow + sin($0 * 2 * .pi) * -6 }), Track(part: .rightForearm, prop: .rotation, f: { -elbow + sin($0 * 2 * .pi) * 6 }),
                    Track(part: .lowerTorso, prop: .y, steps: 8, f: { -0.05 * k * abs(sin($0 * 2 * .pi)) }), Track(part: .upperTorso, prop: .rotation, f: { self == .run ? 7 + sin($0 * 2 * .pi) * 2 : sin($0 * 2 * .pi) * 2 }), Track(part: .head, prop: .rotation, f: s(-1.6))]
        case .bounce: return [Track(part: .lowerTorso, prop: .y, steps: 8, f: { -0.28 * abs(sin($0 * .pi)) }), Track(part: .lowerTorso, prop: .scaleY, steps: 8, f: { p in let d = min(p, 1 - p); return d < 0.12 ? -0.09 * (1 - d / 0.12) : 0 }), Track(part: .hair, prop: .rotation, f: s(3))]
        case .dance: return [Track(part: .lowerTorso, prop: .rotation, f: s(5)), Track(part: .upperTorso, prop: .rotation, f: s(-9)), Track(part: .head, prop: .rotation, f: s(9, -0.08)), Track(part: .lowerTorso, prop: .y, steps: 8, f: { -0.08 * abs(sin($0 * 2 * .pi)) }),
                             Track(part: .leftUpperArm, prop: .rotation, f: { -55 + sin($0 * 2 * .pi) * 24 }), Track(part: .rightUpperArm, prop: .rotation, f: { 55 + sin($0 * 2 * .pi) * 24 }), Track(part: .leftForearm, prop: .rotation, f: { -38 + sin($0 * 4 * .pi) * 18 }), Track(part: .rightForearm, prop: .rotation, f: { 38 - sin($0 * 4 * .pi) * 18 }), Track(part: .hair, prop: .rotation, f: s(5, -0.15)), Track(part: .leftUpperLeg, prop: .rotation, f: s(-6)), Track(part: .rightUpperLeg, prop: .rotation, f: s(-6))]
        }
    }

    /// Adds the movement to the figure's present pose. `only` limits it to one figure. Returns false when the figure lacks the parts for it.
    @discardableResult
    func apply(to c: inout Composition, strength: Double, speed: Double, only: Set<UUID>? = nil) -> Bool {
        let parts = c.layers.filter { l in l.part != nil && (only == nil || only!.contains(l.id)) && !l.locked }
        guard parts.contains(where: { needs.contains($0.part!.part) }), strength != 0 else { return false }
        func find(_ p: BodyPart) -> Layer? {
            if let l = parts.first(where: { $0.part!.part == p }) { return l }
            // A figure cut into fewer parts moves with the part that took this one over.
            switch p {
            case .head: return find(.face)
            case .lowerTorso: return find(.upperTorso)
            default: return nil
            }
        }
        // Distances follow the figure's size: the length from neck to hip, or the canvas when there is no torso.
        let body = parts.first { $0.part!.part == .upperTorso } ?? parts[0], unit = c.height * 0.22 * max(0.05, abs(body.transform.scaleY.at(body.inset)))
        var changed = false
        for t in tracks {
            guard let l = find(t.part), let i = c.index(l.id), let old = l[t.prop], l.duration > 0.05 else { continue }
            let time = loop / max(0.1, speed)
            // In a video the joint itself travels, and the movement goes on top of its path.
            let path: Animated? = t.prop == .x && l.transform.anchorX.isAnimated ? l.transform.anchorX : t.prop == .y && l.transform.anchorY.isAnimated ? l.transform.anchorY : nil
            let rest = old.at(l.inset)
            var keys: [Keyframe] = []
            func value(_ p: Double) -> Double {
                let d = t.f(p) * strength
                switch t.prop { case .scaleX, .scaleY: return rest * max(0.04, 1 + d); case .x, .y: return (path == nil ? rest : 0) + d * unit * (t.part == .eyes ? 0.12 : 1); default: return rest + d }
            }
            if self == .blink {
                for n in 0..<max(1, Int((l.duration / time).rounded(.up))) {
                    // Irregular, as real blinking is.
                    let at = l.inset + (Double(n) + 0.25 + noise(n, 5) * 0.4) * time
                    for (dt, k) in [(0.0, 1.0), (0.07, 0.06), (0.11, 0.06), (0.2, 1.0)] where at + dt < l.inset + l.duration { keys.append(Keyframe(time: at + dt, value: rest * (1 - (1 - k) * min(1, strength)))) }
                }
            } else if t.steps == 1 { keys = [Keyframe(time: l.inset, value: rest), Keyframe(time: l.inset + min(0.45, l.duration / 3), value: value(0))]
            } else {
                let step = time / Double(t.steps), n = Int((l.duration / step).rounded(.up))
                keys = (0...max(1, n)).map { k in Keyframe(time: l.inset + Double(k) * step, value: value((Double(k) / Double(t.steps)).truncatingRemainder(dividingBy: 1))) }
            }
            if let path {
                let extra = Animated(0, keys: keys), times = Set(keys.map(\.time) + path.keys.map(\.time)).sorted()
                keys = times.map { Keyframe(time: $0, value: path.at($0) + extra.at($0), ease: .linear) }
            }
            guard keys.count > 1 else { continue }
            c.layers[i][t.prop] = Animated(rest, keys: keys); changed = true
        }
        return changed
    }

    /// Removes keyframes from every joint of the figure and keeps the pose shown at `t`.
    static func still(_ c: inout Composition, at t: Double, only: Set<UUID>? = nil) {
        for i in c.layers.indices where c.layers[i].part != nil && (only == nil || only!.contains(c.layers[i].id)) {
            let own = c.layers[i].transform
            for p in Prop.transform where ![.anchorX, .anchorY].contains(p) { if p == .x, own.anchorX.isAnimated { c.layers[i].transform.x = own.anchorX } else if p == .y, own.anchorY.isAnimated { c.layers[i].transform.y = own.anchorY } else if let a = c.layers[i][p], a.isAnimated { c.layers[i][p] = Animated(a.at(c.layers[i].contentTime(t))) } } }
    }
}

/// The angles of a figure's joints, stored so they can be used again.
struct Pose: Codable, Identifiable, Hashable {
    var id = UUID(); var name: String; var turns: [String: Double]
    static func take(_ name: String, from c: Composition, at t: Double, only: Set<UUID>) -> Pose { Pose(name: name, turns: Dictionary(c.layers.filter { only.contains($0.id) }.compactMap { l in l.part.map { ($0.part.rawValue, l.transform.rotation.at(l.contentTime(t))) } }, uniquingKeysWith: { a, _ in a })) }
    /// Sets keyframes, so poses at different times blend into each other.
    func apply(to c: inout Composition, at t: Double, only: Set<UUID>) { for i in c.layers.indices where only.contains(c.layers[i].id) { if let p = c.layers[i].part, let v = turns[p.part.rawValue] { c.layers[i].transform.rotation.setKey(v, at: c.layers[i].contentTime(t)) } } }
    static let builtIn = [Pose(name: "Rest", turns: Dictionary(uniqueKeysWithValues: BodyPart.allCases.map { ($0.rawValue, 0) })), Pose(name: "Arms up", turns: ["leftUpperArm": -135, "rightUpperArm": 135, "leftForearm": -12, "rightForearm": 12]), Pose(name: "Stride", turns: ["leftUpperLeg": -22, "rightUpperLeg": 24, "rightLowerLeg": 14, "leftUpperArm": 20, "rightUpperArm": -20]), Pose(name: "Look up", turns: ["head": -12, "upperTorso": -3])]
}
