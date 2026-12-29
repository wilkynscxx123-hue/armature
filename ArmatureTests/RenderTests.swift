import AVFoundation
import CoreImage
import XCTest
@testable import Armature

/// A made-up clip: a bright square crosses a textured background, so distortion, colour and time effects all have something to change.
final class FakeFrames: FrameSource {
    func image(_ ref: MediaRef, at time: Double, scale: Double, mode: FrameMode) -> CIImage? {
        let w = ref.width * scale, h = ref.height * scale, r = CGRect(x: 0, y: 0, width: w, height: h)
        let c = CGContext(data: nil, width: Int(w), height: Int(h), bitsPerComponent: 8, bytesPerRow: 0, space: GPU.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(srgbRed: 0.25, green: 0.35, blue: 0.5, alpha: 1)); c.fill(r)
        for i in 0..<8 { for j in 0..<8 where (i + j) % 2 == 0 {
            c.setFillColor(CGColor(srgbRed: 0.2 + Double(i) * 0.09, green: 0.3, blue: 0.75 - Double(j) * 0.08, alpha: 1))
            c.fill(CGRect(x: w * Double(i) / 8, y: h * Double(j) / 8, width: w / 8, height: h / 8))
        } }
        c.setFillColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.85, alpha: 1))
        c.fill(CGRect(x: w * (0.1 + 0.25 * time), y: h * 0.4, width: w * 0.2, height: h * 0.25))
        return CIImage(cgImage: c.makeImage()!)
    }
    func file(_ name: String) -> CIImage? { nil }
}

struct Pixels {
    var w: Int, h: Int, data: [UInt8]
    init(_ img: CIImage, _ rect: CGRect) {
        w = Int(rect.width); h = Int(rect.height); data = [UInt8](repeating: 0, count: w * h * 4)
        GPU.context.render(img, toBitmap: &data, rowBytes: w * 4, bounds: rect, format: .RGBA8, colorSpace: GPU.sRGB)
    }
    /// Top left origin.
    subscript(_ x: Int, _ y: Int) -> [Int] { let i = (y * w + x) * 4; return data[i..<(i + 4)].map(Int.init) }
    /// Every block of n by n pixels as one.
    func averaged(_ n: Int) -> Pixels {
        var o = self; o.w = w / n; o.h = h / n; o.data = [UInt8](repeating: 0, count: o.w * o.h * 4)
        for y in 0..<o.h { for x in 0..<o.w { for c in 0..<4 {
            var sum = 0
            for j in 0..<n { for i in 0..<n { sum += Int(data[((y * n + j) * w + x * n + i) * 4 + c]) } }
            o.data[(y * o.w + x) * 4 + c] = UInt8(sum / (n * n))
        } } }
        return o
    }
    /// Mean difference per channel, 0...255.
    func distance(_ o: Pixels) -> Double { zip(data, o.data).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(data.count) }
}

final class RenderTests: XCTestCase {
    let renderer = Renderer(frames: FakeFrames())

    func project(_ layers: [Layer], side: Double = 200) -> Project {
        var p = Project(name: "t", width: side, height: side)
        p.edit(p.root) { $0.layers = layers }
        return p
    }
    func render(_ p: Project, _ t: Double = 0.5, scale: Double = 1, final: Bool = false) -> Pixels {
        let c = p.rootComp
        return Pixels(renderer.image(p, at: t, options: .init(scale: scale, final: final)), CGRect(x: 0, y: 0, width: c.width * scale, height: c.height * scale))
    }
    func box(_ color: RGBA = .white, _ w: Double = 40, _ h: Double = 40) -> Layer {
        Layer(name: "box", content: .shape(ShapeSpec(width: w, height: h, fill: color)))
    }
    func clip() -> (MediaRef, Layer) {
        let m = MediaRef(name: "clip", file: "x", kind: .video, duration: 10, width: 200, height: 200)
        return (m, Layer(name: "clip", content: .media(m.id)))
    }
    func near(_ a: [Int], _ b: [Int], _ limit: Int = 6, _ note: String = "", line: UInt = #line) {
        XCTAssertTrue(zip(a, b).allSatisfy { abs($0 - $1) <= limit }, "\(a) is not \(b) \(note)", line: line)
    }

