import CoreImage
import CoreText
import UIKit

/// Draws text, shapes and masks into pictures. Every result is in layer space times `density`, centre origin, y up.
enum Drawing {
    private static let cache: NSCache<NSString, CIImage> = { let c = NSCache<NSString, CIImage>(); c.totalCostLimit = 160 << 20; return c }()

    private static func draw(_ key: String?, _ rect: CGRect, _ density: Double, _ body: (CGContext) -> Void) -> CIImage? {
        if let key, let hit = cache.object(forKey: key as NSString) { return hit }
        // 6144 keeps a huge layer inside what every supported GPU can hold.
        let k = min(density, 6144 / max(rect.width, rect.height, 1))
        let w = Int((rect.width * k).rounded(.up)), h = Int((rect.height * k).rounded(.up))
        guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: GPU.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Drawing uses layer pixels with y down.
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: k, y: -k); c.translateBy(x: -rect.minX, y: -rect.minY)
        body(c)
        guard let cg = c.makeImage() else { return nil }
        let back = density / k
        let out = CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: rect.minX * k, y: -rect.minY * k - CGFloat(h)).concatenating(CGAffineTransform(scaleX: back, y: back)))
        if let key { cache.setObject(out, forKey: key as NSString, cost: w * h * 4) }
        return out
    }

    // MARK: Paths

    static func path(_ points: [PathPoint], closed: Bool) -> CGPath {
        let p = CGMutablePath()
        guard let first = points.first else { return p }
        p.move(to: first.p.cg)
        func curve(_ a: PathPoint, _ b: PathPoint) {
            p.addCurve(to: b.p.cg, control1: CGPoint(x: a.p.x + a.handleOut.x, y: a.p.y + a.handleOut.y), control2: CGPoint(x: b.p.x + b.handleIn.x, y: b.p.y + b.handleIn.y))
        }
        for i in 1..<max(1, points.count) { curve(points[i - 1], points[i]) }
        if closed, points.count > 1 { curve(points[points.count - 1], first); p.closeSubpath() }
        return p
    }

    static func path(_ s: ShapeSpec) -> CGPath {
        let r = CGRect(x: -s.width / 2, y: -s.height / 2, width: s.width, height: s.height)
        switch s.kind {
        case .rectangle:
            let c = min(max(0, s.corner), min(r.width, r.height) / 2)
            return CGPath(roundedRect: r, cornerWidth: c, cornerHeight: c, transform: nil)
        case .ellipse: return CGPath(ellipseIn: r, transform: nil)
        case .line:
            let p = CGMutablePath(); p.move(to: CGPoint(x: r.minX, y: 0)); p.addLine(to: CGPoint(x: r.maxX, y: 0)); return p
        case .polygon, .star:
            let n = max(3, s.sides), count = s.kind == .star ? n * 2 : n, p = CGMutablePath()
            for i in 0..<count {
                let a = Double(i) / Double(count) * 2 * .pi - .pi / 2, k = s.kind == .star && i % 2 == 1 ? s.innerRadius : 1
                let q = CGPoint(x: cos(a) * r.width / 2 * k, y: sin(a) * r.height / 2 * k)
                if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
            }
            p.closeSubpath(); return p
        case .path: return path(s.points, closed: s.closed)
        }
    }

    static func rect(_ s: ShapeSpec) -> CGRect {
        let b = path(s).boundingBoxOfPath, pad = (s.stroke == nil && s.kind != .line ? 0 : s.strokeWidth) + 1
        return b.isNull ? .zero : symmetric(b.insetBy(dx: -pad, dy: -pad))
    }
    /// Grown so the centre stays at the layer's own centre.
    private static func symmetric(_ r: CGRect) -> CGRect {
        let w = max(abs(r.minX), abs(r.maxX)).rounded(.up), h = max(abs(r.minY), abs(r.maxY)).rounded(.up)
        return CGRect(x: -w, y: -h, width: w * 2, height: h * 2)
    }

    static func shape(_ s: ShapeSpec, density: Double) -> CIImage? {
        let r = rect(s)
        guard r.width > 0 else { return nil }
        return draw("shape \(s.hashValue) \(density)", r, density) { c in
            let p = path(s)
            if let f = s.fill, s.kind != .line { c.addPath(p); c.setFillColor(cg(f)); c.fillPath() }
            if let k = s.stroke ?? (s.kind == .line ? s.fill : nil), s.strokeWidth > 0 {
                c.addPath(p); c.setStrokeColor(cg(k)); c.setLineWidth(s.strokeWidth); c.setLineJoin(.round); c.setLineCap(.round); c.strokePath()
            }
        }
    }

    static func cg(_ c: RGBA) -> CGColor { CGColor(colorSpace: GPU.sRGB, components: [c.r, c.g, c.b, c.a])! }

    // MARK: Masks

    /// White where the layer stays visible, covering `extent`.
    static func masks(_ masks: [Mask], at t: Double, extent: CGRect, density k: Double) -> CIImage {
        var out: CIImage?
        let layer = CGRect(x: extent.minX / k, y: -extent.maxY / k, width: extent.width / k, height: extent.height / k)
        for m in masks {
            let v = Dictionary(uniqueKeysWithValues: MaskProp.allCases.map { ($0, m[$0].at(t)) })
            let key = "mask \(m.shape) \(m.inverted) \(m.points.hashValue) \(MaskProp.allCases.map { "\(v[$0]!)" }.joined(separator: " ")) \(layer) \(k)"
            guard var img = draw(key, layer, k, { c in
                c.setFillColor(gray: m.inverted ? 1 : 0, alpha: 1); c.fill(layer)
                var place = CGAffineTransform(rotationAngle: v[.rotation]! * .pi / 180).concatenating(CGAffineTransform(translationX: v[.x]!, y: v[.y]!))
                let w = max(0, v[.width]!), h = max(0, v[.height]!)
                let box = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
                let raw: CGPath
                switch m.shape {
                case .ellipse: raw = CGPath(ellipseIn: box, transform: nil)
                case .rectangle: raw = CGPath(rect: box, transform: nil)
                case .path: raw = path(m.points, closed: true)
                }
                guard let p = raw.copy(using: &place) else { return }
                let inside: CGFloat = m.inverted ? 0 : 1, e = v[.expansion]!
                c.addPath(p); c.setFillColor(gray: inside, alpha: 1); c.fillPath()
                if e != 0 { c.addPath(p); c.setStrokeColor(gray: e > 0 ? inside : 1 - inside, alpha: 1); c.setLineWidth(abs(e) * 2); c.setLineJoin(.round); c.strokePath() }
            }) else { continue }
            if v[.feather]! > 0 { img = img.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": v[.feather]! * k / 2]).cropped(to: extent) }
            let o = min(1, max(0, v[.opacity]!))
            if o < 1 {
                let lift = m.mode == .add ? 0.0 : m.mode == .subtract ? 0.0 : 1 - o
                img = img.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: o, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: o, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: o, w: 0), "inputBiasVector": CIVector(x: lift, y: lift, z: lift, w: 0)])
            }
            // The first mask starts from nothing when it adds and from everything when it cuts.
            let base = out ?? CIImage(color: m.mode == .add ? .black : .white).cropped(to: extent)
            out = Kernels.color("maskCombine").apply(extent: extent, arguments: [base, img, Float(m.mode == .add ? 0 : m.mode == .subtract ? 1 : 2)])
        }
        return out ?? CIImage(color: .white).cropped(to: extent)
    }

    // MARK: Text

    private struct Glyph { var path: CGPath?; var glyph: CGGlyph; var font: CTFont; var at: CGPoint; var unit: Int; var box: CGRect }
    private struct Layout { var glyphs: [Glyph]; var units: [CGRect]; var bounds: CGRect }
    private static let layouts: NSCache<NSString, Box<Layout>> = { let c = NSCache<NSString, Box<Layout>>(); c.countLimit = 60; return c }()

    private static func layout(_ s: TextSpec) -> Layout {
        let key = "\(s.text)|\(s.font)|\(s.size)|\(s.tracking)|\(s.lineSpacing)|\(s.align)|\(s.unit)" as NSString
        if let hit = layouts.object(forKey: key) { return hit.value }
        let font = CTFontCreateWithName(s.font as CFString, max(1, s.size), nil)
        let lineHeight = (CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)) * s.lineSpacing
        let lines = s.text.components(separatedBy: "\n").map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [.font: font, .kern: s.tracking])) }
        let total = lineHeight * Double(lines.count)
        var glyphs: [Glyph] = [], units: [CGRect] = [], unitCount = 0
        for (n, line) in lines.enumerated() {
            let text = Array(s.text.components(separatedBy: "\n")[n].utf16)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil) - (text.isEmpty ? 0 : s.tracking)
            let x0 = s.align == .left ? 0 : s.align == .center ? -width / 2 : -width
            let y = -total / 2 + lineHeight * Double(n) + CTFontGetAscent(font)
            var word = unitCount - 1, wasSpace = true
            var wordAt = [Int](repeating: 0, count: text.count + 1)
            for (i, ch) in text.enumerated() {
                let space = ch == 32 || ch == 9
                if !space && wasSpace { word += 1 }
                wasSpace = space; wordAt[i] = max(word, unitCount)
            }
            var used = unitCount - 1
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                var g = [CGGlyph](repeating: 0, count: count), p = [CGPoint](repeating: .zero, count: count), idx = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(), &g); CTRunGetPositions(run, CFRange(), &p); CTRunGetStringIndices(run, CFRange(), &idx)
                // Emoji and other scripts come back in a different font.
                let f = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
                for i in 0..<count {
                    let ch = idx[i] < text.count ? text[idx[i]] : 32
                    if ch == 32 || ch == 9 { continue }
                    let unit: Int
                    switch s.unit {
                    case .whole: unit = 0
                    case .line: unit = n
                    case .word: unit = wordAt[idx[i]]
                    case .character: unit = used + 1
                    }
                    used = max(used, unit)
                    let at = CGPoint(x: x0 + p[i].x, y: y - p[i].y)
                    var glyph = g[i]
                    let b = CTFontGetBoundingRectsForGlyphs(f, .default, &glyph, nil, 1)
                    let box = CGRect(x: at.x + b.minX, y: at.y - b.maxY, width: b.width, height: b.height)
                    while units.count <= unit { units.append(.null) }
                    units[unit] = units[unit].union(box)
                    glyphs.append(Glyph(path: CTFontCreatePathForGlyph(f, glyph, nil), glyph: glyph, font: f, at: at, unit: unit, box: box))
                }
            }
            if s.unit == .word || s.unit == .character { unitCount = used + 1 }
        }
        // Shift left and right aligned text so the block is centred on the layer.
        var bounds = glyphs.reduce(CGRect.null) { $0.union($1.box) }
        if bounds.isNull { bounds = CGRect(x: -s.size / 2, y: -s.size / 2, width: s.size, height: s.size) }
        let dx = -bounds.midX, dy = -bounds.midY
        for i in glyphs.indices { glyphs[i].at.x += dx; glyphs[i].at.y += dy; glyphs[i].box = glyphs[i].box.offsetBy(dx: dx, dy: dy) }
        let out = Layout(glyphs: glyphs, units: units.map { $0.isNull ? .zero : $0.offsetBy(dx: dx, dy: dy) }, bounds: bounds.offsetBy(dx: dx, dy: dy))
        layouts.setObject(Box(out), forKey: key)
        return out
    }

    static func rect(_ s: TextSpec) -> CGRect {
        let pad = s.strokeWidth * 2 + s.extrude + (s.shadowOpacity > 0 ? s.shadowBlur * 2 + max(abs(s.shadowX), abs(s.shadowY)) : 0) + 4
        return symmetric(layout(s).bounds.insetBy(dx: -pad, dy: -pad))
    }

    /// Seconds the whole reveal takes.
    static func revealLength(_ s: TextSpec) -> Double {
        // A typed letter appears at once, so only the pauses between letters take time.
        if s.move == .typewriter { return max(0.01, s.stagger * Double(layout(s).units.count)) }
        return s.move == .none ? 0 : s.moveDuration + s.stagger * Double(max(0, layout(s).units.count - 1))
    }

    static func text(_ s: TextSpec, at c: Double, density: Double) -> CIImage? {
        let l = layout(s), length = revealLength(s)
        let elapsed = s.progress.map { $0.at(c) * length } ?? c
        let still = s.move == .none || (elapsed >= length && s.move != .wave)
        let reach = s.move == .none ? 0 : s.size * (s.move == .scatter ? 3 : 1.2)
        let r = rect(s).insetBy(dx: -reach, dy: -reach)
        return draw(still ? "text \(s.hashValue) \(density)" : nil, r, density) { g in
            for pass in 0..<2 {
                // Outline and depth go down first so neighbours never cover the fill.
                if pass == 0 && s.strokeWidth <= 0 && s.extrude <= 0 && s.shadowOpacity <= 0 { continue }
                for glyph in l.glyphs {
                    let state = still ? UnitState() : unitState(s, glyph.unit, elapsed, c)
                    if state.alpha <= 0.001 { continue }
                    let u = l.units[glyph.unit]
                    g.saveGState()
                    g.translateBy(x: u.midX + state.x, y: u.midY + state.y)
                    g.rotate(by: state.turn * .pi / 180)
                    g.scaleBy(x: state.sx, y: state.sy)
                    g.translateBy(x: -u.midX, y: -u.midY)
                    g.setAlpha(state.alpha)
                    // Blur by drawing far outside the picture and letting only the soft shadow land inside it.
                    if state.blur > 0.5 {
                        let far = r.width * 3
                        g.setShadow(offset: CGSize(width: far * density, height: 0), blur: state.blur * density, color: cg(s.color))
                        g.translateBy(x: -far, y: 0)
                    }
                    paint(glyph, s, l.bounds, pass, density, g)
                    g.restoreGState()
                }
            }
        }
    }

    private static func paint(_ glyph: Glyph, _ s: TextSpec, _ bounds: CGRect, _ pass: Int, _ density: Double, _ g: CGContext) {
        guard let raw = glyph.path else {
            if pass == 1 {
                g.saveGState(); g.translateBy(x: glyph.at.x, y: glyph.at.y); g.scaleBy(x: 1, y: -1); g.textMatrix = .identity
                var id = glyph.glyph, p = CGPoint.zero
                CTFontDrawGlyphs(glyph.font, &id, &p, 1, g); g.restoreGState()
            }
            return
        }
        var m = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: glyph.at.x, ty: glyph.at.y)
        guard let p = raw.copy(using: &m) else { return }
        if pass == 0 {
            if s.shadowOpacity > 0 {
                g.saveGState()
                var c = RGBA.black; c.a = s.shadowOpacity
                g.setShadow(offset: CGSize(width: s.shadowX * density, height: -s.shadowY * density), blur: s.shadowBlur * density, color: cg(c))
                g.addPath(p); g.setFillColor(cg(s.strokeWidth > 0 ? s.strokeColor : s.color)); g.fillPath()
                g.restoreGState()
            }
            if s.extrude > 0 {
                let a = s.extrudeAngle * .pi / 180, steps = max(1, Int(s.extrude.rounded(.up)))
                g.setFillColor(cg(s.extrudeColor))
                for i in stride(from: steps, to: 0, by: -1) {
                    let d = s.extrude * Double(i) / Double(steps)
                    g.saveGState(); g.translateBy(x: cos(a) * d, y: sin(a) * d); g.addPath(p); g.fillPath(); g.restoreGState()
                }
            }
            if s.strokeWidth > 0 {
                g.addPath(p); g.setStrokeColor(cg(s.strokeColor)); g.setLineWidth(s.strokeWidth * 2); g.setLineJoin(.round); g.strokePath()
            }
            return
        }
        g.addPath(p)
        if let end = s.gradientTo, let ramp = CGGradient(colorsSpace: GPU.sRGB, colors: [cg(s.color), cg(end)] as CFArray, locations: [0, 1]) {
            let a = s.gradientAngle * .pi / 180, d = CGPoint(x: cos(a), y: sin(a)), half = (abs(d.x) * bounds.width + abs(d.y) * bounds.height) / 2
            g.clip()
            g.drawLinearGradient(ramp, start: CGPoint(x: bounds.midX - d.x * half, y: bounds.midY - d.y * half), end: CGPoint(x: bounds.midX + d.x * half, y: bounds.midY + d.y * half), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        } else {
            g.setFillColor(cg(s.color)); g.fillPath()
        }
    }

    private struct UnitState { var x = 0.0, y = 0.0, sx = 1.0, sy = 1.0, turn = 0.0, alpha = 1.0, blur = 0.0 }

    private static func unitState(_ s: TextSpec, _ unit: Int, _ elapsed: Double, _ c: Double) -> UnitState {
        var u = UnitState()
        let p = min(1, max(0, (elapsed - Double(unit) * s.stagger) / max(0.01, s.moveDuration)))
        let soft = 1 - pow(1 - p, 3), left = 1 - soft
        // A damped spring: fast in, one small overshoot.
        let spring = p >= 1 ? 1 : 1 - exp(-6 * p) * cos(9 * p)
        func noise(_ k: Double) -> Double { let v = sin(Double(unit) * 12.9898 + k * 78.233) * 43758.5453; return (v - v.rounded(.down)) * 2 - 1 }
        u.alpha = min(1, p * 2.5)
        switch s.move {
        case .none: u.alpha = 1
        case .fade: u.alpha = p
        case .rise: u.y = s.size * 0.8 * (1 - spring)
        case .drop: u.y = -s.size * 0.9 * (1 - spring)
        case .scale: u.sx = max(0.001, spring); u.sy = u.sx
        case .spin: u.turn = -120 * left; u.sx = max(0.001, soft); u.sy = u.sx
        case .blurIn: u.blur = left * s.size * 0.35; u.sx = 1 + left * 0.25; u.sy = u.sx
        case .slide: u.x = -s.size * left
        case .wave: u.alpha = min(1, p * 3); u.y = sin(c * 5 - Double(unit) * 0.6) * s.size * 0.12
        case .typewriter: u.alpha = p > 0 ? 1 : 0
        case .scatter: u.x = noise(1) * s.size * 2.4 * left; u.y = noise(2) * s.size * 2.4 * left; u.turn = noise(3) * 180 * left
        case .stretch: u.sy = 1 + left * 2.2; u.sx = 1 - left * 0.7; u.y = -s.size * 0.5 * left
        }
        return u
    }
}

final class Box<T> { let value: T; init(_ v: T) { value = v } }
