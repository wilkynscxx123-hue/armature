import CoreGraphics
import CoreImage
import Foundation

/// One value per pixel, top left first.
struct Grid<T> {
    var w: Int, h: Int, v: [T]
    init(_ w: Int, _ h: Int, _ fill: T) { self.w = w; self.h = h; v = Array(repeating: fill, count: w * h) }
    subscript(_ x: Int, _ y: Int) -> T { get { v[y * w + x] } set { v[y * w + x] = newValue } }
}

/// What is known about a figure before it is cut: who is a pixel of the figure, where the joints are, and what a network called each pixel.
struct Figure {
    /// 0...1, how much of a pixel belongs to the figure.
    var alpha: Grid<Float>
    /// Pixels of the grid.
    var joints: [Joint: CGPoint]
    var labels: Grid<Label>?
    var eyes: [[CGPoint]] = [], brows: [[CGPoint]] = [], mouth: [CGPoint] = [], jaw: [CGPoint] = []

    /// The network's classes, joined where the difference does not matter for cutting.
    enum Label: UInt8 { case none, hair, face, accessory, upper, lower, dress, leftArm, rightArm, leftLeg, rightLeg, leftShoe, rightShoe }
}

/// Decides which body part each pixel belongs to and cuts the parts out. Pure arithmetic, so tests can check it with drawn figures.
enum Separation {
    static let head: Set<BodyPart> = [.hair, .head, .face, .eyebrows, .eyes, .mouth]
    static let leftArm: [BodyPart] = [.leftUpperArm, .leftForearm, .leftHand], rightArm: [BodyPart] = [.rightUpperArm, .rightForearm, .rightHand]
    static let leftLeg: [BodyPart] = [.leftUpperLeg, .leftLowerLeg, .leftFoot], rightLeg: [BodyPart] = [.rightUpperLeg, .rightLowerLeg, .rightFoot]

    struct Bone { var part: BodyPart, a: CGPoint, b: CGPoint, r0: Double, r1: Double }

    /// A standing figure that fills the box, for pictures where no pose was found. The user then drags the joints into place.
    static func standing(in r: CGRect) -> [Joint: CGPoint] {
        func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        return [.head: p(0.5, 0.1), .neck: p(0.5, 0.19), .spine: p(0.5, 0.36), .root: p(0.5, 0.5),
                .leftShoulder: p(0.66, 0.22), .leftElbow: p(0.76, 0.36), .leftWrist: p(0.82, 0.48), .rightShoulder: p(0.34, 0.22), .rightElbow: p(0.24, 0.36), .rightWrist: p(0.18, 0.48),
                .leftHip: p(0.58, 0.52), .leftKnee: p(0.6, 0.72), .leftAnkle: p(0.61, 0.92), .rightHip: p(0.42, 0.52), .rightKnee: p(0.4, 0.72), .rightAnkle: p(0.39, 0.92)]
    }