    func testPositionRotationAnchorAndParent() {
        var a = box(RGBA(r: 1, g: 0, b: 0), 60, 20)
        a.transform.x = Animated(50); a.transform.y = Animated(-30)
        var p = render(project([a]))
        near(p[150, 70], [255, 0, 0, 255]); near(p[100, 100], [0, 0, 0, 255])
        a.transform.rotation = Animated(90)
        p = render(project([a]))
        near(p[150, 95], [255, 0, 0, 255], 6, "turned upright"); near(p[172, 70], [0, 0, 0, 255])
        var null = Layer(name: "n", content: .null); null.transform.x = Animated(-100)
        a.parent = null.id
        near(render(project([a, null]))[50, 70], [255, 0, 0, 255])
        a.parent = nil; a.transform.anchorX = Animated(30); a.transform.rotation = Animated(0)
        near(render(project([a]))[125, 70], [255, 0, 0, 255], 6, "the right edge sits on the position")
    }

    func testClockwiseTurnMatchesScreen() {
        var a = box(.white, 100, 6); a.transform.rotation = Animated(45)
        let p = render(project([a]))
        near(p[125, 125], [255, 255, 255, 255], 6, "positive turns go clockwise"); near(p[125, 75], [0, 0, 0, 255])
    }

    func testBlendOpacityAndOrder() {
        let red = box(RGBA(r: 1, g: 0, b: 0)), green = box(RGBA(r: 0, g: 1, b: 0))
        near(render(project([red, green]))[100, 100], [255, 0, 0, 255])
        var half = red; half.transform.opacity = Animated(0.5)
        near(render(project([half, green]))[100, 100], [128, 128, 0, 255])
        var add = red; add.blend = .add
        near(render(project([add, green]))[100, 100], [255, 255, 0, 255])
        for m in BlendMode.allCases {
            var l = box(RGBA(r: 0.8, g: 0.4, b: 0.3)); l.blend = m
            XCTAssertEqual(render(project([l, box(RGBA(r: 0.3, g: 0.6, b: 0.5))]))[100, 100][3], 255, m.rawValue)
        }
    }

    func testMasksCutFeatherInvertAndCombine() {
        var a = Layer(name: "s", content: .solid(.white))
        a.masks = [Mask(shape: .ellipse, width: Animated(100), height: Animated(100))]
        var p = render(project([a]))
        near(p[100, 100], [255, 255, 255, 255]); near(p[60, 60], [0, 0, 0, 255])
        a.masks[0].inverted = true
        p = render(project([a]))
        near(p[100, 100], [0, 0, 0, 255]); near(p[20, 20], [255, 255, 255, 255])
        a.masks[0].inverted = false
        a.masks.append(Mask(shape: .rectangle, mode: .subtract, width: Animated(30), height: Animated(30)))
        p = render(project([a]))
        near(p[100, 100], [0, 0, 0, 255]); near(p[125, 100], [255, 255, 255, 255])
        a.masks = [Mask(shape: .rectangle, width: Animated(100), height: Animated(100), feather: Animated(40))]
        let edge = render(project([a]))[50, 100][0]
        XCTAssertTrue((90...165).contains(edge), "a feathered edge is half way at the edge, got \(edge)")
        a.masks = [Mask(shape: .path, points: [PathPoint(p: Point(x: -40, y: -40)), PathPoint(p: Point(x: 40, y: -40)), PathPoint(p: Point(x: -40, y: 40))])]
        p = render(project([a]))
        near(p[70, 70], [255, 255, 255, 255]); near(p[135, 135], [0, 0, 0, 255])
    }

    func testMattesAndKeys() {
        let red = Layer(name: "r", content: .solid(RGBA(r: 1, g: 0, b: 0)))
        var under = red; under.matte = .alpha
        var p = render(project([box(), under]))
        near(p[100, 100], [255, 0, 0, 255]); near(p[30, 30], [0, 0, 0, 255])
        under.matte = .alphaInverted
        near(render(project([box(), under]))[30, 30], [255, 0, 0, 255])
        var green = Layer(name: "g", content: .solid(RGBA(r: 0.05, g: 0.85, b: 0.15))); green.key = KeySpec()
        near(render(project([green, red]))[100, 100], [255, 0, 0, 255], 8, "green goes away")
        var skin = Layer(name: "k", content: .solid(RGBA(r: 0.85, g: 0.6, b: 0.5))); skin.key = KeySpec()
        near(render(project([skin]))[100, 100], [217, 153, 128, 255], 8, "skin stays")
        p = render(project([red])); near(p[0, 0], [255, 0, 0, 255])
    }

