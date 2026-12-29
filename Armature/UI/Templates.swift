import SwiftUI

/// Projects to start from. They are built from ordinary layers, so everything in them can be changed.
enum Template: String, CaseIterable, Identifiable {
    case story, title, screens, quote, countdown, strap
    var id: String { rawValue }
    var title: String {
        switch self {
        case .story: return "Photo story"
        case .title: return "Kinetic title"
        case .screens: return "Three screens"
        case .quote: return "Quote"
        case .countdown: return "Countdown"
        case .strap: return "Name strap"
        }
    }
    /// A moment that shows it well.
    var still: Double { switch self { case .story: return 1.2; case .title: return 1.7; case .countdown: return 0.5; default: return 2.2 } }

    private static let ink = RGBA(r: 0.09, g: 0.1, b: 0.11), paper = RGBA(r: 0.93, g: 0.92, b: 0.88), yellow = RGBA(r: 0.97, g: 0.76, b: 0.12), rust = RGBA(r: 0.76, g: 0.3, b: 0.18), pine = RGBA(r: 0.16, g: 0.33, b: 0.33), clay = RGBA(r: 0.82, g: 0.62, b: 0.45)
    private static func keys(_ k: (Double, Double)...) -> Animated { Animated(k[0].1, keys: k.map { Keyframe(time: $0.0, value: $0.1, ease: .easeOut) }) }

    func build(name: String, width w: Double, height h: Double, fps: Double) -> Project {
        var p = Project(name: name, width: w, height: h, fps: fps), out: [Layer] = []
        let u = min(w, h) / 1080
        func slot(_ n: Int, _ c: RGBA, _ start: Double, _ long: Double) -> Layer { var l = Layer(name: "Picture \(n)", content: .solid(c), start: start, duration: long); l.color = n; return l }
        func text(_ s: String, _ size: Double, _ c: RGBA, _ start: Double, _ long: Double, y: Double = 0, _ move: TextSpec.Move = .rise, _ unit: TextSpec.Unit = .character) -> Layer {
            var t = TextSpec(); t.text = s; t.size = size * u; t.color = c; t.move = move; t.unit = unit; t.font = "HelveticaNeue-CondensedBlack"
            var l = Layer(name: s.replacingOccurrences(of: "\n", with: " "), content: .text(t), start: start, duration: long); l.transform.y = Animated(y * h); return l
        }
        func bar(_ bw: Double, _ bh: Double, _ c: RGBA, _ start: Double, _ long: Double) -> Layer {
            var s = ShapeSpec(); s.width = bw; s.height = bh; s.fill = c
            return Layer(name: "Bar", content: .shape(s), start: start, duration: long)
        }
        switch self {
        case .story:
            let colors = [Self.pine, Self.clay, Self.rust, Self.ink, Self.clay], cuts = ["inkReveal", "whipIn", "burnReveal", "zoomIn"]
            out = colors.enumerated().map { (i, c) -> Layer in
                var l = slot(i + 1, c, Double(i) * 2, 2.6)
                l.transform.scaleX = Self.keys((0, 1), (2.6, 1.12)); l.transform.scaleY = l.transform.scaleX
                if i > 0, var e = EffectLibrary.byID[cuts[i - 1]]?.instance() { e.values["progress"] = Self.keys((0, 0), (0.5, 1)); l.effects = [e] }
                return l
            }.reversed()
            out.insert(text("Our story", 190, Self.paper, 0.2, 1.9, .rise, .character), at: 0)
        case .title:
            let words = [("MAKE", Self.paper, Self.ink), ("IT", Self.ink, Self.yellow), ("MOVE", Self.paper, Self.rust)]
            for (i, v) in words.enumerated() {
                var back = Layer(name: "Colour \(i + 1)", content: .solid(v.2), start: Double(i) * 0.7, duration: i == 2 ? 2.6 : 0.8)
                back.transform.y = i == 0 ? Animated(0) : Self.keys((0, i == 1 ? h : -h), (0.22, 0))
                var t = text(v.0, 420, v.1, Double(i) * 0.7, i == 2 ? 2.6 : 0.7, .scale, .line)
                t.transform.rotation = Self.keys((0, i == 1 ? 9 : -7), (0.3, 0)); t.motionBlur = true
                out.insert(contentsOf: [t, back], at: 0)
            }
        case .screens:
            let tall = h > w
            for i in 0..<3 {
                var l = slot(i + 1, [Self.pine, Self.clay, Self.rust][i], Double(i) * 0.18, 5 - Double(i) * 0.18), m = Mask(shape: .rectangle)
                m.width = Animated(tall ? w : w / 3 - 8 * u); m.height = Animated(tall ? h / 3 - 8 * u : h)
                let at = Double(i - 1) * (tall ? h : w) / 3
                if tall { m.y = Animated(at); l.transform.x = Self.keys((0, i % 2 == 0 ? -w : w), (0.6, 0)) } else { m.x = Animated(at); l.transform.y = Self.keys((0, i % 2 == 0 ? -h : h), (0.6, 0)) }
                l.masks = [m]; out.append(l)
            }
        case .quote:
            var line = bar(150 * u, 14 * u, Self.yellow, 0.1, 4.9); line.transform.y = Animated(-0.2 * h); line.transform.scaleX = Self.keys((0, 0), (0.6, 1))
            out = [text("Small moves,\nmade often,\nbecome a film.", 128, Self.paper, 0.3, 4.7, .rise, .line), line, Layer(name: "Colour", content: .solid(Self.pine), duration: 5)]
        case .countdown:
            for i in 0..<5 {
                var t = text("\(5 - i)", 620, Self.paper, Double(i), 1, .none, .line)
                t.transform.scaleX = Self.keys((0, 1.5), (0.25, 1), (1, 0.92)); t.transform.scaleY = t.transform.scaleX; t.transform.opacity = Self.keys((0, 0), (0.12, 1)); out.append(t)
            }
            var s = ShapeSpec(); s.kind = .ellipse; s.width = 860 * u; s.height = 860 * u; s.fill = nil; s.stroke = Self.yellow; s.strokeWidth = 16 * u
            var ring = Layer(name: "Ring", content: .shape(s), duration: 5)
            if var e = EffectLibrary.byID["clockWipe"]?.instance() { e.values["progress"] = Animated(0, keys: (0..<5).flatMap { [Keyframe(time: Double($0), value: 0, ease: .linear), Keyframe(time: Double($0) + 0.98, value: 1, hold: true)] }); ring.effects = [e] }
            out += [ring, Layer(name: "Colour", content: .solid(Self.ink), duration: 5)]
        case .strap:
            var back = bar(720 * u, 150 * u, Self.ink, 0.4, 4.2), edge = bar(18 * u, 150 * u, Self.yellow, 0.3, 4.3)
            let y = 0.3 * h; back.transform.y = Animated(y); edge.transform.y = Animated(y); edge.transform.x = Animated(-369 * u)
            back.transform.anchorX = Animated(-360 * u); back.transform.x = Animated(-360 * u); back.transform.scaleX = Self.keys((0, 0), (0.45, 1))
            var name = text("Your name", 74, Self.paper, 0.7, 3.8, .slide, .character), job = text("What you do", 40, Self.yellow, 0.95, 3.5, .fade, .word)
            name.transform.y = Animated(y - 24 * u); job.transform.y = Animated(y + 42 * u)
            out = [job, name, edge, back, slot(1, Self.clay, 0, 5)]
        }
        for i in out.indices { out[i].color = i % 6 }
        p.edit(p.root) { $0.layers = out }
        return p
    }
}