    private static func mix(_ a: CGPoint, _ b: CGPoint, _ k: Double) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * k, y: a.y + (b.y - a.y) * k) }
    private static func length(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

    /// Fills joints that were not seen from the ones that were.
    static func complete(_ j: [Joint: CGPoint], box: CGRect) -> [Joint: CGPoint] {
        var out = standing(in: box)
        for (k, v) in j { out[k] = v }
        if j[.neck] == nil, let a = j[.leftShoulder], let b = j[.rightShoulder] { out[.neck] = mix(a, b, 0.5) }
        if j[.root] == nil, let a = j[.leftHip], let b = j[.rightHip] { out[.root] = mix(a, b, 0.5) }
        if j[.spine] == nil { out[.spine] = mix(out[.neck]!, out[.root]!, 0.55) }
        return out
    }

    static func bones(_ j: [Joint: CGPoint]) -> [Bone] {
        guard let neck = j[.neck], let root = j[.root], let spine = j[.spine], let head = j[.head] else { return [] }
        // Everything is measured against the body itself, so a figure of any size works.
        let shoulders = j[.leftShoulder].flatMap { a in j[.rightShoulder].map { length(a, $0) } } ?? length(neck, root) * 0.7
        let s = max(shoulders, length(neck, root) * 0.45, length(neck, head) * 0.8)
        var out = [
            Bone(part: .upperTorso, a: mix(neck, spine, 0.12), b: spine, r0: s * 0.5, r1: s * 0.46), Bone(part: .lowerTorso, a: spine, b: root, r0: s * 0.46, r1: s * 0.5),
            Bone(part: .neck, a: mix(neck, head, 0.05), b: mix(neck, head, 0.38), r0: s * 0.17, r1: s * 0.17), Bone(part: .head, a: mix(neck, head, 0.75), b: mix(neck, head, 1.25), r0: s * 0.42, r1: s * 0.42),
        ]
        func limb(_ parts: [BodyPart], _ a: Joint, _ b: Joint, _ c: Joint, _ r: (Double, Double, Double, Double), tip: (CGPoint, CGPoint) -> CGPoint) {
            guard let a = j[a], let b = j[b], let c = j[c] else { return }
            out += [Bone(part: parts[0], a: a, b: b, r0: s * r.0, r1: s * r.1), Bone(part: parts[1], a: b, b: c, r0: s * r.1, r1: s * r.2), Bone(part: parts[2], a: c, b: tip(b, c), r0: s * r.2, r1: s * r.3)]
        }
        let hand = { (e: CGPoint, w: CGPoint) in CGPoint(x: w.x + (w.x - e.x) * 0.42, y: w.y + (w.y - e.y) * 0.42) }
        limb(leftArm, .leftShoulder, .leftElbow, .leftWrist, (0.19, 0.14, 0.11, 0.13), tip: hand); limb(rightArm, .rightShoulder, .rightElbow, .rightWrist, (0.19, 0.14, 0.11, 0.13), tip: hand)
        let foot = { (k: CGPoint, a: CGPoint) in CGPoint(x: a.x + (a.x - k.x) * 0.12, y: a.y + abs(a.y - k.y) * 0.16) }
        limb(leftLeg, .leftHip, .leftKnee, .leftAnkle, (0.27, 0.19, 0.13, 0.17), tip: foot); limb(rightLeg, .rightHip, .rightKnee, .rightAnkle, (0.27, 0.19, 0.13, 0.17), tip: foot)
        return out
    }

    /// Distance to a bone in units of its own thickness.
    private static func reach(_ p: CGPoint, _ b: Bone) -> Double {
        let dx = b.b.x - b.a.x, dy = b.b.y - b.a.y, l = dx * dx + dy * dy
        let t = l > 0 ? min(1, max(0, ((p.x - b.a.x) * dx + (p.y - b.a.y) * dy) / l)) : 0
        return hypot(p.x - b.a.x - dx * t, p.y - b.a.y - dy * t) / max(1, b.r0 + (b.r1 - b.r0) * t)
    }

    /// Splits a limb where the lines through its joints cross it, square to the bones on both sides.
    private static func along(_ p: CGPoint, _ parts: [BodyPart], _ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> BodyPart {
        func past(_ at: CGPoint, _ from: CGPoint, _ to: CGPoint) -> Bool {
            let n1 = unit(from, at), n2 = unit(at, to), n = CGPoint(x: n1.x + n2.x, y: n1.y + n2.y)
            return (p.x - at.x) * n.x + (p.y - at.y) * n.y > 0
        }
        let nearUpper = segment(p, a, b) < segment(p, b, c)
        if !nearUpper && past(c, b, CGPoint(x: c.x * 2 - b.x, y: c.y * 2 - b.y)) { return parts[2] }
        // Close to the joint its line decides; elsewhere the nearer bone does, which keeps folded arms apart.
        return min(length(p, b), 1e9) < length(a, b) * 0.35 ? (past(b, a, c) ? parts[1] : parts[0]) : nearUpper ? parts[0] : parts[1]
    }
    private static func unit(_ a: CGPoint, _ b: CGPoint) -> CGPoint { let l = max(1e-6, length(a, b)); return CGPoint(x: (b.x - a.x) / l, y: (b.y - a.y) / l) }
    private static func segment(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy, t = l > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l)) : 0
        return hypot(p.x - a.x - dx * t, p.y - a.y - dy * t)
    }
    static func inside(_ p: CGPoint, _ poly: [CGPoint]) -> Bool {
        guard poly.count > 2 else { return false }
        var c = false, j = poly.count - 1
        for i in poly.indices { let a = poly[i], b = poly[j]; if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { c.toggle() }; j = i }
        return c
    }
    private static func grown(_ poly: [CGPoint], _ k: Double, _ add: Double) -> [CGPoint] {
        guard !poly.isEmpty else { return [] }
        let c = CGPoint(x: poly.map(\.x).reduce(0, +) / Double(poly.count), y: poly.map(\.y).reduce(0, +) / Double(poly.count))
        return poly.map { let l = max(1e-6, length($0, c)); return CGPoint(x: c.x + ($0.x - c.x) * (k + add / l), y: c.y + ($0.y - c.y) * (k + add / l)) }
    }

    /// One part per pixel of the figure; nil outside it. `color` is 0...1 red, green and blue at the grid's size.
    static func assign(_ f: Figure, color: Grid<SIMD3<Float>>) -> Grid<BodyPart?> {
        let w = f.alpha.w, h = f.alpha.h, bones = bones(f.joints), j = f.joints
        var out = Grid<BodyPart?>(w, h, nil)
        guard !bones.isEmpty else { for i in out.v.indices where f.alpha.v[i] > 0.02 { out.v[i] = .other }; return out }
        let neck = j[.neck]!, headAt = j[.head]!, up = unit(neck, headAt), s = bones.first { $0.part == .head }!.r0 / 0.42
        let chin = CGPoint(x: neck.x + (headAt.x - neck.x) * 0.38, y: neck.y + (headAt.y - neck.y) * 0.38)
        let armParts = Set(leftArm + rightArm), torso: Set<BodyPart> = [.upperTorso, .lowerTorso]
        func three(_ side: [BodyPart]) -> (CGPoint, CGPoint, CGPoint)? {
            let t: [Joint] = side[0] == .leftUpperArm ? [.leftShoulder, .leftElbow, .leftWrist] : side[0] == .rightUpperArm ? [.rightShoulder, .rightElbow, .rightWrist] : side[0] == .leftUpperLeg ? [.leftHip, .leftKnee, .leftAnkle] : [.rightHip, .rightKnee, .rightAnkle]
            guard let a = j[t[0]], let b = j[t[1]], let c = j[t[2]] else { return nil }
            return (a, b, c)
        }
        let limbs = Dictionary(uniqueKeysWithValues: [leftArm, rightArm, leftLeg, rightLeg].compactMap { l in three(l).map { (l[0], ($0, l)) } })
        func split(_ first: BodyPart, _ p: CGPoint) -> BodyPart { limbs[first].map { along(p, $0.1, $0.0.0, $0.0.1, $0.0.2) } ?? first }
        func nearest(_ p: CGPoint, _ among: (BodyPart) -> Bool) -> (BodyPart, Double) {
            var best = (BodyPart.other, Double.infinity)
            for b in bones where among(b.part) { let d = reach(p, b); if d < best.1 { best = (b.part, d) } }
            return best
        }
        for y in 0..<h { for x in 0..<w where f.alpha[x, y] > 0.02 {
            let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
            let above = (p.x - chin.x) * up.x + (p.y - chin.y) * up.y > 0
            var part: BodyPart
            switch f.labels?[x, y] ?? .none {
            case .hair: part = .hair
            case .face: part = above ? .face : .neck
            case .accessory: part = .accessories
            case .leftArm: part = split(.leftUpperArm, p)
            case .rightArm: part = split(.rightUpperArm, p)
            case .leftLeg: part = split(.leftUpperLeg, p)
            case .rightLeg: part = split(.rightUpperLeg, p)
            case .leftShoe: part = .leftFoot
            case .rightShoe: part = .rightFoot
            case .upper, .dress:
                // Sleeves belong to the arms and the rest to the torso or, on a dress, the skirt.
                let a = nearest(p, { armParts.contains($0) }), t = nearest(p, { torso.contains($0) })
                if a.1 < 1.15 && a.1 < t.1 * 1.0 { part = a.0 } else { part = t.0; if f.labels?[x, y] == .dress, let r = j[.root], p.y > r.y + s * 0.12 { part = .clothing } }
            case .lower:
                let l = nearest(p, { (leftLeg + rightLeg).contains($0) }); part = l.0
                if let r = j[.root], p.y < r.y { part = .lowerTorso }
            case .none:
                // No network, or it saw nothing here: go by the bones alone.
                part = nearest(p, { _ in true }).0
                if above && length(p, headAt) < s * 1.5 && !armParts.contains(part) { part = .head }
                if part == .neck && above { part = .head }
            }
            out[x, y] = part
        } }
        if f.labels == nil { splitHead(&out, f, color, s) }
        features(&out, f, s)
        return out
    }

    /// Without a network, hair is what differs in colour from the middle of the face.
    private static func splitHead(_ out: inout Grid<BodyPart?>, _ f: Figure, _ color: Grid<SIMD3<Float>>, _ s: Double) {
        guard let head = f.joints[.head], let neck = f.joints[.neck] else { return }
        var skin: [SIMD3<Float>] = []
        let r = s * 0.16, c = CGPoint(x: head.x + (neck.x - head.x) * 0.12, y: head.y + (neck.y - head.y) * 0.12)
        for y in max(0, Int(c.y - r))..<min(out.h, Int(c.y + r) + 1) { for x in max(0, Int(c.x - r))..<min(out.w, Int(c.x + r) + 1) where out[x, y] == .head { skin.append(color[x, y]) } }
        guard skin.count > 8 else { return }
        func middle(_ k: Int) -> Float { skin.map { $0[k] }.sorted()[skin.count / 2] }
        let m = SIMD3(middle(0), middle(1), middle(2))
        for y in 0..<out.h { for x in 0..<out.w where out[x, y] == .head {
            let d = color[x, y] - m, p = CGPoint(x: Double(x), y: Double(y)), far = (d * d).sum().squareRoot()
            // Inside the face only its outline can be hair; dark spots there are eyes and mouth.
            let core = f.jaw.count > 4 ? inside(p, grown(f.jaw, 0.9, 0)) : hypot(p.x - c.x, p.y - c.y) < s * 0.24
            out[x, y] = core || far < 0.2 ? .face : .hair
        } }
    }

    private static func features(_ out: inout Grid<BodyPart?>, _ f: Figure, _ s: Double) {
        func mark(_ poly: [CGPoint], _ part: BodyPart, _ k: Double, _ add: Double) {
            let g = grown(poly, k, add)
            guard let x0 = g.map(\.x).min(), let x1 = g.map(\.x).max(), let y0 = g.map(\.y).min(), let y1 = g.map(\.y).max() else { return }
            for y in max(0, Int(y0))..<max(max(0, Int(y0)), min(out.h, Int(y1) + 2)) { for x in max(0, Int(x0))..<max(max(0, Int(x0)), min(out.w, Int(x1) + 2)) where out[x, y] == .face || out[x, y] == .head {
                if inside(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5), g) { out[x, y] = part }
            } }
        }
        for b in f.brows { mark(b, .eyebrows, 1.05, s * 0.02) }
        for e in f.eyes { mark(e, .eyes, 1.15, s * 0.025) }
        mark(f.mouth, .mouth, 1.1, s * 0.02)
    }

    /// Where a part goes when the user did not ask for it.
    static func destination(_ p: BodyPart, _ wanted: Set<BodyPart>) -> BodyPart {
        var q = p, seen = Set<BodyPart>()
        while !wanted.contains(q), seen.insert(q).inserted {
            switch q {
            case .face, .hair, .accessories: q = .head
            case .eyes, .eyebrows, .mouth: q = .face
            case .head where wanted.contains(.face): q = .face
            case .clothing: q = .lowerTorso
            case .lowerTorso where !wanted.contains(.upperTorso): return .other
            case .lowerTorso: q = .upperTorso
            default: guard let up = q.parent else { return .other }; q = up
            }
        }
        return wanted.contains(q) ? q : .other
    }

    struct Piece {
        var part: BodyPart
        /// 0...1 over the grid, including the area rebuilt behind other parts.
        var alpha: Grid<Float>
        /// Pixels the picture never showed.
        var rebuilt: Grid<Bool>
    }

    /// Cuts the figure into the wanted parts. Together the visible pixels of all pieces cover the figure exactly once.
    static func cut(_ parts: Grid<BodyPart?>, _ f: Figure, wanted: Set<BodyPart>, rebuild: Bool) -> [Piece] {
        let w = parts.w, h = parts.h
        var map = parts
        for i in map.v.indices { if let p = map.v[i] { map.v[i] = destination(p, wanted) } }
        clean(&map)
        let bones = bones(f.joints), s = (bones.first { $0.part == .head }?.r0 ?? 40) / 0.42
        let present = BodyPart.stacking.filter { p in map.v.contains { $0 == p } }
        return present.map { part in
            var a = Grid<Float>(w, h, 0), r = Grid<Bool>(w, h, false)
            for i in a.v.indices where map.v[i] == part { a.v[i] = f.alpha.v[i] }
            if rebuild {
                let own = bones.filter { destination($0.part, wanted) == part }
                // Only parts drawn in front can hide this one.
                let front = Set(BodyPart.stacking.prefix { $0 != part })
                for y in 0..<h { for x in 0..<w {
                    guard let q = map[x, y], q != part, f.alpha[x, y] > 0.5 else { continue }
                    let p = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                    let hidden = front.contains(q) || near(q, part)
                    guard hidden else { continue }
                    let under: Bool
                    switch part {
                    case .face, .head: under = [.hair, .eyes, .eyebrows, .mouth, .accessories, .face].contains(q) && own.contains { reach(p, $0) < 0.92 }
                    case .hair, .eyes, .eyebrows, .mouth, .accessories, .clothing, .other: under = false
                    // Limbs run on past their joint with a round end, so turning them opens no gap.
                    default: under = own.contains { reach(p, $0) < 0.86 }
                    }
                    if under { a[x, y] = 1; r[x, y] = true }
                } }
                connect(&a, &r, s)
            }
            return Piece(part: part, alpha: a, rebuilt: r)
        }
    }

    /// Parts that share a joint overlap a little on both sides of it.
    private static func near(_ a: BodyPart, _ b: BodyPart) -> Bool { a.parent == b || b.parent == a }

    /// Rebuilt pixels only stay when they touch something real.
    private static func connect(_ a: inout Grid<Float>, _ r: inout Grid<Bool>, _ s: Double) {
        let w = a.w, h = a.h
        var seen = Grid<Bool>(w, h, false), queue: [Int] = []
        for i in a.v.indices where a.v[i] > 0.3 && !r.v[i] { seen.v[i] = true; queue.append(i) }
        var at = 0
        while at < queue.count {
            let i = queue[at], x = i % w, y = i / w; at += 1
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                let n = ny * w + nx
                if r.v[n], !seen.v[n] { seen.v[n] = true; queue.append(n) }
            }
        }
        for i in a.v.indices where r.v[i] && !seen.v[i] { r.v[i] = false; a.v[i] = 0 }
    }

    /// Gives stray specks to whatever surrounds them, so a part has no crumbs and no pinholes.
    static func clean(_ m: inout Grid<BodyPart?>) {
        let w = m.w, h = m.h, small = max(12, w * h / 2500)
        var seen = [Bool](repeating: false, count: w * h)
        for start in 0..<(w * h) where !seen[start] && m.v[start] != nil {
            let part = m.v[start]; var island = [start], at = 0, around: [BodyPart: Int] = [:]
            seen[start] = true
            while at < island.count {
                let i = island[at], x = i % w, y = i / w; at += 1
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let n = ny * w + nx
                    if m.v[n] == part { if !seen[n] { seen[n] = true; island.append(n) } } else if let o = m.v[n] { around[o, default: 0] += 1 }
                }
            }
            let tiny: Set<BodyPart> = [.eyes, .eyebrows, .mouth]
            if island.count < small, !tiny.contains(part!), let to = around.max(by: { $0.value < $1.value })?.key { for i in island { m.v[i] = to } }
        }
    }

    /// Fills colours outward from known pixels: averages on ever smaller copies of the picture, then back up. Smooth, with no seams.
    static func fill(_ color: Grid<SIMD3<Float>>, known: Grid<Bool>) -> Grid<SIMD3<Float>> {
        var levels: [(Grid<SIMD3<Float>>, Grid<Float>)] = []
        var c = color, k = Grid<Float>(known.w, known.h, 0)
        for i in k.v.indices { k.v[i] = known.v[i] ? 1 : 0; if !known.v[i] { c.v[i] = .zero } }
        levels.append((c, k))
        while c.w > 1 || c.h > 1 {
            let w = max(1, (c.w + 1) / 2), h = max(1, (c.h + 1) / 2)
            var nc = Grid(w, h, SIMD3<Float>.zero), nk = Grid<Float>(w, h, 0)
            for y in 0..<c.h { for x in 0..<c.w { let q = k[x, y]; nc[x / 2, y / 2] += c[x, y] * q; nk[x / 2, y / 2] += q } }
            for i in nc.v.indices where nk.v[i] > 0 { nc.v[i] /= nk.v[i]; nk.v[i] = min(1, nk.v[i]) }
            c = nc; k = nk; levels.append((c, k))
        }
        for l in stride(from: levels.count - 2, through: 0, by: -1) {
            let up = levels[l + 1].0
            for y in 0..<levels[l].0.h { for x in 0..<levels[l].0.w where levels[l].1[x, y] < 1 {
                let fx = max(0, min(Float(up.w - 1), (Float(x) - 0.5) / 2)), fy = max(0, min(Float(up.h - 1), (Float(y) - 0.5) / 2)), x0 = Int(fx), y0 = Int(fy), x1 = min(up.w - 1, x0 + 1), y1 = min(up.h - 1, y0 + 1), tx = fx - Float(x0), ty = fy - Float(y0)
                let v = (up[x0, y0] * (1 - tx) + up[x1, y0] * tx) * (1 - ty) + (up[x0, y1] * (1 - tx) + up[x1, y1] * tx) * ty, q = levels[l].1[x, y]
                levels[l].0[x, y] = levels[l].0[x, y] * q + v * (1 - q)
            } }
        }
        return levels[0].0
    }
}
