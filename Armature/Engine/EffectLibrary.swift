import CoreImage
import Foundation

enum EffectCategory: String, Codable, CaseIterable, Identifiable {
    case blur, glow, lighting, glitch, distortion, split, particles, color, grading, film, shake, zoom, time, stylise, sharpen, tiles, matte, reveal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .split: return "RGB split"
        case .grading: return "Cinematic grading"
        case .film: return "Film and VHS"
        case .time: return "Echo and trails"
        case .color: return "Colour"
        case .matte: return "Edges and shadow"
        case .reveal: return "Transitions"
        default: return rawValue.capitalizedFirst
        }
    }
}

struct EffectParam: Hashable, Identifiable {
    enum Kind { case number, hue, angle, toggle, position }
    var key: String
    var title: String
    var range: ClosedRange<Double>
    var initial: Double
    /// Pixels on a 1080-wide canvas, so a small preview and a 4K export look the same.
    var scaled = false
    var id: String { key }
    var kind: Kind {
        if title.contains("hue") || title == "Hue" { return .hue }
        if range == -360...360 || range == -180...180 { return .angle }
        if range == 0...1, title.hasSuffix("?") { return .toggle }
        if title == "Centre X" || title == "Centre Y" { return .position }
        return .number
    }
}

struct EffectInput {
    var image: CIImage
    /// The area the effect works in, normally the picture's own rectangle.
    var rect: CGRect
    var time: Double
    /// Rendered pixels per canvas pixel on a 1080-wide canvas.
    var unit: Double
    var values: [String: Double]
    /// The same picture before effects, at another moment.
    var sample: (Double) -> CIImage?

    subscript(_ key: String) -> Double { values[key] ?? 0 }
    var clamped: CIImage { image.clampedToExtent() }
    func filter(_ name: String, _ p: [String: Any] = [:], on img: CIImage? = nil) -> CIImage {
        let source = img ?? image
        return source.applyingFilter(name, parameters: p).cropped(to: rect)
    }
    func point(_ x: String = "centre x", _ y: String = "centre y") -> CIVector {
        CIVector(x: rect.minX + rect.width * self[x], y: rect.minY + rect.height * self[y])
    }
}

struct EffectDef: Identifiable {
    var id: String
    var title: String
    var category: EffectCategory
    var params: [EffectParam]
    /// Changes over time even without keyframes.
    var moves: Bool
    /// Needs pictures from other moments, which costs more.
    var usesTime: Bool
    var apply: (EffectInput) -> CIImage

    func param(_ key: String) -> EffectParam? { params.first { $0.key == key } }

    func instance(_ values: [String: Double] = [:]) -> EffectInstance {
        EffectInstance(effect: id, values: Dictionary(uniqueKeysWithValues: params.map { ($0.key, Animated(values[$0.key] ?? $0.initial)) }))
    }
}

/// Loads the kernels that the build compiles from Kernels/Effects.metal.
enum Kernels {
    private static let library: Data = {
        guard let url = Bundle.main.url(forResource: "Effects", withExtension: "metallib"), let d = try? Data(contentsOf: url) else {
            fatalError("Effects.metallib is missing from the app")
        }
        return d
    }()
    private static var cache: [String: CIKernel] = [:]
    private static let lock = NSLock()

    static func color(_ name: String) -> CIColorKernel { get(name) { try CIColorKernel(functionName: name, fromMetalLibraryData: library) } }
    static func general(_ name: String) -> CIKernel { get(name) { try CIKernel(functionName: name, fromMetalLibraryData: library) } }

    private static func get<T: CIKernel>(_ name: String, _ make: () throws -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        if let k = cache[name] as? T { return k }
        do { let k = try make(); cache[name] = k; return k } catch { fatalError("Kernel \(name): \(error)") }
    }
}

enum EffectLibrary {
    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static func inCategory(_ c: EffectCategory) -> [EffectDef] { all.filter { $0.category == c } }

    static func search(_ text: String) -> [EffectDef] {
        let words = text.lowercased().split(separator: " ")
        return all.filter { d in words.allSatisfy { d.title.lowercased().contains($0) || d.category.title.lowercased().contains($0) || d.id.lowercased().contains($0) } }
    }

    /// "Title min max initial" separated by bars. "!" after the title marks pixels; "_" skips a kernel slot.
    private static func parse(_ spec: String) -> [EffectParam?] {
        spec.split(separator: "|").map { part in
            let w = part.split(separator: " ")
            if w == ["_"] { return nil }
            let n = w.suffix(3).map { Double($0)! }
            var title = w.dropLast(3).joined(separator: " ")
            let scaled = title.hasSuffix("!")
            if scaled { title.removeLast() }
            return EffectParam(key: title.lowercased(), title: title, range: n[0]...n[1], initial: n[2], scaled: scaled)
        }
    }

    private static func kernel(_ id: String, _ title: String, _ c: EffectCategory, _ spec: String, color: Bool = false, moves: Bool = false) -> EffectDef {
        let slots = parse(spec)
        return EffectDef(id: id, title: title, category: c, params: slots.compactMap { $0 }, moves: moves, usesTime: false) { i in
            var v = [Double](repeating: 0, count: 8)
            for (n, s) in slots.enumerated() { if let s { v[n] = i[s.key] * (s.scaled ? i.unit : 1) } }
            let args: [Any] = [i.image, CIVector(cgRect: i.rect), Float(i.time), CIVector(x: v[0], y: v[1], z: v[2], w: v[3]), CIVector(x: v[4], y: v[5], z: v[6], w: v[7])]
            if color { return Kernels.color(id).apply(extent: i.rect, arguments: args) ?? i.image }
            let source = i.image.extent
            return Kernels.general(id).apply(extent: i.rect, roiCallback: { _, _ in source }, arguments: args) ?? i.image
        }
    }

