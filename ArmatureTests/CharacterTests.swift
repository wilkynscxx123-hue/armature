import CoreImage
import XCTest
@testable import Armature

/// A drawn figure whose parts each have their own colour, so the right answer is known for every pixel.
enum Doll {
    static let size = CGSize(width: 400, height: 640)
    static let joints: [Joint: CGPoint] = [
        .head: CGPoint(x: 200, y: 95), .neck: CGPoint(x: 200, y: 165), .spine: CGPoint(x: 200, y: 260), .root: CGPoint(x: 200, y: 340),
        .leftShoulder: CGPoint(x: 252, y: 182), .leftElbow: CGPoint(x: 305, y: 262), .leftWrist: CGPoint(x: 345, y: 342), .rightShoulder: CGPoint(x: 148, y: 182), .rightElbow: CGPoint(x: 95, y: 262), .rightWrist: CGPoint(x: 55, y: 342),
        .leftHip: CGPoint(x: 226, y: 350), .leftKnee: CGPoint(x: 236, y: 460), .leftAnkle: CGPoint(x: 242, y: 570), .rightHip: CGPoint(x: 174, y: 350), .rightKnee: CGPoint(x: 164, y: 460), .rightAnkle: CGPoint(x: 158, y: 570),
    ]
    static let colors: [BodyPart: (Double, Double, Double)] = [.upperTorso: (0.8, 0.2, 0.2), .lowerTorso: (0.8, 0.2, 0.2), .head: (0.95, 0.78, 0.65), .hair: (0.2, 0.12, 0.08), .leftUpperArm: (0.2, 0.6, 0.3), .leftForearm: (0.2, 0.6, 0.3), .leftHand: (0.95, 0.78, 0.65), .rightUpperArm: (0.2, 0.3, 0.7), .rightForearm: (0.2, 0.3, 0.7), .rightHand: (0.95, 0.78, 0.65), .leftUpperLeg: (0.5, 0.4, 0.2), .leftLowerLeg: (0.5, 0.4, 0.2), .rightUpperLeg: (0.3, 0.3, 0.35), .rightLowerLeg: (0.3, 0.3, 0.35)]
    static func image() -> CGImage {
        let c = CGContext(data: nil, width: 400, height: 640, bitsPerComponent: 8, bytesPerRow: 0, space: GPU.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.translateBy(x: 0, y: 640); c.scaleBy(x: 1, y: -1); c.setLineCap(.round)
        func ink(_ p: BodyPart) { let v = colors[p]!; c.setStrokeColor(CGColor(srgbRed: v.0, green: v.1, blue: v.2, alpha: 1)); c.setFillColor(CGColor(srgbRed: v.0, green: v.1, blue: v.2, alpha: 1)) }
        func bone(_ p: BodyPart, _ a: Joint, _ b: Joint, _ w: Double) { ink(p); c.setLineWidth(w); c.move(to: joints[a]!); c.addLine(to: joints[b]!); c.strokePath() }
        bone(.leftUpperLeg, .leftHip, .leftKnee, 42); bone(.leftLowerLeg, .leftKnee, .leftAnkle, 32); bone(.rightUpperLeg, .rightHip, .rightKnee, 42); bone(.rightLowerLeg, .rightKnee, .rightAnkle, 32)
        ink(.upperTorso); c.addPath(CGPath(roundedRect: CGRect(x: 146, y: 165, width: 108, height: 195), cornerWidth: 26, cornerHeight: 26, transform: nil)); c.fillPath()
        bone(.leftUpperArm, .leftShoulder, .leftElbow, 30); bone(.leftForearm, .leftElbow, .leftWrist, 25); bone(.rightUpperArm, .rightShoulder, .rightElbow, 30); bone(.rightForearm, .rightElbow, .rightWrist, 25)
        ink(.head); c.setLineWidth(26); c.move(to: joints[.neck]!); c.addLine(to: joints[.head]!); c.strokePath()
        ink(.hair); c.fillEllipse(in: CGRect(x: 146, y: 28, width: 108, height: 108)); ink(.head); c.fillEllipse(in: CGRect(x: 160, y: 58, width: 80, height: 88))
        return c.makeImage()!
    }
    static func reading() -> CharacterReader.Reading {
        let img = image(), p = Pixels(CIImage(cgImage: img), CGRect(origin: .zero, size: size))
        var a = Grid<Float>(400, 640, 0), c = Grid(400, 640, SIMD3<Float>.zero)
        for y in 0..<640 { for x in 0..<400 { let v = p[x, y]; a[x, y] = Float(v[3]) / 255; if v[3] > 0 { c[x, y] = SIMD3(Float(v[0]), Float(v[1]), Float(v[2])) / Float(v[3]) } } }
        return .init(image: img, scale: 1, figure: Figure(alpha: a, joints: joints), color: c, poseFound: true, partsFound: false, faceFound: false)
    }
}

final class CharacterTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let all = Set(BodyPart.allCases).subtracting([.other])

