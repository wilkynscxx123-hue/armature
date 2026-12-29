import CoreImage
import QuartzCore
import SwiftUI
import simd

/// Draws the current moment on the GPU, away from the main thread. When requests come faster than frames, only the newest is drawn.
final class PreviewSurface: UIView {
    struct Request { var project: Project; var comp: UUID; var time: Double; var options: Renderer.Options }
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metal: CAMetalLayer { layer as! CAMetalLayer }
    private let work = DispatchQueue(label: "preview", qos: .userInteractive)
    private let lock = NSLock()
    private var waiting: Request?, busy = false
    var renderer: Renderer?
    /// Seconds the last frame took.
    private(set) var cost = 0.0
    var onFrame: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        metal.device = GPU.device; metal.pixelFormat = .bgra8Unorm; metal.framebufferOnly = false; metal.isOpaque = true
        metal.colorspace = GPU.sRGB; metal.maximumDrawableCount = 3
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(_ r: Request) {
        lock.lock(); waiting = r; let start = !busy; if start { busy = true }; lock.unlock()
        if start { work.async { self.run() } }
    }

    private func run() {
        while true {
            lock.lock()
            guard let r = waiting else { busy = false; lock.unlock(); return }
            waiting = nil; lock.unlock()
            autoreleasepool { draw(r) }
        }
    }

    private func draw(_ r: Request) {
        guard let c = r.project.comp(r.comp), let renderer else { return }
        let w = (c.width * r.options.scale).rounded(), h = (c.height * r.options.scale).rounded()
        guard w >= 1, h >= 1 else { return }
        if metal.drawableSize != CGSize(width: w, height: h) { metal.drawableSize = CGSize(width: w, height: h) }
        let begin = CACurrentMediaTime()
        let img = renderer.image(r.project, comp: r.comp, at: r.time, options: r.options).composited(over: CIImage(color: CIColor(red: 0.13, green: 0.135, blue: 0.14)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)))
        guard let d = metal.nextDrawable(), let b = GPU.queue.makeCommandBuffer() else { return }
        GPU.draw(img, to: d.texture, commands: b)
        b.present(d); b.commit(); b.waitUntilCompleted()
        cost = CACurrentMediaTime() - begin
        if let onFrame { DispatchQueue.main.async(execute: onFrame) }
    }
}

struct PreviewPicture: UIViewRepresentable {
    var renderer: Renderer, request: PreviewSurface.Request
    func makeUIView(context: Context) -> PreviewSurface { let v = PreviewSurface(); v.renderer = renderer; return v }
    func updateUIView(_ v: PreviewSurface, context: Context) { v.renderer = renderer; v.show(request) }
}

/// What touches on the canvas do.
enum CanvasMode: Equatable { case move, pins, bones, brush, mask(UUID), draw(UUID) }