    func testCameraDepthAndParallax() {
        var near1 = box(), far = box()
        near1.transform.z = Animated(-120); far.transform.z = Animated(240)
        func width(_ l: Layer, _ extra: [Layer] = []) -> Int { let p = render(project([l] + extra)); return (0..<200).filter { p[$0, 100][0] > 128 }.count }
        XCTAssertEqual(width(box()), 40, accuracy: 1)
        XCTAssertEqual(width(near1), 80, accuracy: 2); XCTAssertEqual(width(far), 20, accuracy: 2)
        var cam = Layer(name: "cam", content: .camera(zoom: 240)); cam.transform.x = Animated(24)
        func centre(_ l: Layer) -> Double { let p = render(project([l, cam])); let on = (0..<200).filter { p[$0, 100][0] > 128 }; return Double(on.reduce(0, +)) / Double(max(1, on.count)) }
        XCTAssertLessThan(centre(near1), centre(box())); XCTAssertLessThan(centre(box()), centre(far))
        var side = box(); side.transform.rotationY = Animated(90)
        XCTAssertEqual(width(side), 0)
    }

    func testNestedCompositionAndLoopSafety() throws {
        var p = project([box(RGBA(r: 0, g: 0, b: 1))])
        let id = try XCTUnwrap(p.precompose([p.rootComp.layers[0].id], in: p.root, name: "in"))
        near(render(p)[100, 100], [0, 0, 255, 255])
        let inner = try XCTUnwrap(p.rootComp.layer(id)?.compID)
        let root = p.root
        p.edit(inner) { $0.layers.append(Layer(name: "loop", content: .comp(root))) }
        _ = render(p)
    }

    func testLoopInADamagedNodeGraphEnds() {
        var l = box(RGBA(r: 1, g: 0, b: 0)), g = NodeGraph(stack: [EffectLibrary.byID["invert"]!.instance(), EffectLibrary.byID["noir"]!.instance()])
        for i in g.wires.indices { g.wires[i].from = g.wires[i].to }
        l.graph = g; _ = render(project([l]))
    }

    func testAdjustmentLayerChangesOnlyWhatIsBelow() throws {
        var adj = Layer(name: "a", content: .adjustment); adj.effects = [try XCTUnwrap(EffectLibrary.byID["invert"]).instance()]
        var top = box(RGBA(r: 1, g: 0, b: 0)); top.transform.x = Animated(-60)
        let p = render(project([top, adj, box(RGBA(r: 0, g: 1, b: 0))]))
        near(p[40, 100], [255, 0, 0, 255]); near(p[100, 100], [255, 0, 255, 255]); near(p[180, 20], [255, 255, 255, 255])
    }

    func testMotionBlurSpreadsAMovingLayer() {
        var a = box(); a.transform.x = Animated(0, keys: [Keyframe(time: 0, value: -80, ease: .linear), Keyframe(time: 0.2, value: 80)])
        a.motionBlur = true
        let p = render(project([a]), 0.1, final: true), row = (0..<200).map { p[$0, 100][0] }
        XCTAssertTrue(row.contains { (20...235).contains($0) })
        a.motionBlur = false
        let q = render(project([a]), 0.1)
        XCTAssertEqual(row.reduce(0, +), (0..<200).map { q[$0, 100][0] }.reduce(0, +), accuracy: 400, "blur moves light around, it does not add any")
    }

    // MARK: Every effect

    /// Each effect must change the picture and each of its parameters must matter, in at least one of a few moments and settings.
    /// The clip is wide and leaves room around it, so shadows, outlines and corners show.
    private func check(_ effects: [EffectDef]) {
        let m = MediaRef(name: "clip", file: "x", kind: .video, duration: 10, width: 900, height: 600)
        func shot(_ e: EffectInstance?, _ t: Double) -> Pixels {
            var l = Layer(name: "clip", content: .media(m.id)); l.effects = e.map { [$0] } ?? []
            var p = project([l], side: 1080); p.media = [m]
            // Shadows are black, so they need something lighter to fall on.
            p.edit(p.root) { $0.background = RGBA(r: 0.5, g: 0.5, b: 0.5) }
            return render(p, t, scale: 0.15)
        }
        let times = [0.73, 0.2, 1.31, 2.1, 2.9], plain = times.map { shot(nil, $0) }
        // Untouched pictures differ by less than 0.001 through rounding.
        for d in effects {
            XCTAssertTrue(times.indices.contains { shot(d.instance(), times[$0]).distance(plain[$0]) > 0.01 }, "\(d.id) does nothing")
            for p in d.params {
                // A speed matters only when the thing it moves is on, so the other settings vary too.
                let company = [d.instance()] + [0.15, 0.8].map { k in d.instance(Dictionary(uniqueKeysWithValues: d.params.map { ($0.key, $0.range.lowerBound + ($0.range.upperBound - $0.range.lowerBound) * k) })) }
                let matters = company.contains { base in times.contains { t in
                    let looks = [0, 0.37, 0.62, 1].map { k -> Pixels in
                        var e = base; e.values[p.key] = Animated(p.range.lowerBound + (p.range.upperBound - p.range.lowerBound) * k); return shot(e, t)
                    }
                    return looks.dropFirst().contains { $0.distance(looks[0]) > 0.004 }
                } }
                XCTAssertTrue(matters, "\(d.id): \(p.title) does nothing")
            }
        }
    }
    func testEffectsPart1() { check(part(0)) }
    func testEffectsPart2() { check(part(1)) }
    func testEffectsPart3() { check(part(2)) }
    func testEffectsPart4() { check(part(3)) }
    private func part(_ n: Int) -> [EffectDef] { EffectLibrary.all.enumerated().filter { $0.offset % 4 == n }.map(\.element) }