    private static func filter(_ id: String, _ title: String, _ c: EffectCategory, _ spec: String, time: Bool = false, _ f: @escaping (EffectInput) -> CIImage) -> EffectDef {
        let params = parse(spec).compactMap { $0 }
        return EffectDef(id: id, title: title, category: c, params: params, moves: time, usesTime: time) { i in
            var i = i
            for p in params where p.scaled { i.values[p.key] = i[p.key] * i.unit }
            return f(i).cropped(to: i.rect)
        }
    }

    private static func hueColor(_ h: Double, _ s: Double = 0.85) -> CIColor {
        func ch(_ o: Double) -> Double { let f = (h + o).truncatingRemainder(dividingBy: 1); return 1 - s + s * min(1, max(0, abs(f * 6 - 3) - 1)) }
        return CIColor(red: ch(0), green: ch(2.0 / 3), blue: ch(1.0 / 3))
    }
    static func faded(_ img: CIImage, _ k: Double) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: k),
        ])
    }
    /// CIColorMatrix works on plain colours, so only alpha is scaled there.
    static func opacity(_ img: CIImage, _ k: Double) -> CIImage {
        k >= 1 ? img : img.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, k))])
    }
    private static func mix(_ a: CIImage, _ b: CIImage, _ k: Double) -> CIImage {
        a.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": b, "inputTime": min(1, max(0, k))])
    }
    private static func silhouette(_ img: CIImage, _ c: CIColor, _ k: Double) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: k), "inputBiasVector": CIVector(x: c.red, y: c.green, z: c.blue, w: 0),
        ])
    }
    private static let centre = "Centre X 0 1 0.5|Centre Y 0 1 0.5"

    static let all: [EffectDef] = distortion + glitch + blur + light + stylise + color + film + particles + motion + time + matte + reveal

    private static let distortion: [EffectDef] = [
        kernel("ripple", "Ripple", .distortion, "Amount 0 2 0.6|Rings 1 40 12|Speed -4 4 1|Falloff 0 3 0.6|" + centre, moves: true),
        kernel("wave", "Wave", .distortion, "Amount 0 1 0.3|Waves 0.5 20 3|Speed -4 4 0.6|Angle -180 180 0", moves: true),
        kernel("swirl", "Swirl", .distortion, "Turn -360 360 140|Radius 0.05 1.5 0.6|Speed -3 3 0|_|" + centre),
        kernel("bulge", "Bulge", .distortion, "Power -0.9 2 0.8|Radius 0.05 1.5 0.5|" + centre),
        kernel("fisheye", "Fisheye", .distortion, "Amount -0.4 1.5 0.5|Fit 0 1 1"),
        kernel("heat", "Heat haze", .distortion, "Amount 0 2 0.6|Scale 1 30 9|Speed 0 4 1|Height 0.1 1.6 1.4", moves: true),
        kernel("liquid", "Liquid", .distortion, "Amount 0 1 0.35|Scale 0.5 10 2.5|Speed 0 4 0.6|Swirl 0 2 0.7", moves: true),
        kernel("glassTiles", "Glass tiles", .distortion, "Tiles 2 40 9|Strength 0 2 0.8|Wobble 0 2 0|Speed 0 4 1"),
        kernel("shatter", "Shatter", .distortion, "Pieces 2 30 7|Distance 0 2 0.3|Turn -180 180 40"),
        kernel("zigzag", "Zigzag", .distortion, "Amount 0 1 0.3|Teeth 1 60 12|Speed -4 4 0"),
        kernel("stretchEdges", "Edge stretch", .distortion, "Across -0.9 0.9 0.4|Down -0.9 0.9 0"),
        kernel("skew", "Skew", .distortion, "Across -1 1 0.25|Down -1 1 0"),
        kernel("pixelStretch", "Pixel stretch", .distortion, "Downwards? 0 1 0|From 0 1 0.4"),
        kernel("rainGlass", "Wet glass", .distortion, "Amount 0 1 0.25|Drops 2 40 12|Speed 0 3 0.3", moves: true),
        kernel("ringLens", "Ring lens", .distortion, "Amount -1 1 0.4|Radius 0 1 0.3|" + centre + "|Width 0.01 0.6 0.15"),
        kernel("blockShuffle", "Block shuffle", .distortion, "Amount 0 1 0.4|Grid 2 40 8|Speed 0 20 0"),
        filter("holeDistortion", "Black hole", .distortion, "Radius! 1 600 160|" + centre) { $0.filter("CIHoleDistortion", ["inputRadius": $0["radius"], "inputCenter": $0.point()]) },
        filter("torus", "Glass ring", .distortion, "Radius! 20 900 420|Width! 10 400 160|Refraction 0.8 3 1.7|" + centre) { $0.filter("CITorusLensDistortion", ["inputRadius": $0["radius"], "inputWidth": $0["width"], "inputRefraction": $0["refraction"], "inputCenter": $0.point()]) },
        filter("lightTunnel", "Light tunnel", .distortion, "Radius! 10 600 180|Turn -10 10 1.5|" + centre) { $0.filter("CILightTunnel", ["inputRadius": $0["radius"], "inputRotation": $0["turn"], "inputCenter": $0.point()]) },
        filter("wrap", "Circular wrap", .distortion, "Radius! 0 600 180|Angle -180 180 0|" + centre) { $0.filter("CICircularWrap", ["inputRadius": $0["radius"], "inputAngle": $0["angle"] * .pi / 180, "inputCenter": $0.point()]) },
        filter("pinchFilter", "Pinch", .distortion, "Amount 0 1 0.6|Radius! 10 900 400|" + centre) { $0.filter("CIPinchDistortion", ["inputScale": $0["amount"], "inputRadius": $0["radius"], "inputCenter": $0.point()], on: $0.clamped) },
        kernel("kaleidoscope", "Kaleidoscope", .tiles, "Segments 2 24 8|Turn -180 180 0|Speed -2 2 0.15|Zoom 0.1 4 1", moves: true),
        kernel("mirrorHalf", "Mirror", .tiles, "Angle -180 180 0|Offset -0.5 0.5 0"),
        kernel("polar", "Polar", .tiles, "Amount 0 1 1|Speed -5 5 0|Zoom 0.2 4 1"),
        kernel("tileGrid", "Tile grid", .tiles, "Copies 1 12 3|Mirrored? 0 1 1|Slide across -2 2 0|Slide down -2 2 0"),
        filter("triangleKaleido", "Triangle kaleidoscope", .tiles, "Size! 40 900 360|Turn -180 180 -20|Decay 0 1 0.85|" + centre) { $0.filter("CITriangleKaleidoscope", ["inputSize": $0["size"], "inputRotation": $0["turn"] * .pi / 180, "inputDecay": $0["decay"], "inputPoint": $0.point()]) },
        filter("sixfold", "Sixfold tile", .tiles, "Width! 20 600 220|Angle -180 180 0|" + centre) { $0.filter("CISixfoldReflectedTile", ["inputWidth": $0["width"], "inputAngle": $0["angle"] * .pi / 180, "inputCenter": $0.point()]) },
        filter("fourfold", "Fourfold tile", .tiles, "Width! 20 600 260|Angle -180 180 0|" + centre) { $0.filter("CIFourfoldReflectedTile", ["inputWidth": $0["width"], "inputAngle": $0["angle"] * .pi / 180, "inputCenter": $0.point()]) },
        filter("opTile", "Op art tile", .tiles, "Width! 10 300 90|Scale 0.5 6 2.8|Angle -180 180 0|" + centre) { $0.filter("CIOpTile", ["inputWidth": $0["width"], "inputScale": $0["scale"], "inputAngle": $0["angle"] * .pi / 180, "inputCenter": $0.point()]) },
        filter("parallelogram", "Slanted tile", .tiles, "Width! 20 600 240|Slant -80 80 40|Angle -180 180 0|" + centre) { $0.filter("CIParallelogramTile", ["inputWidth": $0["width"], "inputAcuteAngle": (90 - $0["slant"]) * .pi / 180, "inputAngle": $0["angle"] * .pi / 180, "inputCenter": $0.point()]) },
    ]

    private static let glitch: [EffectDef] = [
        kernel("rgbSplit", "RGB split", .split, "Amount 0 2 0.4|Angle -180 180 0"),
        kernel("lensSplit", "Chromatic aberration", .split, "Amount 0 2 0.5|Falloff 0.2 4 1.4"),
        kernel("prismBlur", "Prism", .split, "Amount 0 2 0.5|Angle -180 180 0|Colour 0 1 1"),
        kernel("glitchBlocks", "Digital glitch", .glitch, "Amount 0 1 0.5|Rows 2 80 18|Speed 0 4 1|Colour 0 3 1", moves: true),
        kernel("scanJitter", "Scan jitter", .glitch, "Amount 0 1 0.25|Line! 1 60 6|Speed 0 2 1", moves: true),
        kernel("signalLoss", "Signal loss", .glitch, "Amount 0 1 0.5|Speed 0 4 1|Roll 0 1 0.3|Static 0 1 0.7", moves: true),
        kernel("pixelSort", "Pixel sort", .glitch, "Length 0 2 0.7|Threshold 0 1 0.35|Upwards? 0 1 1|Mix 0 1 1"),
        kernel("hologram", "Hologram", .glitch, "Amount 0 1 1|Lines 20 500 160|Hue 0 1 0.52|Glitch 0 2 0.8", moves: true),
        kernel("cubeGlitch", "Block corruption", .glitch, "Amount 0 1 0.4|Blocks 3 60 14|Speed 0 4 1", moves: true),
        kernel("interlace", "Interlace tear", .glitch, "Amount 0 2 0.5|Line! 1 40 3|Speed 0 6 1", moves: true),
    ]

    private static let blur: [EffectDef] = [
        filter("gaussian", "Gaussian blur", .blur, "Radius! 0 200 24|Keep edges? 0 1 1") { $0.filter("CIGaussianBlur", ["inputRadius": $0["radius"]], on: $0["keep edges?"] > 0.5 ? $0.clamped : $0.image) },
        filter("box", "Box blur", .blur, "Radius! 1 200 30") { $0.filter("CIBoxBlur", ["inputRadius": max(1, $0["radius"])], on: $0.clamped) },
        filter("disc", "Disc blur", .blur, "Radius! 0 80 16") { $0.filter("CIDiscBlur", ["inputRadius": $0["radius"]], on: $0.clamped) },
        kernel("motionBlurDir", "Directional blur", .blur, "Amount 0 2 0.5|Angle -180 180 0"),
        kernel("zoomBlur", "Zoom blur", .zoom, "Amount 0 1 0.35|" + centre + "|Fade 0 1 0.5"),
        kernel("spinBlur", "Spin blur", .blur, "Angle 0 180 20|" + centre),
        kernel("bokehBlur", "Lens bokeh", .blur, "Radius 0 2 0.6|Highlights 0 4 1|Blades 0 9 6"),
        kernel("tiltShift", "Tilt shift", .blur, "Blur 0 2 0.8|Centre 0 1 0.5|Width 0 1 0.25|Angle -180 180 0"),
        kernel("frostedGlass", "Frosted glass", .blur, "Amount 0 1 0.3|Grain! 1 20 2|Moving? 0 1 0"),
        kernel("crossBlur", "Cross blur", .blur, "Amount 0 2 0.6|Balance 0 1 0.5"),
        filter("softFocus", "Soft focus", .blur, "Radius! 0 100 24|Mix 0 1 0.55") { mix($0.image, $0.filter("CIGaussianBlur", ["inputRadius": $0["radius"]], on: $0.clamped), $0["mix"]) },
        filter("denoise", "Noise reduction", .sharpen, "Noise 0 0.1 0.03|Sharpness 0 2 0.4") { $0.filter("CINoiseReduction", ["inputNoiseLevel": $0["noise"], "inputSharpness": $0["sharpness"]], on: $0.clamped) },
        filter("median", "Speckle removal", .sharpen, "Strength 0 1 1") { mix($0.image, $0.filter("CIMedianFilter", on: $0.clamped), $0["strength"]) },
        filter("sharpen", "Sharpen", .sharpen, "Amount 0 4 1.2|Radius! 0 20 2") { $0.filter("CISharpenLuminance", ["inputSharpness": $0["amount"], "inputRadius": $0["radius"]], on: $0.clamped) },
        filter("unsharp", "Unsharp mask", .sharpen, "Amount 0 4 1|Radius! 0 60 6") { $0.filter("CIUnsharpMask", ["inputIntensity": $0["amount"], "inputRadius": $0["radius"]], on: $0.clamped) },
        filter("clarity", "Clarity", .sharpen, "Amount -1 2 0.7|Radius! 10 200 60") { $0.filter("CIUnsharpMask", ["inputIntensity": $0["amount"] * 0.6, "inputRadius": $0["radius"]], on: $0.clamped) },
    ]

    private static let light: [EffectDef] = [
        filter("glow", "Glow", .glow, "Amount 0 3 1|Radius! 0 200 40|Threshold 0 1 0.45") { i in
            let t = i["threshold"], k = 1 / max(0.05, 1 - t)
            let hot = i.image.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: k, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: k, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: k, w: 0), "inputBiasVector": CIVector(x: -t * k, y: -t * k, z: -t * k, w: 0)]).applyingFilter("CIColorClamp")
            let soft = hot.applyingFilter("CIGaussianBlur", parameters: ["inputRadius": i["radius"]])
            return faded(soft, i["amount"]).applyingFilter("CIColorClamp").applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": i.image])
        },
        filter("bloom", "Bloom", .glow, "Amount 0 2 0.8|Radius! 0 120 24") { $0.filter("CIBloom", ["inputIntensity": $0["amount"], "inputRadius": $0["radius"]], on: $0.clamped) },
        filter("gloom", "Gloom", .glow, "Amount 0 2 0.8|Radius! 0 120 24") { $0.filter("CIGloom", ["inputIntensity": $0["amount"], "inputRadius": $0["radius"]], on: $0.clamped) },
        filter("dream", "Dream glow", .glow, "Amount 0 1 0.6|Radius! 0 150 40") { i in
            let soft = i.filter("CIGaussianBlur", ["inputRadius": i["radius"]], on: i.clamped)
            return mix(i.image, soft.applyingFilter("CISoftLightBlendMode", parameters: ["inputBackgroundImage": soft.applyingFilter("CIScreenBlendMode", parameters: ["inputBackgroundImage": i.image])]), i["amount"])
        },
        filter("outerGlow", "Outer glow", .glow, "Amount 0 3 1.4|Radius! 0 200 40|Hue 0 1 0.08|Colour 0 1 0.8") { i in
            let c = hueColor(i["hue"], i["colour"])
            let halo = silhouette(i.image, c, 1).applyingFilter("CIGaussianBlur", parameters: ["inputRadius": i["radius"]])
            return i.image.composited(over: faded(halo, i["amount"]).applyingFilter("CIColorClamp"))
        },
        kernel("edgeGlow", "Edge glow", .glow, "Amount 0 3 1|Width! 0.5 12 2|Hue 0 1 0.06|Darken 0 1 0.2|Hue speed 0 4 0"),
        kernel("neon", "Neon lines", .glow, "Glow 0 3 1|Threshold 0 1 0.3|Width! 0.5 10 2|Hue 0 1 0.93|Hue range 0 1 0.2|Hue speed 0 4 0"),
        kernel("godRays", "God rays", .lighting, "Amount 0 3 1|Threshold 0 1 0.55|Centre X 0 1 0.5|Centre Y 0 1 0.9|Hue 0 1 0.1|Length 0 2 0.6|Tint 0 1 0.3"),
        kernel("lightSweep", "Light sweep", .lighting, "Position 0 1 0.5|Width 0.02 1 0.25|Amount 0 2 0.7|Speed -2 2 0|Angle -180 180 20"),
        kernel("lightLeak", "Light leak", .lighting, "Amount 0 2 0.8|Hue 0 1 0.03|Speed 0 4 1|Boost 0 2 0.3", moves: true),
        kernel("lensFlare", "Lens flare", .lighting, "Amount 0 2 1|Centre X 0 1 0.3|Centre Y 0 1 0.75|Ghosts 0 2 1|Streak 0 2 0.7"),
        kernel("spotlight", "Spotlight", .lighting, "Centre X 0 1 0.5|Centre Y 0 1 0.5|Radius 0.02 1.5 0.35|Softness 0 1 0.5|Darkness 0 1 0.75|Lift 0 2 0.4"),
        kernel("strobe", "Strobe", .lighting, "Rate 0.5 20 6|Length 0.05 0.95 0.3|Amount 0 1 0.8|Cut out? 0 1 0", color: true, moves: true),
        kernel("starGlints", "Star glints", .lighting, "Amount 0 3 1|Threshold 0 1 0.7|Points 2 8 4|Angle -180 180 45|Length 0.2 3 1"),
        kernel("rimLight", "Rim light", .lighting, "Amount 0 2 1|Angle -180 180 60|Width 0 2 0.5|Hue 0 1 0.1"),
        kernel("lightning", "Lightning", .lighting, "Frequency 0 1 0.6|Brightness 0 3 1|Speed 0.2 4 1|Hue 0 1 0.6", moves: true),
    ]

    private static let stylise: [EffectDef] = [
        kernel("halftone", "Halftone", .stylise, "Size! 2 60 12|Angle -180 180 30|Colour 0 1 0"),
        kernel("cmykDots", "Print dots", .stylise, "Size! 2 60 10|Angle 0 3 0.3|Mix 0 1 1"),
        kernel("toon", "Toon", .stylise, "Levels 2 12 5|Line threshold 0 2 0.5|Line width! 0.5 8 1.5|Saturation 0 3 1.3"),
        kernel("pencil", "Pencil", .stylise, "Strength 0 4 1.5|Width! 0.5 8 1.5|Colour 0 1 0"),
        kernel("crosshatch", "Crosshatch", .stylise, "Spacing! 3 40 9|Brightness 0.2 3 1.1|Colour 0 1 0.2"),
        kernel("oilPaint", "Oil paint", .stylise, "Radius 1 6 4|Spread! 0.5 6 1.6"),
        kernel("embossed", "Emboss", .stylise, "Strength 0 6 2|Angle -180 180 45|Width! 0.5 12 2|Colour 0 1 0"),
        kernel("hexMosaic", "Honeycomb", .stylise, "Size! 4 160 36|Border 0 1 0.6"),
        kernel("stainedGlass", "Stained glass", .stylise, "Pieces 3 60 16|Lead 0 1 0.4|Irregular 0 1 0.9"),
        kernel("ascii", "Terminal", .stylise, "Size! 5 60 14|Brightness 0.2 4 1.6|Colour 0 1 0"),
        kernel("paperCut", "Paper cut", .stylise, "Layers 2 14 6|Offset! 0 30 7|Shadow 0 1 0.45"),
        kernel("weave", "Weave", .stylise, "Size! 3 80 14|Depth 0 1 0.6|Mix 0 1 0.8"),
        kernel("ditherTone", "Dither", .stylise, "Levels 1 8 2|Size! 1 16 3|Amount 0 1 1", color: true),
        kernel("solarise", "Solarise", .stylise, "Threshold 0 1 0.55|Amount 0 1 1", color: true),
        filter("pixellate", "Pixellate", .stylise, "Size! 2 200 24") { $0.filter("CIPixellate", ["inputScale": max(1, $0["size"]), "inputCenter": CIVector(x: $0.rect.midX, y: $0.rect.midY)], on: $0.clamped) },
        filter("crystallize", "Crystallise", .stylise, "Size! 2 200 28") { $0.filter("CICrystallize", ["inputRadius": max(1, $0["size"])], on: $0.clamped) },
        filter("pointillize", "Pointillism", .stylise, "Size! 2 120 18") { $0.filter("CIPointillize", ["inputRadius": max(1, $0["size"])], on: $0.clamped) },
        filter("comic", "Comic", .stylise, "Mix 0 1 1") { mix($0.image, $0.filter("CIComicEffect"), $0["mix"]) },
        filter("edges", "Edge trace", .stylise, "Amount 0 20 6|Mix 0 1 1") { mix($0.image, $0.filter("CIEdges", ["inputIntensity": $0["amount"]], on: $0.clamped).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": $0.image]), $0["mix"]) },
        filter("posterise", "Posterise", .stylise, "Levels 2 30 6") { $0.filter("CIColorPosterize", ["inputLevels": $0["levels"]]) },
        filter("lineScreen", "Line screen", .stylise, "Width! 2 60 10|Angle -180 180 45|Sharpness 0 1 0.7") { $0.filter("CILineScreen", ["inputWidth": max(2, $0["width"]), "inputAngle": $0["angle"] * .pi / 180, "inputSharpness": $0["sharpness"]]).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": $0.image]) },
        filter("circleScreen", "Ring screen", .stylise, "Width! 2 60 12|Sharpness 0 1 0.7|" + centre) { $0.filter("CICircularScreen", ["inputWidth": max(2, $0["width"]), "inputSharpness": $0["sharpness"], "inputCenter": $0.point()]).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": $0.image]) },
        filter("dilate", "Bright spread", .stylise, "Radius! 0 60 8") { $0.filter("CIMorphologyMaximum", ["inputRadius": $0["radius"]], on: $0.clamped) },
        filter("erode", "Dark spread", .stylise, "Radius! 0 60 8") { $0.filter("CIMorphologyMinimum", ["inputRadius": $0["radius"]], on: $0.clamped) },
        filter("morphGradient", "Contour", .stylise, "Radius! 1 40 5") { $0.filter("CIMorphologyGradient", ["inputRadius": $0["radius"]], on: $0.clamped) },
    ]

    private static let color: [EffectDef] = [
        kernel("primary", "Colour adjust", .color, "Exposure -3 3 0|Contrast -1 1 0.15|Saturation -1 2 0.15|Temperature -1 1 0|Tint -1 1 0|Shadows -1 1 0|Highlights -1 1 0|Vibrance -1 2 0", color: true),
        kernel("liftGammaGain", "Lift gamma gain", .color, "Lift -1 1 0.05|Gamma -0.9 2 0.15|Gain -1 2 0.05", color: true),
        kernel("hueKeep", "Keep one colour", .color, "Hue 0 1 0|Width 0.01 0.5 0.08|Amount 0 1 1", color: true),
        kernel("channelMix", "Swap channels", .color, "Order 0 5 1|Amount 0 1 1", color: true),
        kernel("rainbowMap", "Rainbow map", .color, "Amount 0 1 0.8|Bands 0.2 8 1.5|Speed -4 4 0", color: true),
        kernel("duotone", "Duotone", .color, "Dark hue 0 1 0.62|Light hue 0 1 0.08|Amount 0 1 1|Contrast -0.5 2 0.3", color: true),
        kernel("thermal", "Thermal", .color, "Amount 0 1 1|Gain 0.2 3 1.1", color: true),
        kernel("nightVision", "Night vision", .color, "Amount 0 1 1|Gain 0.2 4 1.3|Noise 0 1 0.4", color: true, moves: true),
        filter("hue", "Hue rotate", .color, "Angle -180 180 60") { $0.filter("CIHueAdjust", ["inputAngle": $0["angle"] * .pi / 180]) },
        filter("vibrance", "Vibrance", .color, "Amount -1 2 0.8") { $0.filter("CIVibrance", ["inputAmount": $0["amount"]]) },
        filter("gamma", "Gamma", .color, "Power 0.2 4 0.7") { $0.filter("CIGammaAdjust", ["inputPower": $0["power"]]) },
        filter("invert", "Invert", .color, "Amount 0 1 1") { mix($0.image, $0.filter("CIColorInvert"), $0["amount"]) },
        filter("threshold", "Threshold", .color, "Level 0 1 0.45") { $0.filter("CIColorThreshold", ["inputThreshold": $0["level"]]).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": $0.image]) },
        filter("shadowHighlight", "Shadows and highlights", .color, "Shadows -1 1 0.6|Highlights 0 1 0.6|Radius! 0 60 8") { $0.filter("CIHighlightShadowAdjust", ["inputShadowAmount": $0["shadows"], "inputHighlightAmount": $0["highlights"], "inputRadius": $0["radius"]]) },
        filter("monoTint", "One-colour tint", .color, "Hue 0 1 0.08|Amount 0 1 0.9") { $0.filter("CIColorMonochrome", ["inputColor": hueColor($0["hue"], 0.6), "inputIntensity": $0["amount"]]) },
        kernel("splitTone", "Split tone", .grading, "Shadow hue 0 1 0.55|Highlight hue 0 1 0.09|Amount 0 1 0.6|Balance -1 1 0", color: true),
        kernel("tealOrange", "Teal and orange", .grading, "Amount 0 1 0.8|Contrast -0.5 1 0.15", color: true),
        kernel("bleachBypass", "Bleach bypass", .grading, "Amount 0 1 0.75|Saturation 0 1 0.55", color: true),
        kernel("crossProcess", "Cross process", .grading, "Amount 0 1 0.8|Green -1 1 0.2", color: true),
        kernel("fadedFilm", "Faded film", .grading, "Fade 0 1 0.55|Desaturate 0 1 0.35|Warmth -1 1 0.4", color: true),
        kernel("vignetteShape", "Vignette", .grading, "Amount 0 1 0.6|Size 0 1.4 0.45|Softness 0 1 0.55|Round 0 1 0", color: true),
        filter("noir", "Noir", .grading, "Mix 0 1 1") { mix($0.image, $0.filter("CIPhotoEffectNoir"), $0["mix"]) },
        filter("silver", "Silver", .grading, "Mix 0 1 1") { mix($0.image, $0.filter("CIPhotoEffectTonal"), $0["mix"]) },
        filter("chrome", "Slide film", .grading, "Mix 0 1 1") { mix($0.image, $0.filter("CIPhotoEffectChrome"), $0["mix"]) },
        filter("instant", "Instant print", .grading, "Mix 0 1 1") { mix($0.image, $0.filter("CIPhotoEffectInstant"), $0["mix"]) },
        filter("coolProcess", "Cool process", .grading, "Mix 0 1 1") { mix($0.image, $0.filter("CIPhotoEffectProcess"), $0["mix"]) },
        filter("warmTransfer", "Warm transfer", .grading, "Mix 0 1 1") { mix($0.image, $0.filter("CIPhotoEffectTransfer"), $0["mix"]) },
        filter("sepia", "Sepia", .grading, "Amount 0 1 0.8") { $0.filter("CISepiaTone", ["inputIntensity": $0["amount"]]) },
    ]

    private static let film: [EffectDef] = [
        kernel("vhs", "VHS", .film, "Wobble 0 3 1|Tracking 0 3 1|Colour bleed 0 3 1|Noise 0 1 0.4", moves: true),
        kernel("crt", "CRT screen", .film, "Curve 0 1 0.35|Lines 60 900 300|Line depth 0 1 0.4|Mask 0 1 0.5"),
        kernel("filmGrain", "Film grain", .film, "Amount 0 1 0.25|Size! 1 8 1.5|Colour 0 1 0.2", color: true, moves: true),
        kernel("dustScratches", "Dust and scratches", .film, "Dust 0 1 0.4|Scratches 0 1 0.6", color: true, moves: true),
        kernel("flicker", "Flicker", .film, "Amount 0 1 0.35|Speed 0.1 4 1.2", color: true, moves: true),
        kernel("oldFilm", "Old film", .film, "Sepia 0 1 0.85|Gate weave 0 2 0.6|Grain 0 1 0.35|Vignette 0 1 0.6", moves: true),
        kernel("halation", "Halation", .film, "Amount 0 3 1|Radius 0 3 1|Threshold 0 1 0.6"),
        kernel("letterbox", "Letterbox", .film, "Ratio 0.4 3 2.39|Opacity 0 1 1", color: true),
    ]

    private static let particles: [EffectDef] = [
        kernel("snow", "Snow", .particles, "Amount 0 1 0.5|Scale 2 30 8|Speed -3 3 0.5|Drift 0 3 1", moves: true),
        kernel("rain", "Rain", .particles, "Amount 0 1 0.7|Scale 2 30 9|Speed 0 3 1|Slant -2 2 0.3", moves: true),
        kernel("embers", "Embers", .particles, "Amount 0 1 0.6|Scale 2 20 6|Speed -3 3 0.6|Hue 0 1 0.05", moves: true),
        kernel("fireflies", "Fireflies", .particles, "Amount 0 1 0.6|Scale 2 20 5|Speed 0 4 1|Hue 0 1 0.17", moves: true),
        kernel("bokehLights", "Bokeh lights", .particles, "Amount 0 1 0.6|Scale 1 12 3|Speed -4 4 0.6|Hue 0 1 0.08", moves: true),
        kernel("confetti", "Confetti", .particles, "Amount 0 1 0.35|Scale 2 20 6|Speed -3 3 0.7|Spin 0 3 1", moves: true),
        kernel("starfield", "Starfield", .particles, "Amount 0 1 0.7|Scale 2 30 10|Speed -4 4 1|Blue 0 3 1", moves: true),
        kernel("fog", "Fog", .particles, "Amount 0 1 0.7|Scale 0.5 8 2|Speed -4 4 1|Ground 0 1 0.6", moves: true),
        kernel("bubbles", "Bubbles", .particles, "Amount 0 1 0.5|Scale 1 14 4|Speed -3 3 0.5|Hue 0 1 0.5", moves: true),
        kernel("speedLines", "Speed lines", .particles, "Amount 0 1 0.5|Lines 30 400 150|Speed 0 3 1|Clear centre 0 1 0.5", moves: true),
    ]

    private static let motion: [EffectDef] = [
        kernel("shake", "Camera shake", .shake, "Amount 0 1 0.25|Speed 0 6 2|Turn 0 1 0.1|Zoom in 0 1 0.3", moves: true),
        kernel("handheld", "Handheld", .shake, "Amount 0 2 0.6|Speed 0 4 0.8|Zoom in 0 1 0.35", moves: true),
        kernel("swing", "Swing", .shake, "Angle 0 90 14|Rate 0 6 1|Damping 0 4 0.4", moves: true),
        kernel("bounceY", "Bounce", .shake, "Height 0 1 0.2|Rate 0 8 2|Damping 0 4 0.5", moves: true),
        kernel("jelly", "Jelly", .shake, "Amount 0 1 0.3|Rate 0 6 1.5|Wobble 0 2 0.5", moves: true),
        kernel("pulseZoom", "Beat pulse", .zoom, "Amount 0 2 0.2|Rate 0.2 8 2|Decay 0.5 12 5", moves: true),
        kernel("zoomRotate", "Zoom and turn", .zoom, "Zoom 0.1 8 1.4|Angle -180 180 0|Mirrored? 0 1 0|_|" + centre),
        filter("droste", "Droste", .zoom, "Inner 0.1 0.9 0.4|Rings 1 4 1|Turn -180 180 0|Zoom 0.2 4 1") { i in
            let w = i.rect.width * i["inner"] / 2, h = i.rect.height * i["inner"] / 2
            return i.filter("CIDroste", ["inputInsetPoint0": CIVector(x: i.rect.midX - w, y: i.rect.midY - h), "inputInsetPoint1": CIVector(x: i.rect.midX + w, y: i.rect.midY + h), "inputStrands": 1, "inputPeriodicity": i["rings"], "inputRotation": i["turn"] * .pi / 180, "inputZoom": i["zoom"]])
        },
    ]

    private static let time: [EffectDef] = [
        filter("echo", "Echo", .time, "Copies 1 8 4|Delay 0.02 0.5 0.08|Fade 0.1 0.95 0.65", time: true) { i in
            var out = i.image, k = 1.0
            for n in 1...max(1, Int(i["copies"])) {
                k *= i["fade"]
                guard let s = i.sample(-Double(n) * i["delay"]) else { break }
                out = mix(out, s, k / (1 + Double(n) * 0.5))
            }
            return out
        },
        filter("lightTrails", "Light trails", .time, "Copies 1 10 6|Delay 0.02 0.3 0.05|Fade 0.1 1 0.8", time: true) { i in
            var out = i.image, k = 1.0
            for n in 1...max(1, Int(i["copies"])) {
                k *= i["fade"]
                guard let s = i.sample(-Double(n) * i["delay"]) else { break }
                out = out.applyingFilter("CILightenBlendMode", parameters: ["inputBackgroundImage": faded(s, k)])
            }
            return out
        },
        filter("darkTrails", "Shadow trails", .time, "Copies 1 10 5|Delay 0.02 0.3 0.05|Strength 0 1 0.8", time: true) { i in
            var out = i.image
            for n in 1...max(1, Int(i["copies"])) {
                guard let s = i.sample(-Double(n) * i["delay"]) else { break }
                out = mix(out, s.applyingFilter("CIDarkenBlendMode", parameters: ["inputBackgroundImage": out]), i["strength"])
            }
            return out
        },
        filter("rgbDelay", "Colour delay", .time, "Delay 0.02 0.5 0.07", time: true) { i in
            guard let a = i.sample(-i["delay"]), let b = i.sample(-2 * i["delay"]) else { return i.image }
            func only(_ img: CIImage, _ r: Double, _ g: Double, _ b: Double) -> CIImage {
                img.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: r, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0)])
            }
            return only(i.image, 1, 0, 0).applyingFilter("CIMaximumCompositing", parameters: ["inputBackgroundImage": only(a, 0, 1, 0).applyingFilter("CIMaximumCompositing", parameters: ["inputBackgroundImage": only(b, 0, 0, 1)])])
        },
        filter("stepTime", "Stop motion", .time, "Frames per second 1 24 8", time: true) { i in
            let step = 1 / max(1, i["frames per second"])
            return i.sample((i.time / step).rounded(.down) * step - i.time) ?? i.image
        },
        filter("motionDifference", "Motion trace", .time, "Delay 0.02 0.5 0.1|Gain 0.5 8 3", time: true) { i in
            guard let s = i.sample(-i["delay"]) else { return i.image }
            let g = i["gain"], v = i.image.applyingFilter("CIDifferenceBlendMode", parameters: ["inputBackgroundImage": s])
            return v.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: g, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0), "inputBVector": CIVector(x: 0, y: 0, z: g, w: 0)]).applyingFilter("CIColorClamp")
        },
        filter("slitScan", "Slit scan", .time, "Delay 0.05 2 0.5|Strips 2 16 10", time: true) { i in
            let n = max(2, Int(i["strips"])), h = i.rect.height / Double(n)
            var out = i.image
            for k in 1..<n {
                guard let s = i.sample(-i["delay"] * Double(k) / Double(n)) else { continue }
                out = s.cropped(to: CGRect(x: i.rect.minX, y: i.rect.minY + Double(k) * h, width: i.rect.width, height: h)).composited(over: out)
            }
            return out
        },
    ]

    private static let matte: [EffectDef] = [
        filter("dropShadow", "Drop shadow", .matte, "Opacity 0 1 0.6|Blur! 0 150 24|Distance! 0 200 24|Angle -180 180 -60") { i in
            let a = i["angle"] * .pi / 180
            let s = silhouette(i.image, .black, i["opacity"]).applyingFilter("CIGaussianBlur", parameters: ["inputRadius": i["blur"]])
                .transformed(by: CGAffineTransform(translationX: cos(a) * i["distance"], y: sin(a) * i["distance"]))
            return i.image.composited(over: s)
        },
        kernel("alphaOutline", "Outline", .matte, "Width! 0 60 10|Hue 0 1 0.05|Colour 0 1 0|Opacity 0 1 1"),
        kernel("longShadow", "Long shadow", .matte, "Length 0 1 0.3|Angle -180 180 135|Opacity 0 1 0.5|Fade 0 1 0.6"),
        filter("roundCorners", "Rounded corners", .matte, "Radius! 0 540 60") { i in
            let card = CIFilter(name: "CIRoundedRectangleGenerator", parameters: ["inputExtent": CIVector(cgRect: i.rect), "inputRadius": i["radius"], "inputColor": CIColor.white])!.outputImage!
            return i.image.applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": card])
        },
        filter("softEdges", "Soft edges", .matte, "Width! 1 300 60") { i in
            let w = i["width"]
            let card = CIImage(color: .white).cropped(to: i.rect.insetBy(dx: min(w, i.rect.width * 0.45), dy: min(w, i.rect.height * 0.45))).applyingFilter("CIGaussianBlur", parameters: ["inputRadius": w / 2])
            return i.image.applyingFilter("CISourceInCompositing", parameters: ["inputBackgroundImage": card])
        },
        filter("cropEdges", "Crop", .matte, "Left 0 1 0.1|Right 0 1 0.1|Top 0 1 0|Bottom 0 1 0") { i in
            let r = i.rect, w = r.width * max(0, 1 - i["left"] - i["right"]), h = r.height * max(0, 1 - i["top"] - i["bottom"])
            return i.image.cropped(to: CGRect(x: r.minX + r.width * i["left"], y: r.minY + r.height * i["bottom"], width: w, height: h))
        },
    ]

    private static let reveal: [EffectDef] = [
        kernel("wipe", "Wipe", .reveal, "Progress 0 1 0.5|Angle -180 180 0|Softness 0 1 0.1"),
        kernel("iris", "Iris", .reveal, "Progress 0 1 0.5|Softness 0 1 0.05"),
        kernel("clockWipe", "Clock wipe", .reveal, "Progress 0 1 0.5|Start 0 360 0|Softness 0 1 0.05"),
        kernel("blinds", "Blinds", .reveal, "Progress 0 1 0.5|Slats 2 40 10|Angle -180 180 90"),
        kernel("dissolve", "Cloud dissolve", .reveal, "Progress 0 1 0.5|Scale 1 40 6|Softness 0 1 0.2"),
        kernel("burnReveal", "Burn", .reveal, "Progress 0 1 0.5|Scale 1 30 5|Ember 0 2 0.6"),
        kernel("pixelReveal", "Pixel dissolve", .reveal, "Progress 0 1 0.5|Grid 4 120 26"),
        kernel("glitchReveal", "Glitch in", .reveal, "Progress 0 1 0.5|Rows 4 100 28|Shift 0 2 0.6", moves: true),
        kernel("inkReveal", "Ink", .reveal, "Progress 0 1 0.5|Scale 1 20 5|Roughness 0 2 0.8"),
        kernel("whipIn", "Whip pan", .reveal, "Progress 0 1 0.6|Angle -180 180 0|Blur 0 2 0.6"),
        kernel("zoomIn", "Zoom through", .reveal, "Progress 0 1 0.6|Amount -0.9 4 1.5|Blur 0 2 0.8"),
    ]
}
