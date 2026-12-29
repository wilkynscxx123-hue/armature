import CoreImage
import Foundation
import simd

/// Turns a project and a moment into a picture. It holds no project state, so preview, export and thumbnails share it.
final class Renderer {
    struct Options {
        /// Output pixels per canvas pixel.
        var scale = 1.0
        /// More motion blur samples.
        var final = false
        /// Layers to leave out, for example while the user edits a mask.
        var skip: Set<UUID> = []
        /// Shows only these layers.
        var solo: Set<UUID> = []
        /// Tints the areas that were invented behind other parts.
        var rebuilt = false
    }

    let frames: FrameSource
    init(frames: FrameSource) { self.frames = frames }

    private struct Pass {
        var project: Project
        var options: Options
        var depth = 0
        /// Time effects inside time effects would multiply without end.
        var allowTime = true
    }

    func image(_ project: Project, comp: UUID? = nil, at t: Double, options: Options = Options()) -> CIImage {
        guard let c = project.comp(comp ?? project.root) else { return .empty() }
        return canvas(c, t, Pass(project: project, options: options))
    }

    // MARK: Compositions

    private func canvasRect(_ c: Composition, _ s: Double) -> CGRect {
        CGRect(x: 0, y: 0, width: (c.width * s).rounded(), height: (c.height * s).rounded())
    }

    private func canvas(_ c: Composition, _ t: Double, _ pass: Pass, from first: Int = 0) -> CIImage {
        let rect = canvasRect(c, pass.options.scale)
        let bg = c.background.map { CIColor(red: $0.r, green: $0.g, blue: $0.b, alpha: $0.a, colorSpace: GPU.sRGB) ?? .black } ?? .clear
        var out = CIImage(color: bg).cropped(to: rect)
        guard pass.depth < 8 else { return out }
        let camera = c.camera(at: t)
        for i in stride(from: c.layers.count - 1, through: first, by: -1) {
            let l = c.layers[i]
            guard !l.hidden, l.isActive(at: t), !pass.options.skip.contains(l.id), pass.options.solo.isEmpty || pass.depth > 0 || pass.options.solo.contains(l.id) else { continue }
            // The layer below uses this one as its matte, so it is not drawn itself.
            if i + 1 < c.layers.count, c.layers[i + 1].matte != nil, c.layers[i + 1].isActive(at: t) { continue }
            let time = l.contentTime(t), opacity = min(1, max(0, l.transform.opacity.at(time)))
            if opacity <= 0 { continue }
            if case .adjustment = l.content {
                out = adjust(l, i, c, t, over: out, rect: rect, opacity: opacity, pass)
                continue
            }
            guard var img = placed(l, c, t, camera, pass)?.cropped(to: rect) else { continue }
            if let kind = l.matte, i > 0 {
                let clear = CIImage(color: .clear).cropped(to: rect)
                let above = c.layers[i - 1]
                let matte = (above.isActive(at: t) ? placed(above, c, t, camera, pass) : nil)?.cropped(to: rect).composited(over: clear) ?? clear
                img = Kernels.color("matteAlpha").apply(extent: rect, arguments: [img, matte, Float(kind == .luma || kind == .lumaInverted ? 1 : 0), Float(kind == .alphaInverted || kind == .lumaInverted ? 1 : 0)]) ?? img
            }
            img = EffectLibrary.opacity(img, opacity)
            out = img.applyingFilter(l.blend.filter, parameters: ["inputBackgroundImage": out]).cropped(to: rect)
        }
        return out
    }

    private func adjust(_ l: Layer, _ i: Int, _ c: Composition, _ t: Double, over below: CIImage, rect: CGRect, opacity: Double, _ pass: Pass) -> CIImage {
        let time = l.contentTime(t), s = pass.options.scale
        var changed = effects(l, on: below, at: time, unit: s, comp: c, t: t, pass) { [weak self] dt in
            guard let self, pass.allowTime else { return nil }
            var p = pass; p.allowTime = false
            return self.canvas(c, t + dt, p, from: i + 1)
        }.cropped(to: rect)
        if !l.masks.isEmpty {
            let centred = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
            let m = Drawing.masks(l.masks, at: time, extent: centred, density: s).transformed(by: CGAffineTransform(translationX: rect.width / 2, y: rect.height / 2))
            changed = changed.applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": below, "inputMaskImage": m])
        }
        return opacity >= 1 ? changed : below.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": changed, "inputTime": opacity]).cropped(to: rect)
    }

