import XCTest
@testable import Armature

@MainActor
final class AppTests: XCTestCase {
    private func library() -> Library { Library(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) }

    func testSaveLoadDuplicateDelete() throws {
        let l = library(); var p = Project(name: "One")
        try l.create(p); p.name = "Two"; try l.save(p)
        XCTAssertEqual(try l.load(p.id).name, "Two")
        l.duplicate(p.id); XCTAssertEqual(l.entries.count, 2)
        l.delete(p.id); XCTAssertEqual(l.entries.map(\.name), ["Two copy"])
        XCTAssertNil(l.problem)
    }

    func testDamagedProjectFallsBackToTheLastGoodSave() throws {
        let l = library(); var p = Project(name: "Good")
        try l.create(p); p.name = "Better"; try l.save(p)
        try Data("{broken".utf8).write(to: l.folder(p.id).appendingPathComponent("project.json"))
        XCTAssertEqual(try l.load(p.id).name, "Good")
        p.name = "Best"; try l.save(p)
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: Data(contentsOf: l.folder(p.id).appendingPathComponent("previous.json"))).name, "Good", "a broken file never replaces the good copy")
    }

    func testTidyKeepsEverythingEitherSaveStillUses() throws {
        let l = library(); var p = Project(name: "Files"); p.media = [MediaRef(name: "a", file: "kept.png", kind: .image)]
        try l.create(p); p.media.append(MediaRef(name: "b", file: "new.mov", kind: .video)); p.media.removeFirst(); try l.save(p)
        for n in ["kept.png", "new.mov", "orphan.mov"] { try Data([1]).write(to: l.media(p.id).appendingPathComponent(n)) }
        l.tidy(p.id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: l.media(p.id).path).sorted(), ["kept.png", "new.mov"], "the older save still needs kept.png")
    }

    func testHostileFilesAreRepairedOrRefused() throws {
        XCTAssertEqual("../../etc/x".fileName, "-..-etc-x"); XCTAssertEqual("...".fileName, "Armature"); XCTAssertEqual(String(repeating: "a", count: 999).fileName.count, 60)
        for bad in ["", "../a.png", "a/b", ".hidden"] { XCTAssertFalse(bad.isPlainFile, bad) }
        // Out of order, twice at one moment, far too large.
        let raw = #"{"base":1e300,"keys":[{"id":"\#(UUID())","time":5,"value":-1e300,"ease":{"x1":9,"y1":0,"x2":0,"y2":1},"hold":false},{"id":"\#(UUID())","time":1,"value":2,"ease":{"x1":0,"y1":0,"x2":1,"y2":1},"hold":false},{"id":"\#(UUID())","time":5,"value":3,"ease":{"x1":0,"y1":0,"x2":1,"y2":1},"hold":false}]}"#
        let a = try JSONDecoder().decode(Animated.self, from: Data(raw.utf8))
        XCTAssertEqual(a.base, 1e6); XCTAssertEqual(a.keys.map(\.time), [1, 5]); XCTAssertTrue(a.at(3).isFinite); XCTAssertTrue(a.integral(to: 9).isFinite)
        var e = EffectLibrary.all[0].instance(); let k = try XCTUnwrap(EffectLibrary.all[0].params.first); e.values[k.key] = Animated(1e6); e.values["nonsense"] = Animated(1)
        let shared = UserPreset(name: "x", effects: [e, EffectInstance(effect: "unknown")], length: 1e300), got = try UserPreset.read(JSONEncoder().encode(shared))
        XCTAssertEqual(got.effects.count, 1); XCTAssertEqual(got.effects[0].values[k.key]?.base, k.range.upperBound); XCTAssertNil(got.effects[0].values["nonsense"]); XCTAssertEqual(got.length, 36000)
        XCTAssertThrowsError(try UserPreset.read(Data(count: 5 << 20)))
        XCTAssertThrowsError(try Captions.parse("1\n00:nan:01 --> 00:inf:02\nHi"))
        var p = Project(name: "p"); p.fps = 0; p.root = UUID(); p.media = [MediaRef(name: "a", file: "../../secret", kind: .image), MediaRef(name: "b", file: "ok.png", kind: .image)]
        p.comps[0].layers = [Layer(name: "l", content: .shape({ var s = ShapeSpec(); s.sides = 1 << 40; return s }()), duration: 1e300)]
        try p.check(); XCTAssertEqual(p.fps, 1); XCTAssertEqual(p.media.map(\.file), ["ok.png"]); XCTAssertEqual(p.root, p.comps[0].id); XCTAssertEqual(p.rootComp.layers[0].duration, 360000)
        p.comps = []; XCTAssertThrowsError(try p.check())
    }

    func testUndoRedoGesturesAndHistory() {
        let s = EditorStore(Project(name: "t"), library: nil, folder: FileManager.default.temporaryDirectory)
        let l = Layer(name: "a", content: .solid(.white))
        s.add(l)
        for x in 1...20 { s.set(.x, Double(x), on: l.id) }
        s.finishGesture()
        XCTAssertEqual(s.past.count, 2, "a whole drag is one step")
        s.undo(); XCTAssertEqual(s.comp.layers[0].transform.x.base, 0)
        s.redo(); XCTAssertEqual(s.comp.layers[0].transform.x.base, 20)
        s.time = 1; s.toggleKey(.x, on: l.id); s.time = 2; s.set(.x, 50, on: l.id); s.finishGesture()
        XCTAssertEqual(s.comp.layers[0].transform.x.keys.map(\.value), [20, 50])
        s.toggleKey(.x, on: l.id); XCTAssertEqual(s.comp.layers[0].transform.x.keys.count, 1)
        s.rewind(before: s.past[0].id); XCTAssertTrue(s.comp.layers.isEmpty)
        XCTAssertFalse(s.perform("nothing") { _ in }); XCTAssertEqual(s.past.count, 0)
    }

    func testEffectsLandInStackOrGraph() throws {
        let s = EditorStore(Project(name: "t"), library: nil, folder: FileManager.default.temporaryDirectory)
        let l = Layer(name: "a", content: .solid(.white)); s.add(l)
        s.addEffect(EffectLibrary.all[0]); XCTAssertEqual(s.selected?.effects.count, 1)
        s.editLayer(l.id, "graph") { $0.graph = NodeGraph(stack: $0.effects) }
        s.addEffect(EffectLibrary.all[1])
        let g = try XCTUnwrap(s.selected?.graph), out = try XCTUnwrap(g.nodes.first { $0.kind == .output })
        XCTAssertEqual(g.effects.count, 2)
        XCTAssertEqual(g.wires.first { $0.to == out.id }?.from, g.nodes.last?.id)
        s.selection = []; s.addEffect(EffectLibrary.all[0]); XCTAssertEqual(s.failures, 1)
    }

    func testWorkspacesNeverTouchTheProject() {
        let store = UserDefaults(suiteName: UUID().uuidString)!, settings = Settings(store: store)
        let s = EditorStore(Project(name: "t"), library: nil, folder: FileManager.default.temporaryDirectory)
        s.add(Layer(name: "a", content: .solid(.white))); s.time = 1.5
        let before = s.project
        for w in Workspace.presets { settings.workspace = w.id; XCTAssertEqual(settings.current.id, w.id); XCTAssertEqual(s.project, before); XCTAssertEqual(s.time, 1.5) }
        XCTAssertEqual(Set(Workspace.presets.map(\.wide)).count, Workspace.presets.count, "every preset is a different arrangement")
        XCTAssertEqual(Set(Workspace.presets.map(\.narrow)).count, Workspace.presets.count)
        for w in Workspace.presets { for d in [w.wide, w.narrow] {
            XCTAssertTrue(d.panels.contains(.preview) && d.panels.contains(.timeline), w.name)
            XCTAssertEqual(Set(d.panels).count, d.panels.count, w.name)
        } }
    }

    func testSettingsSurviveARestart() {
        let store = UserDefaults(suiteName: UUID().uuidString)!, a = Settings(store: store)
        XCTAssertEqual(a.theme, .system); XCTAssertEqual(a.current.id, Workspace.standard.id)
        var w = Workspace.presets[3].copy(named: "Mine"); w.wide = w.wide.moving(.effects, to: .preview, .left)
        a.theme = .light; a.advanced = true; a.customWorkspaces = [w]; a.workspace = w.id; a.soundOn = false; a.favourites = ["glow"]; a.used("wave"); a.used("glow"); a.used("wave")
        let b = Settings(store: store)
        XCTAssertEqual(b.theme, .light); XCTAssertTrue(b.advanced); XCTAssertEqual(b.current, w); XCTAssertFalse(b.soundOn)
        XCTAssertEqual(b.favourites, ["glow"]); XCTAssertEqual(b.recent, ["wave", "glow"])
    }

    func testDockEditing() {
        let d = Workspace.standard.wide
        for p in d.panels { for q in d.panels { for e in Dock.Edge.allCases {
            let m = d.moving(p, to: q, e)
            XCTAssertEqual(Set(m.panels), Set(d.panels), "\(p) to \(q) \(e)"); XCTAssertEqual(m.panels.count, d.panels.count)
        } } }
        XCTAssertFalse(d.removing(.media)!.panels.contains(.media)); XCTAssertTrue(d.adding(.nodes).panels.contains(.nodes))
        XCTAssertNil(Dock.one(.preview).removing(.preview))
        guard case .split(_, let share, _, _) = d.resizing([], to: 0.99) else { return XCTFail() }
        XCTAssertEqual(share, 0.88)
    }

    func testUISoundsAreShortQuietAndDifferent() {
        var seen: [[Float]] = []
        for s in UISound.allCases {
            let x = Sounds.samples(s)
            XCTAssertLessThanOrEqual(Double(x.count) / 44100, 1, s.rawValue)
            XCTAssertTrue((0.05...0.71).contains(x.map(abs).max()!), s.rawValue)
            XCTAssertLessThan(abs(x.last!), 0.01, "\(s.rawValue) must not end in a click")
            XCTAssertFalse(seen.contains(x)); seen.append(x)
        }
    }
}
