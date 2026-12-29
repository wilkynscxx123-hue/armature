import CoreImage
import CoreML
import Vision
import simd

/// Finds a figure in a picture on this device and turns it into layers.
final class CharacterReader {
    enum Failure: LocalizedError {
        case noFigure, tooSmall
        var errorDescription: String? {
            switch self {
            case .noFigure: return "No figure was found in this picture. Try one where the character stands clear of the background, or a picture with a see-through background."
            case .tooSmall: return "This picture is too small to separate. Use one at least 128 pixels on each side."
            }
        }
    }

    struct Reading {
        var image: CGImage
        /// Grid pixels per picture pixel.
        var scale: Double
        var figure: Figure
        var color: Grid<SIMD3<Float>>
        /// What the reading rests on, shown to the user as it is.
        var poseFound: Bool, partsFound: Bool, faceFound: Bool
        var note: String {
            var n: [String] = []
            if !poseFound { n.append("No pose was recognised, which is common for drawings, so the joints below are a guess. Drag them into place first.") }
            if !partsFound { n.append("Hair, clothing and limbs are told apart by position and colour only, because the part model is not available.") }
            if !faceFound { n.append("No face was recognised, so eyes, eyebrows and mouth stay part of the face.") }
            return n.isEmpty ? "Pose, body parts and face were all recognised. Check the joints before you separate." : n.joined(separator: " ")
        }
    }

    static let grid = 640