    // MARK: Layers

    /// Size of a layer's own picture in layer pixels.
    static func size(of l: Layer, in p: Project, comp c: Composition) -> CGSize {
        switch l.content {
        case .media(let id): return p.mediaRef(id).map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        case .text(let s): return Drawing.rect(s).size
        case .shape(let s): return Drawing.rect(s).size
        case .solid, .adjustment: return c.size
        case .comp(let id): return p.comp(id)?.size ?? .zero
        case .null, .camera: return CGSize(width: 120, height: 120)
        }
    }

    /// The layer on the canvas, with effects and motion blur but without opacity or blending.
    private func placed(_ l: Layer, _ c: Composition, _ t: Double, _ camera: Camera, _ pass: Pass) -> CIImage? {
        let s = pass.options.scale, world = c.world(l, at: t)
        // Draw larger layers with more detail. Steps keep the caches useful while a layer grows.
        let grow = max(simd_length(world.columns.0), simd_length(world.columns.1))
        let step = pow(2, (log2(max(0.02, min(4, grow))) * 2).rounded(.up) / 2)
        let density = s * step
        guard let (img, k) = content(l, c, t, density, pass) else { return nil }
        let threeD = c.isThreeD(l, at: t) || !camera.isDefault
        func put(_ m: Mat, _ cam: Camera) -> CIImage? { threeD ? perspective(img, m, cam, k, c, s) : img.transformed(by: affine(m, k, c, s)) }
        guard l.motionBlur else { return put(world, camera) }
        let shutter = 0.5 / pass.project.fps, n = pass.options.final ? 16 : 6
        let mats = (0..<n).map { c.world(l, at: t + (Double($0) / Double(n - 1) - 0.5) * shutter) }
        let moved = mats.contains { m in (0..<4).contains { simd_distance(m[$0], mats[0][$0]) > 1e-3 } } || !camera.isDefault
        guard moved else { return put(world, camera) }
        let rect = canvasRect(c, s)
        var sum = CIImage(color: .clear).cropped(to: rect)
        for (i, m) in mats.enumerated() {
            let cam = camera.isDefault ? camera : c.camera(at: t + (Double(i) / Double(n - 1) - 0.5) * shutter)
            guard let one = put(m, cam)?.cropped(to: rect) else { continue }
            let full = one.composited(over: CIImage(color: .clear).cropped(to: rect))
            // Running average: each new sample gets its equal share.
            sum = sum.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": full, "inputTime": 1 / Double(i + 1)]).cropped(to: rect)
        }
        return sum
    }

    private func affine(_ m: Mat, _ k: Double, _ c: Composition, _ s: Double) -> CGAffineTransform {
        let f = s / k
        return CGAffineTransform(a: m[0].x * f, b: -m[0].y * f, c: -m[1].x * f, d: m[1].y * f, tx: (m[3].x + c.width / 2) * s, ty: (c.height / 2 - m[3].y) * s)
    }

    private func perspective(_ img: CIImage, _ m: Mat, _ cam: Camera, _ k: Double, _ c: Composition, _ s: Double) -> CIImage? {
        let e = img.extent
        func corner(_ x: CGFloat, _ y: CGFloat) -> CIVector? {
            cam.project(m.apply(x / k, -y / k)).map { CIVector(x: ($0.x + c.width / 2) * s, y: (c.height / 2 - $0.y) * s) }
        }
        guard let a = corner(e.minX, e.maxY), let b = corner(e.maxX, e.maxY), let d = corner(e.maxX, e.minY), let f = corner(e.minX, e.minY) else { return nil }
        // Seen exactly from the side there is nothing to show, and the filter would divide by zero.
        let area = abs((b.x - a.x) * (d.y - a.y) - (d.x - a.x) * (b.y - a.y)) + abs((d.x - a.x) * (f.y - a.y) - (f.x - a.x) * (d.y - a.y))
        guard area > 0.5 else { return nil }
        return img.applyingFilter("CIPerspectiveTransform", parameters: ["inputTopLeft": a, "inputTopRight": b, "inputBottomRight": d, "inputBottomLeft": f])
    }

