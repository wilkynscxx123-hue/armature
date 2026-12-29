import CoreImage
import CoreGraphics
import Foundation

/// Corrections by hand on separated parts. Each stroke writes new files, so undo only has to bring back the old names.
enum PartEditor {
    enum Tool: String, CaseIterable, Identifiable {
        case add, erase, restore, split
        var id: String { rawValue }
        var title: String { switch self { case .add: return "Add"; case .erase: return "Erase"; case .restore: return "Restore original"; case .split: return "Move to new layer" } }
        var help: String {
            switch self {
            case .add: return "Paint what belongs to this part. It is taken from the original picture and removed from the other parts."
            case .erase: return "Paint over what does not belong to this part."
            case .restore: return "Paint to replace rebuilt or erased areas with the original picture."
            case .split: return "Paint an area to cut it out into a layer of its own."
            }
        }
    }
    struct Brush { var radius = 24.0, hardness = 0.7 }
    struct Outcome { var project: Project; var made: UUID? }

    /// The picture and place of a part in the coordinates of the picture it was cut from, y down.
    private struct Piece { var layer: Layer, ref: MediaRef, tag: PartTag; var rect: CGRect { CGRect(x: tag.x, y: tag.y, width: ref.width, height: ref.height) } }

    /// `points` are pixels of the layer from its centre, y down, as the canvas gives them.
    static func paint(_ tool: Tool, _ points: [CGPoint], _ brush: Brush, layer id: UUID, in project: Project, comp: UUID, folder: URL) throws -> Outcome {
        guard let c = project.comp(comp), let l = c.layer(id), let tag = l.part, let ref = l.mediaID.flatMap({ project.mediaRef($0) }), let source = tag.source.flatMap({ project.mediaRef($0) }), !points.isEmpty else { return Outcome(project: project) }
        let me = Piece(layer: l, ref: ref, tag: tag), whole = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let stroke = points.map { CGPoint(x: $0.x + me.rect.midX, y: $0.y + me.rect.midY) }
        var touched = CGRect.null
        for p in stroke { touched = touched.union(CGRect(x: p.x - brush.radius - 2, y: p.y - brush.radius - 2, width: brush.radius * 2 + 4, height: brush.radius * 2 + 4)) }
        touched = touched.intersection(whole).integral
        guard !touched.isNull, touched.width > 0 else { return Outcome(project: project) }
        let area = tool == .erase || tool == .split ? me.rect : me.rect.union(touched)
        // A stroke outside the part has nothing to erase.
        if tool == .erase || tool == .split, !me.rect.intersects(touched) { return Outcome(project: project) }

        guard let own = load(folder, ref.file), let original = load(folder, source.file) else { throw CocoaError(.fileReadNoSuchFile) }
        let mask = strokeMask(stroke, brush, area)
        let old = place(own, me.rect, area), real = place(original, whole, area)
        var out = project, made: UUID?
        let next: CIImage
        switch tool {
        case .add, .restore: next = real.applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": old, "inputMaskImage": mask])
        case .erase, .split: next = clear(area).applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": old, "inputMaskImage": mask])
        }
        try replace(&out, comp, me, picture: next, area: area, folder: folder) { rebuilt in
            // Painted areas hold original pixels, not rebuilt ones.
            CIImage(color: .black).cropped(to: local(area)).applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": rebuilt, "inputMaskImage": mask])
        }
        if tool == .split {
            let cut = old.applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": clear(area), "inputMaskImage": mask])
            if let g = GPU.cgImage(cut, local(area)) {
                let r = MediaRef(name: "", file: try Library.writePNG(g, to: folder), kind: .image, width: area.width, height: area.height)
                var n = l; n.id = UUID(); n.name = l.name + " piece"; n.content = .media(r.id); n.effects = []; n.part = PartTag(part: tag.part == .other ? .other : .accessories, source: tag.source, x: area.minX, y: area.minY, figure: tag.figure)
                // It rides on the part it came from.
                n.transform = Transform(); n.parent = l.id; n.puppet = nil
                out.media.append(r); made = n.id
                out.edit(comp) { c in if let i = c.index(id) { c.layers.insert(n, at: i) } }
            }
        }
        if tool == .add {
            for o in c.layers where o.id != id && o.part?.figure == tag.figure && o.part?.source == tag.source {
                guard let t = o.part, let r = o.mediaID.flatMap({ project.mediaRef($0) }) else { continue }
                let p = Piece(layer: o, ref: r, tag: t)
                guard p.rect.intersects(touched), let img = load(folder, r.file) else { continue }
                let m = strokeMask(stroke, brush, p.rect), base = place(img, p.rect, p.rect)
                try replace(&out, comp, p, picture: clear(p.rect).applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": base, "inputMaskImage": m]), area: p.rect, folder: folder) { $0 }
            }
        }
        return Outcome(project: out, made: made)
    }

    /// Joins parts into the lowest one's joint and parent.
    static func merge(_ ids: Set<UUID>, in project: Project, comp: UUID, folder: URL) throws -> Outcome {
        guard let c = project.comp(comp) else { return Outcome(project: project) }
        let pieces: [Piece] = c.layers.filter { ids.contains($0.id) }.compactMap { l in guard let t = l.part, let r = l.mediaID.flatMap({ project.mediaRef($0) }) else { return nil }; return Piece(layer: l, ref: r, tag: t) }
        guard pieces.count > 1, Set(pieces.map(\.tag.source)).count == 1 else { return Outcome(project: project) }
        // The part the others hang from keeps its place in the skeleton.
        let keep = pieces.first { p in !pieces.contains { $0.layer.id != p.layer.id && c.isAncestor($0.layer.id, of: p.layer.id) } } ?? pieces.last!
        let area = pieces.dropFirst().reduce(pieces[0].rect) { $0.union($1.rect) }
        var sum = clear(area)
        for p in pieces.reversed() { guard let img = load(folder, p.ref.file) else { continue }; sum = place(img, p.rect, area).composited(over: sum) }
        var out = project
        try replace(&out, comp, keep, picture: sum, area: area, folder: folder) { rebuilt in
            // Something drawn over a rebuilt area hides it.
            pieces.reversed().reduce(CIImage(color: .black).cropped(to: local(area))) { under, p in
                guard let img = load(folder, p.ref.file) else { return under }
                let mine = p.layer.id == keep.layer.id ? rebuilt : p.tag.rebuiltMask.flatMap { load(folder, $0) }.map { place($0, p.rect, area).composited(over: CIImage(color: .black).cropped(to: local(area))) } ?? CIImage(color: .black).cropped(to: local(area))
                return mine.applyingFilter("CIBlendWithAlphaMask", parameters: ["inputBackgroundImage": under, "inputMaskImage": place(img, p.rect, area)])
            }
        }
        let gone = ids.subtracting([keep.layer.id])
        out.edit(comp) { c in
            for i in c.layers.indices { if let p = c.layers[i].parent, gone.contains(p), !gone.contains(c.layers[i].id) { let id = c.layers[i].id; c.setParent(id, to: id == keep.layer.id ? nil : keep.layer.id, at: 0) } }
            c.layers.removeAll { gone.contains($0.id) }
        }
        return Outcome(project: out, made: keep.layer.id)
    }

    /// Softens (positive) or tightens (negative) the edge of a part, in pixels of the picture.
    static func edge(_ id: UUID, feather: Double, grow: Double, in project: Project, comp: UUID, folder: URL) throws -> Outcome {
        guard let c = project.comp(comp), let l = c.layer(id), let tag = l.part, let ref = l.mediaID.flatMap({ project.mediaRef($0) }), let img = load(folder, ref.file) else { return Outcome(project: project) }
        let p = Piece(layer: l, ref: ref, tag: tag), pad = max(0, feather + max(0, grow)).rounded(.up) + 1, area = p.rect.insetBy(dx: -pad, dy: -pad), r = local(area)
        let base = place(img, p.rect, area)
        // Colours first spread outward, so a wider or softer edge shows the part's own colour and never black.
        let spread = base.composited(over: base.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": max(3, pad)]).cropped(to: r).unpremultiplyingAlpha().settingAlphaOne(in: r))
        var alpha = base.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).cropped(to: r)
        if grow != 0 { alpha = alpha.clampedToExtent().applyingFilter(grow > 0 ? "CIMorphologyMaximum" : "CIMorphologyMinimum", parameters: ["inputRadius": abs(grow)]).cropped(to: r) }
        if feather > 0 { alpha = alpha.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": feather / 2]).cropped(to: r) }
        guard let done = Kernels.color("matteAlpha").apply(extent: r, arguments: [spread, alpha, Float(1), Float(0)]) else { return Outcome(project: project) }
        var out = project
        try replace(&out, comp, p, picture: done, area: area, folder: folder) { $0 }
        return Outcome(project: out)
    }

    // MARK: Pictures

    private static func local(_ area: CGRect) -> CGRect { CGRect(origin: .zero, size: area.size) }
    private static func clear(_ area: CGRect) -> CIImage { CIImage(color: .clear).cropped(to: local(area)) }
    private static func load(_ folder: URL, _ file: String) -> CIImage? { CIImage(contentsOf: folder.appendingPathComponent(file), options: [.applyOrientationProperty: true]) }

    /// A picture that covers `rect` of the source, moved into the coordinates of `area`.
    private static func place(_ img: CIImage, _ rect: CGRect, _ area: CGRect) -> CIImage {
        let k = rect.width / max(1, img.extent.width)
        return img.transformed(by: CGAffineTransform(scaleX: k, y: k)).transformed(by: CGAffineTransform(translationX: rect.minX - area.minX, y: area.maxY - rect.maxY)).composited(over: clear(area)).cropped(to: local(area))
    }

    private static func strokeMask(_ p: [CGPoint], _ b: Brush, _ area: CGRect) -> CIImage {
        let w = max(1, Int(area.width)), h = max(1, Int(area.height))
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return CIImage(color: .black).cropped(to: local(area)) }
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1); c.translateBy(x: -area.minX, y: -area.minY)
        c.setStrokeColor(gray: 1, alpha: 1); c.setLineCap(.round); c.setLineJoin(.round)
        let soft = b.radius * (1 - b.hardness); c.setLineWidth(max(1, (b.radius - soft / 2) * 2))
        c.move(to: p[0]); if p.count == 1 { c.addLine(to: CGPoint(x: p[0].x + 0.01, y: p[0].y)) }
        for q in p.dropFirst() { c.addLine(to: q) }
        c.strokePath()
        let m = CIImage(plain: c.makeImage()!)
        return soft > 0.5 ? m.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": soft / 2]).cropped(to: local(area)) : m
    }