    func testRevealsHideAndShowEverything() {
        let (m, base) = clip()
        for d in EffectLibrary.inCategory(.reveal) {
            func shot(_ v: Double?) -> Pixels {
                var l = base; l.effects = v.map { [d.instance(["progress": $0])] } ?? []
                var p = project([l]); p.media = [m]; return render(p)
            }
            XCTAssertLessThan(shot(1).distance(shot(nil)), 1.5, "\(d.id) at 1 shows the clip")
            let empty = shot(0)
            XCTAssertLessThan(Double(empty.data.enumerated().filter { $0.offset % 4 != 3 }.reduce(0) { $0 + Int($1.element) }) / Double(empty.w * empty.h * 3), 2, "\(d.id) at 0 hides it")
        }
    }

    func testPreviewAndExportSizesLookTheSame() throws {
        let (m, base) = clip()
        for id in ["glow", "gaussian", "halftone", "pixellate", "dropShadow"] {
            var l = base; l.transform.scaleX = Animated(0.6); l.transform.scaleY = Animated(0.6)
            l.effects = [try XCTUnwrap(EffectLibrary.byID[id]).instance()]
            var p = project([l]); p.media = [m]
            p.edit(p.root) { $0.background = RGBA(r: 0.5, g: 0.5, b: 0.5) }
            // Finished pixels are compared, as a preview and an export would show them.
            let far = render(p, 0.5, scale: 1).averaged(4).distance(render(p, 0.5, scale: 2).averaged(8))
            print("MEASURE preview and export differ", id, far)
            for k in [1.0, 2] { keep(renderer.image(p, at: 0.5, options: .init(scale: k)), CGRect(x: 0, y: 0, width: 200 * k, height: 200 * k), "size-\(id)-\(Int(k))") }
            XCTAssertLessThan(far, 5, id)
        }
    }