struct PreviewPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @Environment(\.displayScale) private var pixel
    @State private var from: (x: Double, y: Double, sx: Double, sy: Double, r: Double)?
    @State private var held: UUID?
    @State private var stroke: [CGPoint] = []
    @State private var joint: UUID?
    @State private var snapX = false
    @State private var snapY = false

    var body: some View {
        GeometryReader { g in
            let c = store.comp, fit = min(g.size.width / c.width, (g.size.height - 46) / c.height), size = CGSize(width: max(1, c.width * fit), height: max(1, c.height * fit))
            VStack(spacing: 0) {
                ZStack {
                    PreviewPicture(renderer: store.renderer, request: .init(project: store.project, comp: store.compID, time: store.time, options: .init(scale: scale(size, c), rebuilt: ui.showRebuilt && !store.isPlaying)))
                        .accessibilityElement().accessibilityLabel("Preview").accessibilityValue(clock(store.time, fps: store.project.fps)).accessibilityIdentifier("preview")
                    overlay(c, fit)
                }
                .frame(width: size.width, height: size.height)
                .coordinateSpace(.named("canvas"))
                .contentShape(Rectangle())
                .gesture(touch(c, fit))
                .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named("canvas")).onEnded { tap($0.location, c, fit) })
                .overlay { if store.layers.isEmpty { empty } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                transport
            }
        }
        .background(Ink.panel)
    }

    /// While playing, half the pixels are plenty and leave room for effects.
    private func scale(_ s: CGSize, _ c: Composition) -> Double {
        let full = min(1, s.width * pixel / c.width)
        return store.isPlaying ? min(full, 720 / min(c.width, c.height)) : full
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Text("Nothing here yet").font(Face.heading).foregroundStyle(.white)
            Text("Add a video, picture, text or shape with the yellow button.").font(Face.label).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
        }.padding(20).allowsHitTesting(false)
    }

    private var transport: some View {
        HStack(spacing: 2) {
            if !store.path.isEmpty { IconButton(.back, "Leave nested composition") { animate(Motion.stage) { store.closeComp() } } }
            Text(clock(store.time, fps: store.project.fps)).font(Face.clock(19)).foregroundStyle(Ink.text).accessibilityIdentifier("time")
            Text(clock(store.duration, fps: store.project.fps)).font(Face.clock(15)).foregroundStyle(Ink.faint)
            Spacer(minLength: 0)
            IconButton(.undo, "Undo") { animate(Motion.quick) { store.undo() } }.disabled(store.past.isEmpty).opacity(store.past.isEmpty ? 0.35 : 1)
            IconButton(.redo, "Redo") { animate(Motion.quick) { store.redo() } }.disabled(store.future.isEmpty).opacity(store.future.isEmpty ? 0.35 : 1)
            IconButton(store.isPlaying ? .pause : .play, store.isPlaying ? "Pause" : "Play", size: 26) { store.togglePlay() }.accessibilityIdentifier("play")
        }
        .padding(.horizontal, 10).frame(height: 46)
    }

    // MARK: Touch

    /// Canvas points to composition pixels from the centre.
    private func world(_ p: CGPoint, _ c: Composition, _ fit: Double) -> SIMD2<Double> { SIMD2(p.x / fit - c.width / 2, p.y / fit - c.height / 2) }
    private func screen(_ p: CGPoint, _ c: Composition, _ fit: Double) -> CGPoint { CGPoint(x: (p.x + c.width / 2) * fit, y: (p.y + c.height / 2) * fit) }

    private func corners(_ l: Layer, _ c: Composition) -> [CGPoint] {
        let s = Renderer.size(of: l, in: store.project, comp: c), m = c.world(l, at: store.time), cam = c.camera(at: store.time)
        return [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)].compactMap { cam.project(m.apply($0.0 * s.width / 2, $0.1 * s.height / 2)) }
    }
    private func polygon(_ p: [CGPoint]) -> Path { Path { q in q.addLines(p); q.closeSubpath() } }

    private func hit(_ at: CGPoint, _ c: Composition, _ fit: Double) -> UUID? {
        let p = world(at, c, fit)
        return c.layers.first { l in
            guard l.isActive(at: store.time), !l.hidden, !l.locked else { return false }
            switch l.content { case .adjustment, .camera, .solid: return false; default: break }
            let q = corners(l, c)
            return q.count == 4 && polygon(q).contains(CGPoint(x: p.x, y: p.y))
        }?.id
    }

    /// The part whose bone runs nearest to a canvas point. Boxes of parts overlap, and parts of a video all fill the frame, so boxes cannot tell.
    private func limb(_ at: CGPoint, _ c: Composition, _ fit: Double) -> UUID? {
        let p = world(at, c, fit), parts = c.layers.filter { $0.part != nil && !$0.locked && !$0.hidden && $0.isActive(at: store.time) }
        func joint(_ l: Layer) -> SIMD2<Double> { let k = l.contentTime(store.time), a = c.world(l, at: store.time).apply(l.transform.anchorX.at(k), l.transform.anchorY.at(k)); return SIMD2(a.x, a.y) }
        func far(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { let d = b - a, n = simd_length_squared(d), t = n > 0 ? min(1, max(0, simd_dot(p - a, d) / n)) : 0; return simd_length(p - a - d * t) }
        var best: (UUID, Double)?
        for l in parts {
            let a = joint(l), next = parts.filter { $0.parent == l.id }.map(joint), up = parts.first { $0.id == l.parent }.map(joint)
            // The last bone of a limb points on in the direction it came from.
            let ends = next.isEmpty ? [up.map { a + (a - $0) * 0.45 } ?? a] : next, d = ends.map { far(a, $0) }.min()!
            if d < best?.1 ?? .infinity { best = (l.id, d) }
        }
        return best.flatMap { $0.1 * fit < 46 ? $0.0 : nil }
    }

    /// A canvas point in the selected layer's own pixels.
    private func local(_ at: CGPoint, _ l: Layer, _ c: Composition, _ fit: Double) -> Point {
        let p = world(at, c, fit), q = c.world(l, at: store.time).inverse.apply(p.x, p.y)
        return Point(x: q.x, y: q.y)
    }

    private func tap(_ at: CGPoint, _ c: Composition, _ fit: Double) {
        if ui.canvas == .pins, let l = store.selected {
            let p = local(at, l, c, fit)
            let near = l.puppet?.pins.first { hypot($0.x.at(l.contentTime(store.time)) - p.x, $0.y.at(l.contentTime(store.time)) - p.y) * fit < 26 }
            if let near { ui.pin = near.id; return }
            var pin = Pin(at: p); pin.name = "Pin \((l.puppet?.pins.count ?? 0) + 1)"
            store.editLayer(l.id, "Add pin", sound: .keyframe) { l in var q = l.puppet ?? Puppet(); q.pins.append(pin); l.puppet = q }
            ui.pin = pin.id
            return
        }
        if case .draw(let id) = ui.canvas, let l = store.selected {
            let p = local(at, l, c, fit)
            store.editLayer(l.id, "Add mask point", sound: .tap) { l in if let i = l.masks.firstIndex(where: { $0.id == id }) { l.masks[i].points.append(PathPoint(p: p)) } }
            return
        }
        if ui.canvas == .brush, let l = store.selected, l.part != nil { let p = local(at, l, c, fit); stroke = [p.cg]; paint(c); return }
        let id = ui.canvas == .bones ? limb(at, c, fit) : hit(at, c, fit)
        animate(Motion.quick) { if let id { store.select(id) } else { store.selection = [] } }
        if id != nil { Sounds.shared.play(.tap) }
    }

    private func touch(_ c: Composition, _ fit: Double) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("canvas")).onChanged { v in drag(v, c, fit) }
            .onEnded { _ in if !stroke.isEmpty { paint(c) }; joint = nil; store.finishGesture(); from = nil; held = nil; animate(Motion.quick) { snapX = false; snapY = false } }
            .simultaneously(with: MagnifyGesture().simultaneously(with: RotateGesture()).onChanged { v in
                guard ui.canvas == .move, let l = store.selected else { return }
                begin(l)
                guard let f = from else { return }
                if let m = v.first?.magnification { store.set(.scaleX, f.sx * m, on: l.id, title: "Transform"); store.set(.scaleY, f.sy * m, on: l.id, title: "Transform") }
                if let r = v.second?.rotation { store.set(.rotation, f.r + r.degrees, on: l.id, title: "Transform") }
            }.onEnded { _ in store.finishGesture(); from = nil })
    }

    private func paint(_ c: Composition) {
        guard let l = store.selected, l.part != nil else { stroke = []; return store.fail("Select one part to paint on it.") }
        let points = stroke, tool = ui.brushTool, brush = ui.brush; stroke = []
        Task { await store.repaint(tool.title) { try PartEditor.paint(tool, points, brush, layer: l.id, in: $0, comp: $1, folder: $2) } }
    }

    private func begin(_ l: Layer) {
        guard from == nil else { return }
        let t = l.transform, k = l.contentTime(store.time)
        from = (t.x.at(k), t.y.at(k), t.scaleX.at(k), t.scaleY.at(k), t.rotation.at(k))
    }

    private func drag(_ v: DragGesture.Value, _ c: Composition, _ fit: Double) {
        if ui.canvas == .bones, held == nil, joint == nil {
            // A dot within reach is a joint; anywhere else on a part is its limb.
            let p = world(v.startLocation, c, fit)
            func far(_ l: Layer) -> Double { let k = l.contentTime(store.time), a = c.world(l, at: store.time).apply(l.transform.anchorX.at(k), l.transform.anchorY.at(k)); return hypot(a.x - p.x, a.y - p.y) * fit }
            let parts = c.layers.filter { $0.part != nil && !$0.locked && $0.isActive(at: store.time) }
            if let near = parts.min(by: { far($0) < far($1) }), far(near) < 15, store.selection.contains(near.id) { joint = near.id } else if let id = limb(v.startLocation, c, fit) { store.select(id); from = nil }
        }
        if held == nil, ui.canvas == .move, store.selected == nil || !polygon(corners(store.selected!, c)).contains({ let p = world(v.startLocation, c, fit); return CGPoint(x: p.x, y: p.y) }()) {
            if let id = hit(v.startLocation, c, fit) { store.select(id); from = nil }
        }
        guard let l = store.selected else { return }
        held = l.id
        let time = l.contentTime(store.time)
        switch ui.canvas {
        case .pins:
            let start = local(v.startLocation, l, c, fit), now = local(v.location, l, c, fit)
            if from == nil {
                guard let p = l.puppet?.pins.min(by: { hypot($0.x.at(time) - start.x, $0.y.at(time) - start.y) < hypot($1.x.at(time) - start.x, $1.y.at(time) - start.y) }), hypot(p.x.at(time) - start.x, p.y.at(time) - start.y) * fit < 40 else { return }
                ui.pin = p.id; from = (p.x.at(time), p.y.at(time), 1, 1, 0)
            }
            guard let f = from, let id = ui.pin else { return }
            store.set(.pin(id, .x), f.x + now.x - start.x, on: l.id, title: "Move pin"); store.set(.pin(id, .y), f.y + now.y - start.y, on: l.id, title: "Move pin")
        case .bones:
            if joint == l.id {
                // Moves the joint and leaves the picture where it is.
                let p = local(v.location, l, c, fit), t = store.time
                store.live("Move joint") { $0.setAnchor(l.id, x: p.x, y: p.y, at: t) }
                return
            }
            // Turn the limb around its joint so it follows the finger.
            begin(l)
            let m = c.world(l, at: store.time), a = m.apply(l.transform.anchorX.at(time), l.transform.anchorY.at(time)), p = world(v.startLocation, c, fit), q = world(v.location, c, fit)
            guard hypot(p.x - a.x, p.y - a.y) > 4, let f = from else { return }
            var d = (atan2(q.y - a.y, q.x - a.x) - atan2(p.y - a.y, p.x - a.x)) * 180 / .pi
            if d > 180 { d -= 360 }; if d < -180 { d += 360 }
            store.set(.rotation, f.r + d, on: l.id, title: "Turn \(l.name)")
        case .brush: let p = local(v.location, l, c, fit); if stroke.isEmpty { stroke = [local(v.startLocation, l, c, fit).cg] }; stroke.append(p.cg)
        case .mask(let id), .draw(let id):
            guard let m = l.masks.first(where: { $0.id == id }) else { return }
            if from == nil { from = (m.x.at(time), m.y.at(time), 1, 1, 0) }
            let a = local(v.startLocation, l, c, fit), b = local(v.location, l, c, fit)
            store.set(.mask(id, .x), from!.x + b.x - a.x, on: l.id, title: "Move mask"); store.set(.mask(id, .y), from!.y + b.y - a.y, on: l.id, title: "Move mask")
        case .move:
            begin(l)
            guard let f = from else { return }
            // Movement on screen, turned into the parent's own directions.
            let inv = (l.parent.flatMap { c.layer($0) }.map { c.world($0, at: store.time) } ?? matrix_identity_double4x4).inverse
            let a = inv.apply(0, 0), b = inv.apply(v.translation.width / fit, v.translation.height / fit)
            var x = f.x + b.x - a.x, y = f.y + b.y - a.y
            let reach = 7 / fit, sx = l.parent == nil && abs(x) < reach, sy = l.parent == nil && abs(y) < reach
            if sx { x = 0 }; if sy { y = 0 }
            if (sx && !snapX) || (sy && !snapY) { UISelectionFeedbackGenerator().selectionChanged() }
            snapX = sx; snapY = sy
            store.set(.x, x, on: l.id, title: "Move \(l.name)"); store.set(.y, y, on: l.id, title: "Move \(l.name)")
        }
    }

    // MARK: Overlay

    @ViewBuilder private func overlay(_ c: Composition, _ fit: Double) -> some View {
        Canvas { g, s in
            if snapX { g.fill(Path(CGRect(x: s.width / 2 - 0.5, y: 0, width: 1, height: s.height)), with: .color(Ink.mark)) }
            if snapY { g.fill(Path(CGRect(x: 0, y: s.height / 2 - 0.5, width: s.width, height: 1)), with: .color(Ink.mark)) }
            guard !store.isPlaying else { return }
            if ui.canvas == .bones { bones(&g, c, fit) }
            for l in c.layers where store.selection.contains(l.id) && l.isActive(at: store.time) {
                let q = corners(l, c).map { screen($0, c, fit) }
                guard q.count == 4 else { continue }
                if ui.canvas == .move { g.stroke(polygon(q), with: .color(.black.opacity(0.45)), lineWidth: 3.5); g.stroke(polygon(q), with: .color(Ink.mark), lineWidth: 1.5) }
                let k = l.contentTime(store.time), m = c.world(l, at: store.time), cam = c.camera(at: store.time)
                func at(_ x: Double, _ y: Double) -> CGPoint? { cam.project(m.apply(x, y)).map { screen($0, c, fit) } }
                if ui.canvas == .move, let a = at(l.transform.anchorX.at(k), l.transform.anchorY.at(k)) { dot(&g, a, 5, Ink.mark, hollow: true) }
                if ui.canvas == .pins { for p in l.puppet?.pins ?? [] { if let a = at(p.x.at(k), p.y.at(k)) { dot(&g, a, ui.pin == p.id ? 9 : 7, ui.pin == p.id ? Ink.mark : .white) } } }
                for mask in l.masks where ui.canvas == .mask(mask.id) || ui.canvas == .draw(mask.id) { outline(mask, k, &g, at) }
                path(l, c, fit, &g)
                if ui.canvas == .brush, !stroke.isEmpty {
                    let size = ui.brush.radius * 2 * fit * hypot(m.columns.0.x, m.columns.0.y)
                    g.stroke(Path { $0.addLines(stroke.compactMap { at($0.x, $0.y) }) }, with: .color((ui.brushTool == .erase ? Ink.playhead : Ink.mark).opacity(0.5)), style: StrokeStyle(lineWidth: size, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func dot(_ g: inout GraphicsContext, _ p: CGPoint, _ r: Double, _ color: Color, hollow: Bool = false) {
        let e = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        g.stroke(e, with: .color(.black.opacity(0.6)), lineWidth: 4)
        if hollow { g.stroke(e, with: .color(color), lineWidth: 2) } else { g.fill(e, with: .color(color)) }
    }

    private func outline(_ m: Mask, _ k: Double, _ g: inout GraphicsContext, _ at: (Double, Double) -> CGPoint?) {
        let a = m.rotation.at(k) * .pi / 180, w = m.width.at(k) / 2, h = m.height.at(k) / 2
        func put(_ x: Double, _ y: Double) -> CGPoint? { at(m.x.at(k) + x * cos(a) - y * sin(a), m.y.at(k) + x * sin(a) + y * cos(a)) }
        var pts: [CGPoint]
        switch m.shape {
        case .ellipse: pts = (0..<48).compactMap { let t = Double($0) / 48 * 2 * .pi; return put(cos(t) * w, sin(t) * h) }
        case .rectangle: pts = [put(-w, -h), put(w, -h), put(w, h), put(-w, h)].compactMap { $0 }
        case .path: pts = m.points.compactMap { put($0.p.x, $0.p.y) }
        }
        guard !pts.isEmpty else { return }
        g.stroke(polygon(pts), with: .color(.black.opacity(0.5)), lineWidth: 3.5); g.stroke(polygon(pts), with: .color(Ink.mark), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        if m.shape == .path { for p in pts { dot(&g, p, 5, .white) } }
    }

    /// The way the layer travels, with a tick for each frame so speed shows as spacing.
    private func path(_ l: Layer, _ c: Composition, _ fit: Double, _ g: inout GraphicsContext) {
        guard ui.canvas == .move, l.transform.x.isAnimated || l.transform.y.isAnimated else { return }
        let times = (l.transform.x.keys + l.transform.y.keys).map { $0.time - l.inset + l.start }
        guard let a = times.min(), let b = times.max(), b > a else { return }
        let n = min(240, max(2, Int((b - a) * store.project.fps))), cam = c.camera(at: store.time)
        func at(_ t: Double) -> CGPoint? { let k = l.contentTime(t); return cam.project(c.world(l, at: t).apply(l.transform.anchorX.at(k), l.transform.anchorY.at(k))).map { screen($0, c, fit) } }
        let pts = (0...n).compactMap { at(a + (b - a) * Double($0) / Double(n)) }
        g.stroke(Path { $0.addLines(pts) }, with: .color(Ink.mark.opacity(0.55)), lineWidth: 1)
        for p in pts { g.fill(Path(ellipseIn: CGRect(x: p.x - 1.3, y: p.y - 1.3, width: 2.6, height: 2.6)), with: .color(Ink.mark)) }
    }

    private func bones(_ g: inout GraphicsContext, _ c: Composition, _ fit: Double) {
        func joint(_ l: Layer) -> CGPoint { let k = l.contentTime(store.time), p = c.world(l, at: store.time).apply(l.transform.anchorX.at(k), l.transform.anchorY.at(k)); return screen(CGPoint(x: p.x, y: p.y), c, fit) }
        let parts = c.layers.filter { $0.part != nil && $0.isActive(at: store.time) }
        for l in parts {
            guard let p = l.parent.flatMap({ c.layer($0) }), p.part != nil else { continue }
            let a = joint(p), b = joint(l), d = hypot(b.x - a.x, b.y - a.y)
            guard d > 2 else { continue }
            let n = CGPoint(x: -(b.y - a.y) / d * min(6, d / 6), y: (b.x - a.x) / d * min(6, d / 6)), m = CGPoint(x: a.x + (b.x - a.x) * 0.2, y: a.y + (b.y - a.y) * 0.2)
            let bone = Path { q in q.move(to: a); q.addLine(to: CGPoint(x: m.x + n.x, y: m.y + n.y)); q.addLine(to: b); q.addLine(to: CGPoint(x: m.x - n.x, y: m.y - n.y)); q.closeSubpath() }
            g.fill(bone, with: .color(.white.opacity(0.32))); g.stroke(bone, with: .color(.black.opacity(0.55)), lineWidth: 1)
        }
        for l in parts { dot(&g, joint(l), store.selection.contains(l.id) ? 7 : 4.5, store.selection.contains(l.id) ? Ink.mark : .white) }
    }
}