/// Every template as a small moving picture, drawn by the real renderer.
struct TemplateRow: View {
    var width: Double, height: Double
    @Binding var picked: Template?
    private static let renderer = Renderer(frames: MediaStore(folder: FileManager.default.temporaryDirectory))
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                tile(nil)
                ForEach(Template.allCases) { tile($0) }
            }
        }
    }
    private func tile(_ t: Template?) -> some View {
        Button { animate(Motion.quick) { picked = t } } label: {
            VStack(alignment: .leading, spacing: 6) {
                Group {
                    if let t {
                        let p = t.build(name: "", width: width, height: height, fps: 30)
                        PreviewPicture(renderer: Self.renderer, request: .init(project: p, comp: p.root, time: t.still, options: .init(scale: 240 / max(width, height)))).allowsHitTesting(false)
                    } else { ZStack { Rectangle().fill(Ink.well); IconView(.plus, size: 24).foregroundStyle(Ink.soft) } }
                }
                .aspectRatio(width / height, contentMode: .fit).frame(height: 120).clipShape(Notched(cut: 7)).overlay(Notched(cut: 7).strokeBorder(picked == t ? Ink.mark : Ink.line, lineWidth: picked == t ? 2.5 : 1))
                Text(t?.title ?? "Empty").font(Face.small).foregroundStyle(picked == t ? Ink.text : Ink.soft)
            }.contentShape(Rectangle())
        }.buttonStyle(PressStyle()).accessibilityLabel(t?.title ?? "Empty project").accessibilityAddTraits(picked == t ? .isSelected : []).accessibilityIdentifier("template-\(t?.rawValue ?? "empty")")
    }
}
