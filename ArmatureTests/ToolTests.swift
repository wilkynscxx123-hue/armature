import AVFoundation
import CoreImage
import SwiftUI
import XCTest
@testable import Armature

final class ToolTests: XCTestCase {
    private var folder: URL!
    override func setUpWithError() throws { folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testCaptionFilesGoInAndOut() throws {
        let srt = "1\r\n00:00:01,500 --> 00:00:03,000\r\nHello there\r\nfriend\r\n\r\n2\r\n00:01:00,000 --> 00:01:02,250\r\nBye\r\n"
        let a = try Captions.parse(srt); XCTAssertEqual(a.count, 2); XCTAssertEqual(a[0].start, 1.5); XCTAssertEqual(a[0].end, 3); XCTAssertEqual(a[1].start, 60); XCTAssertEqual(a[1].text, "Bye"); XCTAssertTrue(a[0].text.contains("friend"))
        let b = try Captions.parse(Captions.srt(a)); XCTAssertEqual(b.map(\.start), a.map(\.start)); XCTAssertEqual(b.map(\.text), a.map(\.text))
        let v = try Captions.parse("WEBVTT\n\n00:01.000 --> 00:02.000 align:middle\nShort time\n"); XCTAssertEqual(v.first?.start, 1); XCTAssertEqual(v.first?.text, "Short time")
        XCTAssertThrowsError(try Captions.parse("nothing here"))
    }

    func testPaintingMovesPixelsBetweenPartsAndRestoresThem() throws {
        let made = try CharacterReader.separate(Doll.reading(), wanted: Set(BodyPart.allCases).subtracting([.other]), rebuild: true, folder: folder, name: "doll") { _ in }
        var p = Project(name: "", width: 400, height: 640), source = MediaRef(name: "doll", file: try Library.writePNG(Doll.image(), to: folder), kind: .image, width: 400, height: 640)
        source.id = UUID(); p.media = made.media + [source]
        p.edit(p.root) { c in c.layers = made.layers.map { var l = $0; l.part?.source = source.id; return l } }
        let arm = try XCTUnwrap(p.rootComp.layers.first { $0.part?.part == .leftForearm }), rect = CGRect(x: 0, y: 0, width: 400, height: 640)
        func look(_ q: Project) -> Pixels { Pixels(Renderer(frames: MediaStore(folder: folder)).image(q, at: 0), rect) }
        let before = look(p), m = p.rootComp.world(arm, at: 0).inverse, mid = m.apply(325 - 200, 302 - 320)
        XCTAssertGreaterThan(before[325, 302][3], 250)
        let gone = try PartEditor.paint(.erase, [CGPoint(x: mid.x, y: mid.y)], .init(radius: 6, hardness: 1), layer: arm.id, in: p, comp: p.root, folder: folder).project
        XCTAssertGreaterThan(look(gone).distance(before), 0.01, "the brush took something away")
        let back = try PartEditor.paint(.restore, [CGPoint(x: mid.x, y: mid.y)], .init(radius: 9, hardness: 1), layer: arm.id, in: gone, comp: gone.root, folder: folder).project
        XCTAssertLessThan(look(back).distance(before), 0.05, "restoring brings the original pixels back")
        let two = Set(p.rootComp.layers.filter { [.leftForearm, .leftUpperArm].contains($0.part?.part) }.map(\.id))
        let merged = try PartEditor.merge(two, in: p, comp: p.root, folder: folder).project
        XCTAssertEqual(merged.rootComp.layers.count, p.rootComp.layers.count - 1); XCTAssertLessThan(look(merged).distance(before), 0.4, "merging keeps the picture")
    }

    func testRemovedObjectIsFilledFromItsSurroundings() {
        let r = CGRect(x: 0, y: 0, width: 200, height: 150)
        let ground = CIImage(color: CIColor(red: 0.2, green: 0.6, blue: 0.3)).cropped(to: r), thing = CIImage(color: .red).cropped(to: CGRect(x: 80, y: 60, width: 30, height: 30))
        let hole = CIImage(color: .white).cropped(to: CGRect(x: 76, y: 56, width: 38, height: 38)).composited(over: CIImage(color: .black).cropped(to: r))
        let out = Pixels(Fill.picture(thing.composited(over: ground), hole: hole) { _ in }, r), clean = Pixels(ground, r)
        XCTAssertLessThan(abs(out[95, 75][0] - clean[95, 75][0]), 12, "\(out[95, 75])"); XCTAssertLessThan(out.distance(clean), 2)
    }

    func testWrittenVideoKeepsItsTransparency() throws {
        let url = folder.appendingPathComponent("a.mov"), r = CGRect(x: 0, y: 0, width: 128, height: 96), w = try VideoWriter(url: url, size: r.size, fps: 30, alpha: true)
        for i in 0..<12 { try w.add(CIImage(color: .red).cropped(to: CGRect(x: Double(i) * 4, y: 0, width: 40, height: 96)).composited(over: CIImage(color: .clear).cropped(to: r))) }
        let d = try w.finish(); XCTAssertEqual(d, 0.4, accuracy: 0.02)
        let store = MediaStore(folder: folder), ref = MediaRef(name: "a", file: "a.mov", kind: .video, duration: d, width: 128, height: 96)
        let p = Pixels(try XCTUnwrap(store.image(ref, at: 0, scale: 1, mode: .nearest)), r)
        XCTAssertGreaterThan(p[15, 48][3], 240); XCTAssertGreaterThan(p[15, 48][0], 200); XCTAssertLessThan(p[100, 48][3], 12, "outside stays see-through")
    }

    /// The preview must not be upside down.
    func testScreenPictureIsUpright() throws {
        let r = CGRect(x: 0, y: 0, width: 64, height: 64), top = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 32, width: 64, height: 32)).composited(over: CIImage(color: .blue).cropped(to: r))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 64, height: 64, mipmapped: false); d.usage = [.renderTarget, .shaderRead, .shaderWrite]; d.storageMode = .shared
        let t = try XCTUnwrap(GPU.device.makeTexture(descriptor: d)), b = try XCTUnwrap(GPU.queue.makeCommandBuffer())
        GPU.draw(top, to: t, commands: b); b.commit(); b.waitUntilCompleted()
        var px = [UInt8](repeating: 0, count: 64 * 64 * 4); t.getBytes(&px, bytesPerRow: 256, from: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0)
        XCTAssertGreaterThan(px[(8 * 64 + 32) * 4 + 2], 200, "the first rows are the top of the picture"); XCTAssertGreaterThan(px[(56 * 64 + 32) * 4], 200)
    }

    @MainActor func testReframingFillsTheNewShapeAndLeavesOverlaysSmall() async throws {
        let file = try Library.writePNG(Doll.image(), to: folder), back = MediaRef(name: "b", file: file, kind: .image, width: 400, height: 640)
        var p = Project(name: "", width: 400, height: 640); p.media = [back]
        var logo = Layer(name: "logo", content: .media(back.id)); logo.transform.scaleX = Animated(0.2); logo.transform.scaleY = Animated(0.2); logo.transform.x = Animated(100)
        p.edit(p.root) { $0.layers = [logo, Layer(name: "back", content: .media(back.id))] }
        let store = EditorStore(p, library: nil, folder: folder)
        let ok = await AITools.reframe(store, width: 640, height: 400); XCTAssertTrue(ok)
        XCTAssertEqual(store.comp.width, 640); XCTAssertEqual(store.comp.layers[1].transform.scaleX.base, 1.6, accuracy: 0.001)
        XCTAssertLessThanOrEqual(abs(store.comp.layers[1].transform.y.base), (640 * 1.6 - 400) / 2 + 0.01, "no edge shows")
        XCTAssertEqual(store.comp.layers[0].transform.scaleX.base, 0.125, accuracy: 0.001); XCTAssertEqual(store.comp.layers[0].transform.x.base, 160, accuracy: 0.01)
    }

    func testModelsAreInTheApp() async throws {
        for n in ["BodyParts", "Upscaler"] { XCTAssertNotNil(Bundle.main.url(forResource: n, withExtension: "mlmodelc"), n) }
    }
}