    /// A model inside the app. nil when this build does not carry it.
    static func load(_ name: String) -> MLModel? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "mlmodelc") else { return nil }
        let c = MLModelConfiguration()
        #if targetEnvironment(simulator)
        c.computeUnits = .cpuOnly
        #endif
        return try? MLModel(contentsOf: url, configuration: c)
    }
    private static let model = load("BodyParts")

    static func read(_ image: CGImage) throws -> Reading {
        guard image.width >= 128, image.height >= 128 else { throw Failure.tooSmall }
        let k = min(1, Double(grid) / Double(max(image.width, image.height))), w = max(1, Int(Double(image.width) * k)), h = max(1, Int(Double(image.height) * k))
        let small = pixels(image, w, h)
        var color = Grid(w, h, SIMD3<Float>.zero), alpha = Grid<Float>(w, h, 0), clear = 0
        for i in 0..<(w * h) {
            let a = Float(small[i * 4 + 3]) / 255
            alpha.v[i] = a; if a < 0.05 { clear += 1 }
            if a > 0 { color.v[i] = SIMD3(Float(small[i * 4]), Float(small[i * 4 + 1]), Float(small[i * 4 + 2])) / (255 * a) }
        }
        // A picture that is already cut out keeps its own edge.
        if clear < w * h / 50 {
            guard let m = subject(image, w, h) else { throw Failure.noFigure }
            alpha = m
        }
        var box = CGRect.null
        for y in 0..<h { for x in 0..<w where alpha[x, y] > 0.5 { box = box.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
        guard box.width > 12, box.height > 12 else { throw Failure.noFigure }
        let seen = pose(image, w, h), face = landmarks(image, w, h), labels = parts(image, w, h)
        var f = Figure(alpha: alpha, joints: Separation.complete(seen, box: box), labels: labels)
        if let face {
            f.eyes = face.eyes; f.brows = face.brows; f.mouth = face.mouth; f.jaw = face.jaw
            f.joints[.head] = CGPoint(x: face.box.midX, y: face.box.midY)
        }
        return Reading(image: image, scale: k, figure: f, color: color, poseFound: seen.count >= 8, partsFound: labels != nil, faceFound: face != nil)
    }

    private static func pixels(_ image: CGImage, _ w: Int, _ h: Int) -> [UInt8] {
        var d = [UInt8](repeating: 0, count: w * h * 4)
        d.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: GPU.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            c?.interpolationQuality = .high; c?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return d
    }

    private static func gridOf(_ mask: CIImage, _ w: Int, _ h: Int) -> Grid<Float> {
        let m = mask.transformed(by: CGAffineTransform(scaleX: Double(w) / mask.extent.width, y: Double(h) / mask.extent.height)).clampedToExtent()
        var d = [Float](repeating: 0, count: w * h * 4), out = Grid<Float>(w, h, 0)
        GPU.context.render(m, toBitmap: &d, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: nil)
        for i in 0..<(w * h) { out.v[i] = min(1, max(0, d[i * 4])) }
        return out
    }

    private static func subject(_ image: CGImage, _ w: Int, _ h: Int) -> Grid<Float>? {
        let handler = VNImageRequestHandler(cgImage: image), r = VNGenerateForegroundInstanceMaskRequest()
        if (try? handler.perform([r])) != nil, let o = r.results?.first, !o.allInstances.isEmpty, let b = try? o.generateScaledMaskForImage(forInstances: o.allInstances, from: handler) {
            return gridOf(CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]), w, h)
        }
        let p = VNGeneratePersonSegmentationRequest(); p.qualityLevel = .accurate; p.outputPixelFormat = kCVPixelFormatType_OneComponent8
        guard (try? handler.perform([p])) != nil, let b = p.results?.first?.pixelBuffer else { return nil }
        let g = gridOf(CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]), w, h)
        return g.v.filter { $0 > 0.5 }.count > w * h / 200 ? g : nil
    }

    private static func pose(_ image: CGImage, _ w: Int, _ h: Int) -> [Joint: CGPoint] {
        let r = VNDetectHumanBodyPoseRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([r])) != nil else { return [:] }
        // The largest figure when there are several.
        let names: [(Joint, VNHumanBodyPoseObservation.JointName)] = [(.neck, .neck), (.root, .root), (.leftShoulder, .leftShoulder), (.leftElbow, .leftElbow), (.leftWrist, .leftWrist), (.rightShoulder, .rightShoulder), (.rightElbow, .rightElbow), (.rightWrist, .rightWrist), (.leftHip, .leftHip), (.leftKnee, .leftKnee), (.leftAnkle, .leftAnkle), (.rightHip, .rightHip), (.rightKnee, .rightKnee), (.rightAnkle, .rightAnkle), (.head, .nose)]
        let all = (r.results ?? []).map { o -> [Joint: CGPoint] in
            guard let p = try? o.recognizedPoints(.all) else { return [:] }
            return Dictionary(uniqueKeysWithValues: names.compactMap { j, n in p[n].flatMap { $0.confidence > 0.2 ? (j, CGPoint(x: $0.location.x * Double(w), y: (1 - $0.location.y) * Double(h))) : nil } })
        }
        func span(_ j: [Joint: CGPoint]) -> Double { (j.values.map(\.y).max() ?? 0) - (j.values.map(\.y).min() ?? 0) }
        return all.max { span($0) < span($1) } ?? [:]
    }

    private static func landmarks(_ image: CGImage, _ w: Int, _ h: Int) -> (box: CGRect, eyes: [[CGPoint]], brows: [[CGPoint]], mouth: [CGPoint], jaw: [CGPoint])? {
        let r = VNDetectFaceLandmarksRequest()
        guard (try? VNImageRequestHandler(cgImage: image).perform([r])) != nil, let f = r.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }), let m = f.landmarks else { return nil }
        func pts(_ g: VNFaceLandmarkRegion2D?) -> [CGPoint] { g?.pointsInImage(imageSize: CGSize(width: w, height: h)).map { CGPoint(x: $0.x, y: Double(h) - $0.y) } ?? [] }
        func brow(_ g: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            // An eyebrow comes as a line; give it some height.
            let p = pts(g); guard let a = p.map(\.x).min(), let b = p.map(\.x).max() else { return [] }
            let t = (b - a) * 0.13; return p.map { CGPoint(x: $0.x, y: $0.y - t) } + p.reversed().map { CGPoint(x: $0.x, y: $0.y + t) }
        }
        let b = f.boundingBox
        return (CGRect(x: b.minX * Double(w), y: (1 - b.maxY) * Double(h), width: b.width * Double(w), height: b.height * Double(h)), [pts(m.leftEye), pts(m.rightEye)].filter { $0.count > 2 }, [brow(m.leftEyebrow), brow(m.rightEyebrow)].filter { $0.count > 2 }, pts(m.outerLips), pts(m.faceContour))
    }

    private static func parts(_ image: CGImage, _ w: Int, _ h: Int) -> Grid<Figure.Label>? {
        guard let model, let input = try? MLFeatureValue(cgImage: image, pixelsWide: 512, pixelsHigh: 512, pixelFormatType: kCVPixelFormatType_32BGRA, options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue]),
              let out = try? model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input])).featureValue(for: "parts")?.multiArrayValue else { return nil }
        // The network numbers its classes like this: hat, hair, glasses, top, skirt, trousers, dress, belt, shoes, face, legs, arms, bag, scarf.
        let to: [Figure.Label] = [.none, .accessory, .hair, .accessory, .upper, .lower, .lower, .dress, .upper, .leftShoe, .rightShoe, .face, .leftLeg, .rightLeg, .leftArm, .rightArm, .accessory, .accessory]
        let n = out.shape[1].intValue, side = out.shape[2].intValue, values = MLShapedArray<Float>(converting: out).scalars
        guard n >= to.count else { return nil }
        var g = Grid<Figure.Label>(w, h, .none)
        for y in 0..<h { for x in 0..<w {
            let sx = min(side - 1, x * side / w), sy = min(side - 1, y * side / h)
            var best = 0, top = -Float.infinity
            for c in 0..<to.count { let v = values[(c * side + sy) * side + sx]; if v > top { top = v; best = c } }
            g[x, y] = to[best]
        } }
        return g
    }

    // MARK: Layers

    struct Result { var layers: [Layer]; var media: [MediaRef] }

    /// Cuts the picture at full size and builds one layer per part, already linked as a skeleton.
    static func separate(_ r: Reading, wanted: Set<BodyPart>, rebuild: Bool, folder: URL, name: String, source id: UUID? = nil, progress: (Double) -> Void) throws -> Result {
        let parts = Separation.assign(r.figure, color: r.color), pieces = Separation.cut(parts, r.figure, wanted: wanted, rebuild: rebuild)
        guard !pieces.isEmpty else { throw Failure.noFigure }
        let W = r.image.width, H = r.image.height, source = CIImage(cgImage: r.image), full = CGRect(x: 0, y: 0, width: W, height: H)
        let figure = UUID()
        var layers: [Layer] = [], media: [MediaRef] = []
        for (n, p) in pieces.enumerated() {
            // Real pixels keep their colour. Edge pixels and rebuilt ones take it from inside the part, which is what removes white outlines.
            var known = Grid<Bool>(p.alpha.w, p.alpha.h, false)
            for i in known.v.indices { known.v[i] = p.alpha.v[i] > 0.96 && !p.rebuilt.v[i] }
            if !known.v.contains(true) { for i in known.v.indices { known.v[i] = p.alpha.v[i] > 0.5 && !p.rebuilt.v[i] } }
            guard known.v.contains(true) else { continue }
            let filled = Separation.fill(r.color, known: known)
            let toFull = CGAffineTransform(scaleX: Double(W) / Double(p.alpha.w), y: Double(H) / Double(p.alpha.h))
            let paint = image(filled).transformed(by: toFull).cropped(to: full)
            var solid = p.alpha
            for i in solid.v.indices { solid.v[i] = known.v[i] ? 1 : 0 }
            let alpha = smooth(p.alpha, toFull, source, full), core = smooth(solid, toFull, source, full)
            let body = source.composited(over: CIImage(color: .black).cropped(to: full)).applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": paint, "inputMaskImage": core])
            let cut = Kernels.color("matteAlpha").apply(extent: full, arguments: [body.settingAlphaOne(in: full), alpha, Float(1), Float(0)])!
            guard let box = bounds(p.alpha) else { continue }
            let grow = Double(W) / Double(p.alpha.w), area = CGRect(x: box.minX * grow, y: Double(H) - box.maxY * grow, width: box.width * grow, height: box.height * grow).insetBy(dx: -4, dy: -4).integral.intersection(full)
            guard let cg = GPU.cgImage(cut, area) else { continue }
            let file = try Library.writePNG(cg, to: folder)
            let ref = MediaRef(name: "", file: file, kind: .image, width: area.width, height: area.height)
            var l = Layer(name: p.part == .other ? "Rest of \(name)" : p.part.title, content: .media(ref.id))
            // Picture coordinates from its centre, y down.
            let cx = area.midX - Double(W) / 2, cy = Double(H) / 2 - area.midY
            l.transform.x = Animated(cx); l.transform.y = Animated(cy)
            var tag = PartTag(part: p.part, source: id, x: area.minX, y: Double(H) - area.maxY, figure: figure)
            if p.rebuilt.v.contains(true) {
                var m = Grid<Float>(p.alpha.w, p.alpha.h, 0); for i in m.v.indices { m.v[i] = p.rebuilt.v[i] ? 1 : 0 }
                if let g = GPU.cgImage(image(m).transformed(by: toFull).cropped(to: area), area) { tag.rebuiltMask = try Library.writePNG(g, to: folder) }
            }
            l.part = tag; l.color = n % 6
            layers.append(l); media.append(ref)
            progress(Double(n + 1) / Double(pieces.count))
        }
        var c = Composition(name: "", width: Double(W), height: Double(H)); c.layers = layers
        rig(&c, joints: r.figure.joints.mapValues { CGPoint(x: $0.x / r.scale - Double(W) / 2, y: $0.y / r.scale - Double(H) / 2) })
        return Result(layers: c.layers, media: media)
    }

    /// Puts each part's anchor on its joint and links it to the part it hangs from. Nothing moves on screen.
    static func rig(_ c: inout Composition, joints: [Joint: CGPoint]) {
        let ids = Dictionary(c.layers.compactMap { l in l.part.map { ($0.part, l.id) } }, uniquingKeysWith: { a, _ in a })
        for (part, id) in ids {
            guard let j = part.joint, let at = joints[j], let l = c.layer(id) else { continue }
            let q = c.world(l, at: 0).inverse.apply(at.x, at.y)
            c.setAnchor(id, x: q.x, y: q.y, at: 0)
        }
        for (part, id) in ids {
            var up = part.parent
            while let u = up, ids[u] == nil { up = u.parent }
            c.setParent(id, to: up.flatMap { ids[$0] }, at: 0)
        }
    }

    private static func bounds(_ g: Grid<Float>) -> CGRect? {
        var b = CGRect.null
        for y in 0..<g.h { for x in 0..<g.w where g[x, y] > 0.01 { b = b.union(CGRect(x: x, y: y, width: 1, height: 1)) } }
        return b.isNull ? nil : b
    }

    /// Grids are small. Growing them along the edges of the full picture brings back hair and other thin shapes.
    private static func smooth(_ g: Grid<Float>, _ t: CGAffineTransform, _ guide: CIImage, _ full: CGRect) -> CIImage {
        let up = image(g).clampedToExtent().transformed(by: t).cropped(to: full), grow = t.a
        guard grow > 1.2 else { return up }
        return up.applyingFilter("CIGuidedFilter", parameters: ["inputGuideImage": guide, "inputRadius": max(1, grow * 1.5), "inputEpsilon": 0.0004]).applyingFilter("CIColorClamp").cropped(to: full)
    }

    static func image(_ g: Grid<Float>) -> CIImage { bitmap(g.w, g.h) { let v = g.v[$0]; return SIMD3(v, v, v) } }
    static func image(_ g: Grid<SIMD3<Float>>) -> CIImage { bitmap(g.w, g.h) { g.v[$0] } }
    private static func bitmap(_ w: Int, _ h: Int, _ f: (Int) -> SIMD3<Float>) -> CIImage {
        var d = [Float](repeating: 1, count: w * h * 4)
        for i in 0..<(w * h) { let v = f(i); d[i * 4] = v.x; d[i * 4 + 1] = v.y; d[i * 4 + 2] = v.z }
        return CIImage(bitmapData: d.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil)
    }
}