    /// Puts a new picture on a part and keeps it standing where it was, also when its frame grew.
    private static func replace(_ project: inout Project, _ comp: UUID, _ p: Piece, picture: CIImage, area: CGRect, folder: URL, rebuilt change: (CIImage) -> CIImage) throws {
        guard let g = GPU.cgImage(picture, local(area)) else { throw CocoaError(.fileWriteUnknown) }
        let ref = MediaRef(name: "", file: try Library.writePNG(g, to: folder), kind: .image, width: area.width, height: area.height)
        var tag = p.tag; tag.x = area.minX; tag.y = area.minY
        if let name = p.tag.rebuiltMask, let old = load(folder, name) {
            let m = change(place(old, p.rect, area).composited(over: CIImage(color: .black).cropped(to: local(area))))
            if let mg = GPU.cgImage(m, local(area)) { tag.rebuiltMask = try Library.writePNG(mg, to: folder) }
        }
        let dx = area.midX - p.rect.midX, dy = area.midY - p.rect.midY
        project.media.append(ref)
        project.edit(comp) { c in
            guard let i = c.index(p.layer.id) else { return }
            c.layers[i].content = .media(ref.id); c.layers[i].part = tag
            // The layer's centre moved by (dx, dy). Its own anchor, position, pins and masks shift the other way so nothing jumps.
            c.recentre(p.layer.id, dx: dx, dy: dy)
        }
    }
}

extension Composition {
    /// Call after a layer's picture got a new centre, `dx`, `dy` away from the old one in its own pixels. Children keep their place.
    mutating func recentre(_ id: UUID, dx: Double, dy: Double) {
        guard dx != 0 || dy != 0, let i = index(id) else { return }
        var t = layers[i].transform
        // Position is where the anchor sits, so moving only the anchor keeps the picture in place.
        t.anchorX.offset(by: -dx); t.anchorY.offset(by: -dy)
        layers[i].transform = t
        for m in layers[i].masks.indices { layers[i].masks[m].x.offset(by: -dx); layers[i].masks[m].y.offset(by: -dy) }
        for n in (layers[i].puppet?.pins ?? []).indices { layers[i].puppet!.pins[n].rest.x -= dx; layers[i].puppet!.pins[n].rest.y -= dy; layers[i].puppet!.pins[n].x.offset(by: -dx); layers[i].puppet!.pins[n].y.offset(by: -dy) }
        for k in layers.indices where layers[k].parent == id { layers[k].transform.x.offset(by: -dx); layers[k].transform.y.offset(by: -dy) }
    }
}