    private func keep(_ img: CIImage, _ r: CGRect, _ name: String) {
        guard let g = GPU.cgImage(img, r) else { return XCTFail("\(name) could not be drawn") }
        let a = XCTAttachment(image: UIImage(cgImage: g)); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    /// One picture of every effect at its normal settings, to look through by eye.
    func testDrawASheetOfEveryEffect() throws {
        let m = MediaRef(name: "clip", file: "x", kind: .video, duration: 10, width: 900, height: 600), all = EffectLibrary.all
        for page in 0..<((all.count + 59) / 60) {
            let part = all.dropFirst(page * 60).prefix(60), size = CGSize(width: 10 * 150, height: 6 * 126), f = UIGraphicsImageRendererFormat(); f.scale = 1
            let sheet = UIGraphicsImageRenderer(size: size, format: f).image { _ in
                for (i, d) in part.enumerated() {
                    var l = Layer(name: "c", content: .media(m.id)); l.effects = [d.instance(d.category == .reveal ? ["progress": 0.5] : [:])]
                    var p = Project(name: "s", width: 1080, height: 800); p.media = [m]; p.edit(p.root) { $0.layers = [l]; $0.background = RGBA(r: 0.5, g: 0.5, b: 0.5) }
                    let r = CGRect(x: 0, y: 0, width: 146, height: 108), at = CGPoint(x: i % 10 * 150, y: i / 10 * 126)
                    if let g = GPU.cgImage(renderer.image(p, at: 0.73, options: .init(scale: 146.0 / 1080)), r) { UIImage(cgImage: g).draw(at: at) }
                    (d.id as NSString).draw(at: CGPoint(x: at.x + 2, y: at.y + 109), withAttributes: [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.white])
                }
            }
            let a = XCTAttachment(image: sheet); a.name = "effects-\(page)"; a.lifetime = .keepAlways; add(a)
        }
    }

    // MARK: Node graph

    func testNodeGraphMatchesStackAndBranches() throws {
        let (m, base) = clip()
        let e = try XCTUnwrap(EffectLibrary.byID["swirl"]).instance(), f = try XCTUnwrap(EffectLibrary.byID["sepia"]).instance()
        func shot(_ change: (inout Layer) -> Void) -> Pixels { var l = base; change(&l); var p = project([l]); p.media = [m]; return render(p) }
        let stack = shot { $0.effects = [e, f] }
        XCTAssertLessThan(stack.distance(shot { $0.graph = NodeGraph(stack: [e, f]) }), 0.01)
        var g = NodeGraph(stack: [e])
        let merge = NodeGraph.Node(kind: .merge(.difference, amount: 1))
        g.nodes.append(merge)
        g.connect(g.nodes[0].id, to: merge.id, input: 0); g.connect(g.nodes[1].id, to: merge.id, input: 1); g.connect(merge.id, to: g.nodes[2].id)
        let mixed = shot { $0.graph = g }
        near(mixed[2, 2], [0, 0, 0, 255], 10, "the corner is not swirled, so the difference is black")
        XCTAssertGreaterThan(mixed.distance(shot { _ in }), 5)
    }

    // MARK: Puppet

    func testPuppetPinsBendWithoutMovingTheRest() {
        var a = box(.white, 120, 20)
        a.puppet = Puppet(pins: [Pin(at: Point(x: -55, y: 0)), Pin(at: Point(x: 0, y: 0)), Pin(at: Point(x: 55, y: 0))])
        let still = render(project([a]))
        near(still[100, 100], [255, 255, 255, 255])
        a.puppet!.pins[2].y = Animated(-40)
        let bent = render(project([a]))
        near(bent[45, 100], [255, 255, 255, 255], 6, "the pinned end stays")
        near(bent[155, 60], [255, 255, 255, 255], 6, "the pulled end follows"); near(bent[155, 100], [0, 0, 0, 255])
        a.puppet!.strength = 0
        XCTAssertLessThan(render(project([a])).distance(still), 0.01)
        a.puppet = Puppet(pins: [Pin(at: Point(x: 0, y: 0))]); a.puppet!.pins[0].rotation = Animated(90)
        near(render(project([a]))[100, 145], [255, 255, 255, 255], 6, "one pin can turn the whole picture")
    }

    func testPuppetIsSharpAndInPlaceWhenAlmostStill() {
        let (m, base) = clip()
        var p = project([base]); p.media = [m]
        let plain = render(p)
        var l = base; l.puppet = Puppet(pins: [Pin(at: Point(x: 0, y: 0)), Pin(at: Point(x: 50, y: 50))])
        l.puppet!.pins[0].x = Animated(0.01)
        p.edit(p.root) { $0.layers = [l] }
        XCTAssertLessThan(render(p).distance(plain), 1.5, "drawing through the mesh does not shift, flip or recolour")
    }

    // MARK: Text

    func testTextStylesAndReveals() {
        func shot(_ change: (inout TextSpec) -> Void, _ t: Double = 2) -> Pixels {
            var s = TextSpec(); s.text = "Ab cd\nEf"; s.size = 50; change(&s)
            return render(project([Layer(name: "t", content: .text(s))]), t)
        }
        let plain = shot { _ in }
        XCTAssertGreaterThan(plain.data.filter { $0 > 200 }.count, 41000)
        let styles: [(String, (inout TextSpec) -> Void)] = [
            ("tracking", { $0.tracking = 8 }), ("stroke", { $0.strokeWidth = 5; $0.strokeColor = RGBA(r: 1, g: 0, b: 0) }), ("gradient", { $0.gradientTo = RGBA(r: 0, g: 0, b: 1) }),
            ("extrude", { $0.extrude = 10; $0.extrudeColor = RGBA(r: 0, g: 0.6, b: 0) }), ("left", { $0.align = .left }), ("spacing", { $0.lineSpacing = 1.5 }), ("font", { $0.font = "Georgia" }),
        ]
        for (name, change) in styles { XCTAssertGreaterThan(shot(change).distance(plain), 0.5, name) }
        for move in TextSpec.Move.allCases where move != .none {
            for unit in TextSpec.Unit.allCases {
                func at(_ p: Double) -> Pixels { shot { $0.move = move; $0.unit = unit; $0.progress = Animated(p) } }
                XCTAssertGreaterThan(at(0).distance(plain), 1, "\(move) \(unit) starts hidden")
                // Typing has no in-between for a single unit.
                if (move, unit) != (.typewriter, .whole) { XCTAssertGreaterThan(at(0.4).distance(plain), 0.1, "\(move) \(unit) is under way") }
                if move != .wave { XCTAssertLessThan(at(1).distance(plain), 0.3, "\(move) \(unit) ends as plain text") }
            }
        }
    }
}