    /// The layer's own picture after masks, puppet and effects: layer space times the returned density, centre origin, y up.
    private func content(_ l: Layer, _ c: Composition, _ t: Double, _ density: Double, _ pass: Pass) -> (CIImage, Double)? {
        let time = l.contentTime(t)
        guard let (img, k) = base(l, c, time, density, pass) else { return nil }
        guard !l.effects.isEmpty || l.graph != nil else { return (img, k) }
        let out = effects(l, on: img, at: time, unit: k, comp: c, t: t, pass) { [weak self] dt in
            self?.base(l, c, time + dt, density, pass)?.0
        }
        return (out, k)
    }

    private func base(_ l: Layer, _ c: Composition, _ time: Double, _ density: Double, _ pass: Pass) -> (CIImage, Double)? {
        guard var (img, k) = source(l, c, time, density, pass) else { return nil }
        if let name = l.cutout, let m = name.hasSuffix(".mov") ? frames.image(MediaRef(name: "", file: name, kind: .video, width: 1, height: 1), at: l.sourceTime(content: time) - l.cutoutStart, scale: 1, mode: .nearest) : frames.file(name) {
            let e = img.extent, fit = m.transformed(by: CGAffineTransform(scaleX: e.width / m.extent.width, y: e.height / m.extent.height)).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            img = Kernels.color("matteAlpha").apply(extent: e, arguments: [img, fit, Float(1), Float(0)]) ?? img
        }
        if pass.options.rebuilt, let name = l.part?.rebuiltMask, let m = frames.file(name) {
            let e = img.extent, fit = m.transformed(by: CGAffineTransform(scaleX: e.width / m.extent.width, y: e.height / m.extent.height)).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
            img = CIImage(color: CIColor(red: 1, green: 0.2, blue: 0.15)).cropped(to: e).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": img]).applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": img, "inputMaskImage": fit])
        }
        if let key = l.key {
            img = Kernels.color(key.kind == .chroma ? "chromaKey" : "lumaKey").apply(extent: img.extent, arguments: [
                img, CIVector(cgRect: img.extent), Float(0), CIVector(x: key.color.r, y: key.color.g, z: key.color.b, w: 1),
                CIVector(x: key.tolerance, y: key.softness, z: key.spill, w: key.inverted ? 1 : 0),
            ]) ?? img
        }
        if !l.masks.isEmpty {
            let m = Drawing.masks(l.masks, at: time, extent: img.extent, density: k)
            img = Kernels.color("matteAlpha").apply(extent: img.extent, arguments: [img, m, Float(1), Float(0)]) ?? img
        }
        if let k = l.look, k.amount > 0, let look = frames.look(k.file) { img = look.apply(to: img, k.amount) }
        if let p = l.puppet, !p.pins.isEmpty { img = PuppetWarp.apply(p, to: img, at: time, density: k) }
        return (img, k)
    }

    private func source(_ l: Layer, _ c: Composition, _ time: Double, _ density: Double, _ pass: Pass) -> (CIImage, Double)? {
        func centred(_ i: CIImage) -> CIImage { i.transformed(by: CGAffineTransform(translationX: -i.extent.midX, y: -i.extent.midY)) }
        switch l.content {
        case .media(let id):
            guard let ref = pass.project.mediaRef(id), ref.width > 0,
                  let img = frames.image(ref, at: l.sourceTime(content: time), scale: min(1, density), mode: l.frameMode), img.extent.width > 0 else { return nil }
            return (centred(img), img.extent.width / ref.width)
        case .text(let s): return Drawing.text(s, at: time, density: density).map { ($0, density) }
        case .shape(let s): return Drawing.shape(s, density: density).map { ($0, density) }
        case .solid(let v):
            let r = CGRect(x: -c.width / 2 * density, y: -c.height / 2 * density, width: c.width * density, height: c.height * density)
            return (CIImage(color: CIColor(red: v.r, green: v.g, blue: v.b, alpha: v.a, colorSpace: GPU.sRGB) ?? .black).cropped(to: r), density)
        case .comp(let id):
            guard let inner = pass.project.comp(id) else { return nil }
            var p = pass; p.depth += 1; p.options.scale = density; p.options.skip = []
            return (centred(canvas(inner, l.sourceTime(content: time), p)), density)
        case .adjustment, .null, .camera: return nil
        }
    }

    // MARK: Effects

    private func effects(_ l: Layer, on img: CIImage, at time: Double, unit: Double, comp: Composition, t: Double, _ pass: Pass, sample: @escaping (Double) -> CIImage?) -> CIImage {
        guard let g = l.graph else {
            return l.effects.reduce(img) { apply($1, to: $0, time, unit, sample) }
        }
        var done: [UUID: CIImage] = [:], begun = Set<UUID>()
        func value(_ id: UUID) -> CIImage? {
            if let d = done[id] { return d }
            // The editor refuses loops, but a damaged file may hold one.
            guard begun.insert(id).inserted, let n = g.nodes.first(where: { $0.id == id }) else { return nil }
            func input(_ i: Int) -> CIImage? { g.wires.first { $0.to == id && $0.input == i }.flatMap { value($0.from) } }
            let out: CIImage?
            switch n.kind {
            case .source: out = img
            case .output: out = input(0)
            case .effect(let e): out = input(0).map { apply(e, to: $0, time, unit, sample) }
            case .merge(let mode, let amount):
                switch (input(0), input(1)) {
                case (let a?, let b?): out = EffectLibrary.opacity(b, amount).applyingFilter(mode.filter, parameters: ["inputBackgroundImage": a])
                case (let a, let b): out = a ?? b
                }
            case .matte:
                out = input(0).map { a in input(1).flatMap { Kernels.color("matteAlpha").apply(extent: a.extent, arguments: [a, $0.composited(over: CIImage(color: .black).cropped(to: a.extent)), Float(1), Float(0)]) } ?? a }
            case .layer(let other):
                // The other layer's own picture, without its effects, so two graphs can use each other.
                out = other == l.id ? img : comp.layer(other).flatMap { o in
                    self.base(o, comp, o.contentTime(t), unit, pass).map { $0.0.transformed(by: CGAffineTransform(scaleX: unit / $0.1, y: unit / $0.1)).transformed(by: CGAffineTransform(translationX: img.extent.midX, y: img.extent.midY)) }
                }
            }
            done[id] = out
            return out
        }
        return g.nodes.first { $0.kind == .output }.flatMap { value($0.id) } ?? img
    }

    private func apply(_ e: EffectInstance, to img: CIImage, _ time: Double, _ unit: Double, _ sample: @escaping (Double) -> CIImage?) -> CIImage {
        guard e.enabled, let d = EffectLibrary.byID[e.effect], !img.extent.isEmpty, !img.extent.isInfinite else { return img }
        var rect = img.extent
        let values = Dictionary(uniqueKeysWithValues: d.params.map { p in (p.key, min(p.range.upperBound, max(p.range.lowerBound, e.values[p.key]?.at(time) ?? p.initial))) })
        // These reach past the picture's edge. Crops and corners must not: they measure from it.
        if d.category == .glow || ["dropShadow", "alphaOutline", "longShadow"].contains(d.id) || (d.id == "gaussian" && values["keep edges?"]! < 0.5) {
            let pad = min(320 * unit, max(rect.width, rect.height) * 0.6)
            rect = rect.insetBy(dx: -pad, dy: -pad)
        }
        let out = d.apply(EffectInput(image: img, rect: rect.integral, time: time, unit: unit, values: values, sample: sample))
        return out.extent.isInfinite ? out.cropped(to: rect) : out
    }
}