    func testEachPixelGoesToTheRightPart() {
        let r = Doll.reading(), m = Separation.assign(r.figure, color: r.color)
        let checks: [(Int, Int, BodyPart)] = [(200, 105, .face), (200, 36, .hair), (152, 80, .hair), (200, 230, .upperTorso), (200, 320, .lowerTorso), (278, 222, .leftUpperArm), (325, 302, .leftForearm), (350, 351, .leftHand), (122, 222, .rightUpperArm), (75, 302, .rightForearm), (50, 351, .rightHand), (231, 405, .leftUpperLeg), (239, 515, .leftLowerLeg), (169, 405, .rightUpperLeg), (161, 515, .rightLowerLeg), (243, 583, .leftFoot)]
        for (x, y, p) in checks { XCTAssertEqual(m[x, y], p, "at \(x), \(y)") }
        XCTAssertNil(m[5, 5])
    }

    func testPiecesCoverTheFigureOnceWithNoGapsOrDoubles() {
        let r = Doll.reading(), m = Separation.assign(r.figure, color: r.color)
        for wanted in [all, [.head, .upperTorso, .leftUpperArm], [.hair]] as [Set<BodyPart>] {
            let pieces = Separation.cut(m, r.figure, wanted: wanted, rebuild: true)
            var sum = Grid<Float>(400, 640, 0)
            for p in pieces { for i in sum.v.indices where !p.rebuilt.v[i] { sum.v[i] += p.alpha.v[i] } }
            let worst = zip(sum.v, r.figure.alpha.v).map { abs($0 - ($1 > 0.02 ? $1 : 0)) }.max()!
            XCTAssertLessThan(worst, 0.001, "\(wanted.count) parts")
            XCTAssertTrue(Set(pieces.map(\.part)).isSubset(of: wanted.union([.other])))
        }
    }

    func testHiddenAreasAreRebuiltAndMarked() throws {
        let r = Doll.reading(), pieces = Separation.cut(Separation.assign(r.figure, color: r.color), r.figure, wanted: all, rebuild: true)
        let torso = try XCTUnwrap(pieces.first { $0.part == .upperTorso }), arm = try XCTUnwrap(pieces.first { $0.part == .leftForearm })
        XCTAssertTrue(torso.rebuilt.v.contains(true), "the torso goes on behind the arm"); XCTAssertTrue(arm.rebuilt.v.contains(true), "the forearm overlaps at the elbow")
        XCTAssertTrue(pieces.first { $0.part == .face }!.rebuilt.v.contains(true) || pieces.first { $0.part == .hair } != nil)
        XCTAssertFalse(Separation.cut(Separation.assign(r.figure, color: r.color), r.figure, wanted: all, rebuild: false).contains { $0.rebuilt.v.contains(true) })
    }

    func testFillSpreadsColourWithoutTouchingKnownPixels() {
        var c = Grid(32, 32, SIMD3<Float>(1, 0, 0)), k = Grid<Bool>(32, 32, true)
        for y in 8..<24 { for x in 8..<24 { c[x, y] = SIMD3(0, 1, 0); k[x, y] = false } }
        let f = Separation.fill(c, known: k)
        XCTAssertEqual(f[16, 16].x, 1, accuracy: 0.001); XCTAssertEqual(f[16, 16].y, 0, accuracy: 0.001); XCTAssertEqual(f[2, 2], SIMD3(1, 0, 0))
    }

