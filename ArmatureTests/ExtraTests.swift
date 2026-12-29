import XCTest
import CoreImage
@testable import Armature

@MainActor
final class ExtraTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func setUpWithError() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    func testProjectFileComesBackWholeAndTamperedOnesAreRefused() throws {
        let l = Library(root: folder.appendingPathComponent("p")); var p = Project(name: "Trip / 1")
        p.media = [MediaRef(name: "a", file: "a.bin", kind: .image, width: 4, height: 4)]
        try l.create(p); let bytes = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }); try bytes.write(to: l.media(p.id).appendingPathComponent("a.bin"))
        let file = try l.pack(p.id), id = try l.unpack(file)
        XCTAssertNotEqual(id, p.id); XCTAssertEqual(try l.load(id).name, p.name); XCTAssertEqual(try Data(contentsOf: l.media(id).appendingPathComponent("a.bin")), bytes)
        let good = try Data(contentsOf: file), count = try FileManager.default.contentsOfDirectory(atPath: l.root.path).count
        // Same length, so only the name is wrong: it points out of the folder.
        var out = good; while let r = out.range(of: Data("\"a.bin\"".utf8)) { out.replaceSubrange(r, with: Data("\"../ab\"".utf8)) }
        for (n, bad) in [good.dropLast(1), good + Data([0]), good.prefix(10), Data("hello".utf8), out].enumerated() {
            let u = folder.appendingPathComponent("bad\(n).armature"); try Data(bad).write(to: u)
            XCTAssertThrowsError(try l.unpack(u), "\(n)")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: l.root.path).count, count, "a refused file leaves nothing behind")
    }

    func testColourLookIsReadAndApplied() throws {
        // Swaps red and blue.
        var t = "TITLE \"swap\"\n# note\nLUT_3D_SIZE 2\n"
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { t += "\(b) \(g) \(r)\n" } } }
        let look = try ColorLook.parse(t), r = CGRect(x: 0, y: 0, width: 8, height: 8)
        let img = CIImage(color: CIColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1, colorSpace: GPU.sRGB)!).cropped(to: r)
        func rgb(_ i: CIImage) -> [Int] { Pixels(i, r)[4, 4] }
        for (a, b) in zip(rgb(look.apply(to: img, 1)), [51, 102, 204, 255]) { XCTAssertEqual(a, b, accuracy: 3) }
        for (a, b) in zip(rgb(look.apply(to: img, 0.5)), [128, 102, 128, 255]) { XCTAssertEqual(a, b, accuracy: 3) }
        let half = EffectLibrary.opacity(img, 0.5); XCTAssertEqual(rgb(look.apply(to: half, 1))[3], 128, accuracy: 2, "transparency stays")
        for bad in ["", "LUT_3D_SIZE 999999", "LUT_1D_SIZE 2\n0 0 0\n1 1 1", "LUT_3D_SIZE 2\n0 0 0", "LUT_3D_SIZE 2\nnan 0 0", "0 0 0", t + "0 0 0\n", "DOMAIN_MAX 4 4 4\n" + t] { XCTAssertThrowsError(try ColorLook.parse(bad), bad) }
    }

    func testMusicGoesDownUnderTheVoice() async throws {
        var level = [Float](repeating: 0.001, count: 200)
        for i in 40..<120 where !(80..<88).contains(i) { level[i] = 0.2 }
        level[160] = 0.3
        let voice = Ducker.spans(level)
        XCTAssertEqual(voice.count, 1, "the short pause belongs to the speech, the click does not"); XCTAssertEqual(voice[0].lowerBound, 2, accuracy: 0.001); XCTAssertEqual(voice[0].upperBound, 6, accuracy: 0.001)
        let v = Ducker.lower(Animated(0.8), during: voice, to: 0.25)
        XCTAssertEqual(v.at(0), 0.8, accuracy: 1e-6); XCTAssertEqual(v.at(4), 0.2, accuracy: 1e-6); XCTAssertEqual(v.at(9), 0.8, accuracy: 1e-6); XCTAssertEqual(v.at(6.25), 0.5, accuracy: 1e-6)
        // The whole way: two real sound files on a timeline.
        let quiet = [Float](repeating: 0, count: 48000), tone = MediaTests.tone(440, 1)
        MediaTests.writeWav(quiet + tone + quiet, folder.appendingPathComponent("v.wav")); MediaTests.writeWav(tone + tone + tone, folder.appendingPathComponent("m.wav"))
        var p = Project(name: "d"); let a = MediaRef(name: "v", file: "v.wav", kind: .audio, duration: 3, hasAudio: true), b = MediaRef(name: "m", file: "m.wav", kind: .audio, duration: 3, hasAudio: true); p.media = [a, b]
        let speak = Layer(name: "voice", content: .media(a.id), duration: 3), music = Layer(name: "music", content: .media(b.id), duration: 3)
        p.edit(p.root) { $0.layers = [speak, music] }
        let s = EditorStore(p, library: nil, folder: folder), ok = await AITools.duck(speak, s); XCTAssertTrue(ok)
        XCTAssertEqual(s.comp.layers[1].volume.at(1.5), 0.25, accuracy: 0.01); XCTAssertEqual(s.comp.layers[1].volume.at(0.3), 1, accuracy: 0.01); XCTAssertFalse(s.comp.layers[0].volume.isAnimated)
        s.undo(); XCTAssertFalse(s.comp.layers[1].volume.isAnimated)
    }

    func testReplacingKeepsSizeMovementAndMasks() throws {
        var p = Template.screens.build(name: "t", width: 1080, height: 1920, fps: 30); let photo = MediaRef(name: "photo", file: "x.png", kind: .image, width: 4000, height: 3000); p.media = [photo]
        let s = EditorStore(p, library: nil, folder: folder), old = s.comp.layers[0]
        XCTAssertTrue(s.replace(old.id, with: photo)); let new = s.comp.layers[0], k = 1920.0 / 3000
        XCTAssertEqual(new.transform.scaleY.at(1), k, accuracy: 1e-9); XCTAssertEqual(new.transform.x, old.transform.x); XCTAssertEqual(new.masks[0].height.base * k, old.masks[0].height.base, accuracy: 1e-6)
        XCTAssertEqual(new.masks[0].y.base * k, old.masks[0].y.base, accuracy: 1e-6); XCTAssertEqual(new.start, old.start); XCTAssertEqual(new.duration, old.duration)
        XCTAssertFalse(s.replace(old.id, with: MediaRef(name: "song", file: "s.m4a", kind: .audio)))
    }

    func testEveryTemplateDrawsInEveryShape() throws {
        let r = Renderer(frames: MediaStore(folder: folder))
        for t in Template.allCases { for (w, h) in [(1080.0, 1920.0), (1920, 1080), (1080, 1080)] {
            let p = t.build(name: t.title, width: w, height: h, fps: 30)
            XCTAssertGreaterThan(p.rootComp.duration, 2, t.rawValue)
            let px = Pixels(r.image(p, at: t.still, options: .init(scale: 0.1)), CGRect(x: 0, y: 0, width: w / 10, height: h / 10))
            var seen: Set<[Int]> = []
            for x in stride(from: 2, to: Int(w / 10) - 2, by: 4) { for y in stride(from: 2, to: Int(h / 10) - 2, by: 4) { seen.insert(px[x, y].prefix(3).map { $0 / 24 }) } }
            XCTAssertGreaterThan(seen.count, 1, "\(t.rawValue) \(w)x\(h) shows only one colour")
            var c = p; try c.check(); XCTAssertEqual(c, p, "templates pass the same checks as files")
        } }
    }
}
