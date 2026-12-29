import CoreImage
import Foundation

/// Separates a figure in a video. Every part becomes the same clip with a mask video of its own, so the picture keeps its full quality and
/// trims, speed changes and undo keep working. Each part's anchor follows its joint from frame to frame, so it can be turned like a still part.
enum CharacterVideo {
    struct Made {
        /// Part and the file name of its mask video.
        var parts: [(BodyPart, String)]
        /// Source time and joint places in picture pixels from the centre, y down.
        var joints: [Joint: [(Double, CGPoint)]]
        var start: Double
        /// How many of the frames showed a figure.
        var found: Int, frames: Int
    }
    static let limits = "Works best with one person who stays in view. Areas hidden behind an arm or another part are not rebuilt in videos, so moving a part shows a gap where the camera never saw anything. Fast movement and crossed limbs give rougher edges; repair them with a mask on the part, which can be tracked."

    /// What the user corrected by hand on one frame, measured against the torso so it turns and grows with the figure.
    struct Fix {
        var offsets: [Joint: CGPoint] = [:]
        init(seen: [Joint: CGPoint], wanted: [Joint: CGPoint]) {
            guard let f = Fix.frame(seen) else { return }
            for (j, p) in wanted { if let q = seen[j], hypot(p.x - q.x, p.y - q.y) > 0.5 { offsets[j] = f.inverse.vector(p.x - q.x, p.y - q.y) } }
        }
        func apply(to j: [Joint: CGPoint]) -> [Joint: CGPoint] {
            guard !offsets.isEmpty, let f = Fix.frame(j) else { return j }
            var out = j; for (k, v) in offsets { if let p = j[k] { let d = f.vector(v.x, v.y); out[k] = CGPoint(x: p.x + d.x, y: p.y + d.y) } }
            return out
        }
        struct Turn { var a: Double, b: Double
            var inverse: Turn { let d = a * a + b * b; return Turn(a: a / d, b: -b / d) }
            func vector(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: a * x - b * y, y: b * x + a * y) }
        }
        private static func frame(_ j: [Joint: CGPoint]) -> Turn? {
            guard let n = j[.neck], let r = j[.root], hypot(r.x - n.x, r.y - n.y) > 1 else { return nil }
            return Turn(a: r.y - n.y, b: -(r.x - n.x))
        }
    }

    static func separate(_ ref: MediaRef, folder: URL, from a: Double, to b: Double, fps: Double, wanted: Set<BodyPart>, fix: Fix, progress: (Double) -> Void, stop: EditorStore.Stop) throws -> Made {
        let k = min(1, 960 / max(ref.width, ref.height)), n = max(1, Int(((b - a) * fps).rounded(.up)))
        guard let reader = VideoReader(url: folder.appendingPathComponent(ref.file), scale: k) else { throw AITools.Problem("The video could not be read.") }
        // Two bytes per grid pixel and frame go to a file, because a long clip would not fit in memory.
        let notes = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: notes.path, contents: nil); defer { try? FileManager.default.removeItem(at: notes) }
        let out = try FileHandle(forWritingTo: notes)
        let order = BodyPart.allCases, code = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, UInt8($0 + 1)) })
        var W = 0, H = 0, scale = 1.0, size = CGSize.zero, path: [Joint: [(Double, CGPoint)]] = [:], held: [Joint: CGPoint] = [:], found = 0, seen = [Int](repeating: 0, count: order.count + 1), radii: [Double] = []

        for i in 0..<n {
            if stop.asked { try? out.close(); throw CancellationError() }
            try autoreleasepool {
                let t = a + Double(i) / fps
                guard let img = reader.image(at: t, mode: .nearest), let cg = GPU.cgImage(img) else { if W > 0 { try out.write(contentsOf: Data(count: W * H * 2)); radii.append(radii.last ?? 1) }; return }
                size = CGSize(width: cg.width, height: cg.height)
                if W == 0 { let g = min(1, Double(CharacterReader.grid) / Double(max(cg.width, cg.height))); W = max(1, Int(Double(cg.width) * g)); H = max(1, Int(Double(cg.height) * g)); scale = g }
                var bytes = Data(count: W * H * 2)
                if let r = try? CharacterReader.read(cg), r.figure.alpha.w == W, r.figure.alpha.h == H {
                    found += 1
                    var f = r.figure
                    // A joint moves towards where it was seen instead of jumping, which removes the tremble of single frames.
                    for (j, p) in fix.apply(to: f.joints) { let q = held[j].map { CGPoint(x: $0.x * 0.35 + p.x * 0.65, y: $0.y * 0.35 + p.y * 0.65) } ?? p; held[j] = q; f.joints[j] = q }
                    var map = Separation.assign(f, color: r.color)
                    for q in map.v.indices { if let p = map.v[q] { map.v[q] = Separation.destination(p, wanted) } }
                    Separation.clean(&map)
                    bytes.withUnsafeMutableBytes { (d: UnsafeMutableRawBufferPointer) in
                        for q in 0..<(W * H) { if let p = map.v[q] { let c = code[p]!; d[q] = c; seen[Int(c)] += 1 }; d[W * H + q] = UInt8(max(0, min(255, f.alpha.v[q] * 255))) }
                    }
                }
                radii.append(max(2, (Separation.bones(held).first { $0.part == .head }?.r0 ?? 20) * 0.34))
                for (j, p) in held { path[j, default: []].append((t, CGPoint(x: (p.x / scale / Double(cg.width) - 0.5) * ref.width, y: (p.y / scale / Double(cg.height) - 0.5) * ref.height))) }
                try out.write(contentsOf: bytes)
            }
            progress(Double(i + 1) / Double(n) * 0.6)
        }
        try out.close()
        guard found > n / 8, W > 0 else { throw AITools.Problem("No clear figure was found in this video.") }
        let data = try Data(contentsOf: notes, options: .alwaysMapped), one = W * H * 2, frames = min(radii.count, data.count / one)
        // A part seen in only a handful of pixels is a mistake, not a part.
        let parts = BodyPart.stacking.filter { seen[Int(code[$0]!)] > max(20, W * H / 20000 * found) }
        guard !parts.isEmpty else { throw AITools.Problem("No body parts were recognised in this video.") }

        /// The part of each pixel at a frame. A pixel that changes for one frame only is a flicker and keeps its neighbours' answer.
        func labels(_ i: Int) -> [UInt8] {
            let at = data.startIndex + i * one
            var now = [UInt8](data[at..<(at + W * H)])
            guard i > 0, i < frames - 1 else { return now }
            let p = [UInt8](data[(at - one)..<(at - one + W * H)]), q = [UInt8](data[(at + one)..<(at + one + W * H)])
            for x in now.indices where p[x] == q[x] && now[x] != p[x] && p[x] != 0 && now[x] != 0 { now[x] = p[x] }
            return now
        }

        var files: [(BodyPart, String)] = [], group = 0
        let groups = stride(from: 0, to: parts.count, by: 4).map { Array(parts[$0..<min($0 + 4, parts.count)]) }, rect = CGRect(origin: .zero, size: size)
        do {
            for g in groups {
                // A few writers at a time: phones have only so many video encoders.
                let names = g.map { _ in UUID().uuidString + ".mov" }; files += zip(g, names)
                let writers = try names.map { try VideoWriter(url: folder.appendingPathComponent($0), size: size, fps: fps) }
                do {
                    guard let again = VideoReader(url: folder.appendingPathComponent(ref.file), scale: k) else { throw AITools.Problem("The video could not be read.") }
                    for i in 0..<frames {
                        if stop.asked { throw CancellationError() }
                        try autoreleasepool {
                            let map = labels(i), at = data.startIndex + i * one + W * H, alpha = [UInt8](data[at..<(at + W * H)]), t = a + Double(i) / fps
                            let guide = again.image(at: t, mode: .nearest) ?? CIImage(color: .black).cropped(to: rect)
                            for (p, w) in zip(g, writers) {
                                let m = mask(p, map, alpha, W, H, code) { j in path[j].flatMap { i < $0.count ? CGPoint(x: ($0[i].1.x / ref.width + 0.5) * Double(W), y: ($0[i].1.y / ref.height + 0.5) * Double(H)) : nil } } radius: { radii[i] }
                                try w.add(Mattes.refine(CharacterReader.image(m), guide: guide, to: rect))
                            }
                        }
                        progress(0.6 + 0.4 * (Double(group) + Double(i + 1) / Double(frames)) / Double(groups.count))
                    }
                    for w in writers { try w.finish() }
                } catch { writers.forEach { $0.cancel() }; throw error }
                group += 1
            }
        } catch { for f in files { try? FileManager.default.removeItem(at: folder.appendingPathComponent(f.1)) }; throw error }
        return Made(parts: files, joints: path.mapValues { Smooth.path($0) }, start: a, found: found, frames: n)
    }

    /// One part's mask. Parts reach a little into each other, and further around their shared joint, so no seam or gap shows when they turn.
    static func mask(_ part: BodyPart, _ map: [UInt8], _ alpha: [UInt8], _ W: Int, _ H: Int, _ code: [BodyPart: UInt8], joint: (Joint) -> CGPoint?, radius: () -> Double) -> Grid<Float> {
        var g = Grid<Float>(W, H, 0); let me = code[part]!
        for y in 0..<H { for x in 0..<W { let i = y * W + x; guard alpha[i] > 5 else { continue }
            var mine = map[i] == me
            if !mine { mine = (x > 0 && map[i - 1] == me) || (x < W - 1 && map[i + 1] == me) || (y > 0 && map[i - W] == me) || (y < H - 1 && map[i + W] == me) }
            if mine { g.v[i] = Float(alpha[i]) / 255 }
        } }
        let r = radius()
        for (o, at) in [(part, part.joint)] + BodyPart.allCases.filter({ $0.parent == part }).map({ ($0, $0.joint) }) {
            // Eyes, hair and the like share the head's joint but do not hinge on it.
            guard let at, let c = joint(at), ![.head, .neck].contains(at), o != .clothing else { continue }
            let near = Set([part, part.parent].compactMap { $0 } + BodyPart.allCases.filter { $0.parent == part }).compactMap { code[$0] }
            for y in max(0, Int(c.y - r))..<max(max(0, Int(c.y - r)), min(H, Int(c.y + r) + 1)) { for x in max(0, Int(c.x - r))..<max(max(0, Int(c.x - r)), min(W, Int(c.x + r) + 1)) where hypot(Double(x) - c.x, Double(y) - c.y) < r {
                let i = y * W + x; if near.contains(map[i]) { g.v[i] = max(g.v[i], Float(alpha[i]) / 255) }
            } }
        }
        return g
    }

    /// The layers for a clip that was separated.
    static func layers(_ m: Made, of l: Layer) -> [Layer] {
        let figure = UUID(); var ids: [BodyPart: UUID] = [:]
        var out = m.parts.enumerated().map { n, p -> Layer in
            var q = l; q.id = UUID(); q.name = p.0 == .other ? "Rest of \(l.name)" : p.0.title; q.parent = nil; q.effects = []; q.graph = nil; q.masks = []; q.matte = nil; q.key = nil; q.puppet = nil; q.blend = .normal; q.group = nil
            q.transform = Transform(); q.muted = true; q.cutout = p.1; q.cutoutStart = m.start; q.color = n % 6
            q.part = PartTag(part: p.0, source: nil, figure: figure); ids[p.0] = q.id
            if let j = p.0.joint, let path = m.joints[j] {
                let at = path.compactMap { s in l.timelineTime(source: s.0).map { (l.contentTime($0), s.1) } }.sorted { $0.0 < $1.0 }
                if let first = at.first {
                    func track(_ f: (CGPoint) -> Double) -> Animated { Animated(f(first.1), keys: stride(from: 0, to: at.count, by: 2).map { Keyframe(time: at[$0].0, value: f(at[$0].1), ease: .linear) }) }
                    // Anchor and position move together, so the part stays where the camera saw it until something turns it.
                    q.transform.anchorX = track { $0.x }; q.transform.x = q.transform.anchorX; q.transform.anchorY = track { $0.y }; q.transform.y = q.transform.anchorY
                }
            }
            return q
        }
        for i in out.indices { var up = out[i].part!.part.parent; while let u = up, ids[u] == nil { up = u.parent }; out[i].parent = up.flatMap { ids[$0] } }
        return out
    }
}