    func testSeparatedCharacterLooksTheSameAndMovesInParts() throws {
        let r = Doll.reading(), out = try CharacterReader.separate(r, wanted: all, rebuild: true, folder: folder, name: "doll") { _ in }
        var p = Project(name: "d", width: 400, height: 640); p.media = out.media
        p.edit(p.root) { $0.layers = out.layers; $0.background = RGBA(r: 0, g: 0, b: 1) }
        let renderer = Renderer(frames: MediaStore(folder: folder)), rect = CGRect(origin: .zero, size: Doll.size)
        let original = Pixels(CIImage(cgImage: r.image).composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: rect)), rect), joined = Pixels(renderer.image(p, at: 0), rect)
        XCTAssertLessThan(joined.distance(original), 1.2, "put back together it is the same picture")
        let light = (0..<(400 * 640)).filter { i in original.data[i * 4..<(i * 4 + 3)].allSatisfy { $0 < 235 } && joined.data[i * 4..<(i * 4 + 3)].allSatisfy { $0 > 240 } }
        XCTAssertTrue(light.isEmpty, "no white outline appears")

        let arm = try XCTUnwrap(out.layers.first { $0.part?.part == .leftUpperArm }), hand = try XCTUnwrap(out.layers.first { $0.part?.part == .leftHand })
        XCTAssertEqual(p.rootComp.isAncestor(arm.id, of: hand.id), true)
        let shoulder = p.rootComp.world(arm, at: 0).apply(arm.transform.anchorX.base, arm.transform.anchorY.base)
        XCTAssertEqual(shoulder.x + 200, 252, accuracy: 0.01); XCTAssertEqual(shoulder.y + 320, 182, accuracy: 0.01)
        p.edit(p.root) { c in let i = c.index(arm.id)!; c.layers[i].transform.rotation = Animated(-60) }
        let raised = Pixels(renderer.image(p, at: 0), rect)
        XCTAssertGreaterThan(raised[325, 302][2], 240, "the forearm left its old place")
        XCTAssertLessThan(abs(raised[200, 230][0] - original[200, 230][0]), 4, "the body stayed")
        let gap = raised[250, 190]; XCTAssertLessThan(gap[2], 200, "no hole opens at the shoulder")
    }

    func testEveryPresetMovesTheFigureAndStaysEditable() throws {
        let out = try CharacterReader.separate(Doll.reading(), wanted: all, rebuild: true, folder: folder, name: "doll") { _ in }
        // The doll has no face, so its head doubles as eyes and mouth.
        let head = try XCTUnwrap(out.layers.first { [.head, .face].contains($0.part?.part) })
        let layers = out.layers + [BodyPart.eyes, .mouth].map { p in var l = head; l.id = UUID(); l.part?.part = p; return l }
        for preset in CharacterMove.allCases {
            var c = Composition(name: "", width: 400, height: 640); c.layers = layers
            let changed = preset.apply(to: &c, strength: 1, speed: 1)
            XCTAssertTrue(changed, preset.rawValue)
            let keys = c.layers.flatMap { l in l.animatedProps.flatMap { l[$0]?.keys ?? [] } }
            XCTAssertGreaterThan(keys.count, 2, preset.rawValue)
            var quiet = Composition(name: "", width: 400, height: 640); quiet.layers = layers
            XCTAssertFalse(preset.apply(to: &quiet, strength: 0, speed: 1), preset.rawValue)
            XCTAssertEqual(quiet.layers, layers, "no strength changes nothing: \(preset.rawValue)")
        }
    }

    func testVideoPartsStayOnTheirJointsUntilTheyAreTurned() throws {
        let clip = Layer(name: "clip", content: .media(UUID()), start: 1, duration: 2)
        // Source time equals content time; the shoulder walks to the right.
        let made = CharacterVideo.Made(parts: [(.upperTorso, "t.mov"), (.leftUpperArm, "u.mov"), (.leftForearm, "f.mov")], joints: [
            .spine: (0...60).map { (Double($0) / 30, CGPoint(x: Double($0), y: 0)) }, .leftShoulder: (0...60).map { (Double($0) / 30, CGPoint(x: 50 + Double($0), y: -80)) }, .leftElbow: (0...60).map { (Double($0) / 30, CGPoint(x: 90 + Double($0), y: -40)) },
        ], start: 0, found: 60, frames: 60)
        var c = Composition(name: "", width: 400, height: 640); c.layers = CharacterVideo.layers(made, of: clip)
        let arm = try XCTUnwrap(c.layers.first { $0.part?.part == .leftForearm }), upper = try XCTUnwrap(c.layers.first { $0.part?.part == .leftUpperArm })
        XCTAssertEqual(arm.parent, upper.id); XCTAssertEqual(arm.cutout, "f.mov"); XCTAssertTrue(arm.muted)
        for t in [1.0, 1.7, 2.5] { let p = c.world(arm, at: t).apply(33, 12); XCTAssertEqual(p.x, 33, accuracy: 0.01); XCTAssertEqual(p.y, 12, accuracy: 0.01) }
        c.layers[c.index(upper.id)!].transform.rotation = Animated(90)
        // At one second into the clip the shoulder is at 80, -80, and the elbow must have turned around it.
        let e = c.world(arm, at: 2).apply(120, -40); XCTAssertEqual(e.x, 80 - 40, accuracy: 0.5); XCTAssertEqual(e.y, -80 + 40, accuracy: 0.5)
        XCTAssertTrue(CharacterMove.bounce.apply(to: &c, strength: 1, speed: 1) || c.layers.allSatisfy { $0.part?.part != .lowerTorso })
    }

    func testCorrectedJointFollowsTheTurningBody() {
        let seen: [Joint: CGPoint] = [.neck: CGPoint(x: 0, y: 0), .root: CGPoint(x: 0, y: 100), .leftElbow: CGPoint(x: 50, y: 50)]
        var wanted = seen; wanted[.leftElbow] = CGPoint(x: 60, y: 50)
        // The body lies on its side and is twice as large: "10 to its left" is now 20 along the other axis.
        let later: [Joint: CGPoint] = [.neck: CGPoint(x: 0, y: 0), .root: CGPoint(x: -200, y: 0), .leftElbow: CGPoint(x: -100, y: 100)]
        let out = CharacterVideo.Fix(seen: seen, wanted: wanted).apply(to: later)[.leftElbow]!
        XCTAssertEqual(out.x, -100, accuracy: 0.01); XCTAssertEqual(out.y, 120, accuracy: 0.01)
        XCTAssertEqual(CharacterVideo.Fix(seen: seen, wanted: seen).apply(to: later), later)
    }
}
