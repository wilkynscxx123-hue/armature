import XCTest
@testable import Armature

final class AssistantTests: XCTestCase {
    private func acts(_ s: String, effects: Bool = false) -> [Request.Act] { Request.parse(s, effects: effects).acts }

    func testSentencesBecomeTheRightEdits() {
        let t = Request.Target.current
        let cases: [(String, [Request.Act])] = [
            ("Fade in and out", [.fade(in: true, out: true, t)]), ("fade in", [.fade(in: true, out: false, t)]), ("Please fade out", [.fade(in: false, out: true, t)]),
            ("Make it cinematic", [.preset("Blockbuster", t)]), ("Slow motion", [.speed(0.5, t)]), ("make it 3 times faster", [.speed(3, t)]), ("Reverse the clip", [.reverse(t)]),
            ("Zoom in slowly", [.zoom(1.25, slow: true, t)]), ("rotate 45 degrees", [.rotate(45, t)]), ("Make it black and white", [.effect("noir", 1, t)]),
            ("add camera shake and make it warmer", [.effect("shake", 1, t), .adjust("temperature", 0.35, t)]),
            ("Shake it on the beat", [.onBeat("shake", t)]), ("cut on the beat", [.beats(cut: true)]),
            ("Remove the background and add an outline", [.background(.remove), .effect("alphaOutline", 1, t)]), ("blur the background", [.background(.blur)]), ("White background", [.background(.color(.white))]),
            ("Mute the music", [.volume(0, .sounds)]), ("volume 40%", [.volume(0.4, t)]), ("Make it vertical", [.reframe(1080, 1920)]), ("Add captions", [.captions]),
            ("make the character walk", [.character(.walk, 1)]), ("make her wave", [.character(.wave, 1)]), ("split here", [.split]), ("opacity 50%", [.opacity(0.5, t)]),
            ("slide in from the left", [.slide(-1, 0, in: true, t)]), ("make everything darker", [.adjust("exposure", -0.35 * 1.5, .all)]), ("go to 2.5 seconds", [.seek(2.5)]),
            ("Add the text “Summer” and make it rise word by word", [.addText("Summer", .rise, .word)]), ("add a title saying \"Fade in\"", [.addText("Fade in", nil, nil)]),
        ]
        for (s, want) in cases { let r = Request.parse(s); XCTAssertEqual(r.acts, want, s); XCTAssertEqual(r.unknown, [], s) }
    }

    func testUnknownWordsAreReportedNotGuessed() {
        XCTAssertEqual(acts("order a pizza"), []); XCTAssertEqual(Request.parse("order a pizza").unknown, ["order a pizza"])
        let r = Request.parse("fade in, then call my mother"); XCTAssertEqual(r.acts.count, 1); XCTAssertEqual(r.unknown.count, 1)
        XCTAssertEqual(acts("make it stronger"), [], "there is no effect to strengthen yet"); XCTAssertEqual(acts("make it stronger", effects: true), [.stronger(1.5)])
    }

    func testEveryEffectIsFoundByItsName() {
        var missed: [String] = []
        for d in EffectLibrary.all { let a = acts("add \(d.title)"); if !a.contains(where: { if case .effect(let id, _, _) = $0 { return EffectLibrary.byID[id]?.title == d.title } else { return false } }) { missed.append("\(d.title) -> \(a)") } }
        // Names that are also everyday commands or short words may mean the command instead.
        XCTAssertLessThan(missed.count, EffectLibrary.all.count / 12, missed.joined(separator: "\n"))
    }

    func testPresetsAreComplete() {
        for p in BuiltInPresets.all { for e in p.effects { let d = EffectLibrary.byID[e.effect]; XCTAssertNotNil(d, p.name); for k in e.values.keys { XCTAssertNotNil(d?.param(k), "\(p.name): \(e.effect) has no \(k)") } } }
    }

    @MainActor func testItEditsTheProjectAndUndoesOnlyItsOwnSteps() async throws {
        var p = Project(name: "a"); let l = Layer(name: "Square", content: .shape(ShapeSpec()), duration: 4); p.edit(p.root) { $0.layers = [l] }
        let store = EditorStore(p, library: nil, folder: FileManager.default.temporaryDirectory), bot = Assistant()
        store.editLayer(l.id, "Mine") { $0.name = "My square" }
        await bot.ask("fade in and add glow", store)
        let e = try XCTUnwrap(bot.entries.last); XCTAssertNil(e.trouble); XCTAssertEqual(e.done.count, 2); XCTAssertEqual(e.steps.count, 2)
        XCTAssertEqual(store.layers[0].effects.count, 1); XCTAssertEqual(store.layers[0].transform.opacity.keys.count, 2); XCTAssertEqual(store.layers[0].transform.opacity.at(0), 0)
        await bot.ask("make it stronger", store); XCTAssertNil(bot.entries.last?.trouble)
        await bot.ask("undo that", store); await bot.ask("undo that", store)
        XCTAssertEqual(store.layers[0].effects.count, 0); XCTAssertEqual(store.layers[0].transform.opacity.keys.count, 0); XCTAssertEqual(store.layers[0].name, "My square", "the person's own edit stays")
        await bot.ask("order a pizza", store); XCTAssertNotNil(bot.entries.last?.trouble); XCTAssertEqual(bot.entries.last?.done, [])
    }
}
