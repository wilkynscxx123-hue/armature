import XCTest
import simd
@testable import Armature

final class ModelTests: XCTestCase {
    func testEasingRunsFromZeroToOne() {
        for p in Ease.presets {
            XCTAssertEqual(p.ease.value(0), 0); XCTAssertEqual(p.ease.value(1), 1)
        }
        XCTAssertEqual(Ease.smooth.value(0.5), 0.5, accuracy: 1e-6)
        XCTAssertGreaterThan(Ease.overshoot.value(0.7), 1)
        XCTAssertLessThan(Ease.anticipate.value(0.2), 0)
    }

    func testKeyframesInterpolateAndHold() {
        var a = Animated(5)
        XCTAssertEqual(a.at(3), 5)
        a.setKey(0, at: 1, ease: .linear); a.setKey(10, at: 3)
        XCTAssertEqual(a.at(0), 0); XCTAssertEqual(a.at(2), 5, accuracy: 1e-9); XCTAssertEqual(a.at(9), 10)
        a.setKey(0, at: 1, hold: true)
        XCTAssertEqual(a.keys.count, 2)
        XCTAssertEqual(a.at(2.99), 0)
        a.removeKey(a.keys[0].id); a.removeKey(a.keys[0].id)
        XCTAssertEqual(a.at(0), 10, "the last keyframe's value stays")
    }

    func testMovingAKeyframeOntoAnotherReplacesIt() {
        var a = Animated(0, keys: [Keyframe(time: 0, value: 1), Keyframe(time: 1, value: 2), Keyframe(time: 2, value: 3)])
        a.update(a.keys[0].id) { $0.time = 1 }
        XCTAssertEqual(a.keys.map(\.value), [1, 3])
    }

    func testSpeedCurveIntegral() {
        XCTAssertEqual(Animated(2).integral(to: 3), 6)
        let ramp = Animated(0, keys: [Keyframe(time: 1, value: 1, ease: .linear), Keyframe(time: 3, value: 3)])
        XCTAssertEqual(ramp.integral(to: 1), 1, accuracy: 1e-6)
        XCTAssertEqual(ramp.integral(to: 3), 5, accuracy: 1e-4)
        XCTAssertEqual(ramp.integral(to: 5), 11, accuracy: 1e-4)
        XCTAssertEqual(ramp.integral(to: 2), 1 + 1.5, accuracy: 1e-4)
    }

    private func comp(_ layers: Layer...) -> Composition {
        var c = Composition(name: "c", width: 1000, height: 1000); c.layers = layers; return c
    }
    private func clip(_ name: String = "a", start: Double = 0, duration: Double = 4) -> Layer {
        Layer(name: name, content: .solid(.white), start: start, duration: duration)
    }

    func testSplitKeepsEveryFrame() throws {
        var l = clip(start: 1)
        l.sourceStart = 2
        l.speed = Animated(1, keys: [Keyframe(time: 0, value: 0.5), Keyframe(time: 4, value: 3)])
        l.transform.x = Animated(0, keys: [Keyframe(time: 0, value: 0, ease: .overshoot), Keyframe(time: 4, value: 100)])
        var c = comp(l)
        let tail = try XCTUnwrap(c.split(l.id, at: 2.7))
        for t in stride(from: 1.0, to: 5.0, by: 0.1) {
            let part = try XCTUnwrap(c.layers.first { $0.isActive(at: t) })
            XCTAssertEqual(part.id, t < 2.7 - 1e-6 ? l.id : tail)
            XCTAssertEqual(part.sourceTime(content: part.contentTime(t)), l.sourceTime(content: l.contentTime(t)), accuracy: 1e-6)
            XCTAssertEqual(part.transform.x.at(part.contentTime(t)), l.transform.x.at(l.contentTime(t)), accuracy: 1e-9)
        }
        XCTAssertNil(c.split(tail, at: 2.7), "a cut on the edge does nothing")
    }

    func testReversePlaysTheSameFramesBackwards() {
        for speed in [Animated(1.5), Animated(1, keys: [Keyframe(time: 0.5, value: 0.5, ease: .easeIn), Keyframe(time: 2, value: 3, ease: .smooth), Keyframe(time: 3.5, value: 1)])] {
            var l = clip(); l.inset = 0.3; l.duration = 3; l.sourceStart = 1; l.speed = speed
            var c = comp(l); c.reverse(l.id)
            for x in stride(from: 0.0, through: 3.0, by: 0.25) {
                XCTAssertEqual(c.layers[0].sourceTime(content: 0.3 + x), l.sourceTime(content: 3.3 - x), accuracy: 1e-6)
            }
        }
    }

    func testFreezeHoldsOneFrame() throws {
        let l = clip(); var c = comp(l)
        let still = try XCTUnwrap(c.freeze(l.id, at: 1.5, length: 2)), f = try XCTUnwrap(c.layer(still))
        XCTAssertEqual(f.start, 1.5); XCTAssertEqual(f.end, 3.5)
        XCTAssertEqual(f.sourceTime(content: f.contentTime(1.6)), 1.5, accuracy: 1e-9)
        XCTAssertEqual(f.sourceTime(content: f.contentTime(3.4)), 1.5, accuracy: 1e-9)
        XCTAssertEqual(c.duration, 6, accuracy: 1e-9)
    }

    func testParentingMovesNothingOnScreenAndRefusesLoops() {
        var a = clip("a"), b = clip("b")
        a.transform.x = Animated(120); a.transform.rotation = Animated(30); a.transform.scaleX = Animated(2); a.transform.scaleY = Animated(2)
        b.transform.x = Animated(-50); b.transform.y = Animated(70); b.transform.rotation = Animated(-15); b.transform.anchorX = Animated(20)
        var c = comp(a, b)
        let before = c.world(b, at: 1).apply(33, 44)
        XCTAssertTrue(c.setParent(b.id, to: a.id, at: 1))
        XCTAssertLessThan(simd_distance(before, c.world(c.layer(b.id)!, at: 1).apply(33, 44)), 1e-6)
        XCTAssertFalse(c.setParent(a.id, to: b.id, at: 1)); XCTAssertFalse(c.setParent(a.id, to: a.id, at: 1))
        c.delete(a.id, at: 1)
        XCTAssertNil(c.layer(b.id)?.parent)
        XCTAssertLessThan(simd_distance(before, c.world(c.layer(b.id)!, at: 1).apply(33, 44)), 1e-6)
    }

    func testAnchorChangeKeepsThePicture() {
        var a = clip(); a.transform.rotation = Animated(40); a.transform.scaleX = Animated(1.5); a.transform.x = Animated(10)
        var c = comp(a)
        let before = c.world(a, at: 0).apply(5, 9)
        c.setAnchor(a.id, x: -80, y: 60, at: 0)
        XCTAssertLessThan(simd_distance(before, c.world(c.layers[0], at: 0).apply(5, 9)), 1e-9)
    }

    func testRippleDeleteAndSnapping() {
        let a = clip("a", start: 0, duration: 2), b = clip("b", start: 2, duration: 3)
        var c = comp(a, b)
        c.markers = [Marker(time: 4)]
        c.delete(a.id, at: 0, ripple: true)
        XCTAssertEqual(c.layers[0].start, 0); XCTAssertEqual(c.markers[0].time, 2)
        let s = Composition.snap([1.93, 5], to: [0, 2, 7], within: 0.1)
        XCTAssertEqual(s?.time, 2); XCTAssertEqual(s?.offset ?? 0, 0.07, accuracy: 1e-9)
        XCTAssertNil(Composition.snap([1.5], to: [0, 2], within: 0.1))
    }

    func testLockedLayersDoNotChange() {
        var a = clip(); a.locked = true
        var c = comp(a); let before = c
        c.split(a.id, at: 2); c.trimEnd(a.id, to: 1); c.trimStart(a.id, to: 1); c.move(a.id, to: 3); c.delete(a.id, at: 0)
        XCTAssertEqual(c, before)
    }

    func testPrecomposeAndNesting() throws {
        var p = Project(name: "p")
        let a = clip("a", start: 1), b = clip("b", start: 2), other = clip("c")
        p.edit(p.root) { $0.layers = [a, b, other] }
        let holder = try XCTUnwrap(p.precompose([a.id, b.id], in: p.root, name: "Pair"))
        let l = try XCTUnwrap(p.rootComp.layer(holder)), inner = try XCTUnwrap(l.compID)
        XCTAssertEqual(l.start, 1); XCTAssertEqual(l.duration, 5)
        XCTAssertEqual(p.comp(inner)?.layers.map(\.start), [0, 1])
        XCTAssertTrue(p.contains(inner, in: p.root)); XCTAssertFalse(p.contains(p.root, in: inner))
    }

    func testNodeGraphRefusesLoopsAndHealsOnRemove() throws {
        let e = EffectLibrary.all[0].instance(), f = EffectLibrary.all[1].instance()
        var g = NodeGraph(stack: [e, f])
        XCTAssertEqual(g.effects.map(\.id), [e.id, f.id])
        let n = g.nodes
        XCTAssertFalse(g.connect(n[2].id, to: n[1].id), "that would be a loop")
        XCTAssertFalse(g.connect(n[3].id, to: n[1].id), "nothing leaves the output")
        g.remove(n[1].id)
        XCTAssertTrue(g.wires.contains { $0.from == n[0].id && $0.to == n[2].id })
        g.remove(n[0].id); g.remove(n[3].id)
        XCTAssertEqual(g.nodes.count, 3, "source and output cannot be removed")
    }

    func testProjectSurvivesSaving() throws {
        var p = Project(name: "Round trip")
        var l = clip(); l.effects = EffectLibrary.all.prefix(4).map { $0.instance() }
        l.graph = NodeGraph(stack: l.effects); l.masks = [Mask(shape: .path, points: [PathPoint(p: Point(x: 1, y: 2))])]
        l.puppet = Puppet(pins: [Pin(at: Point(x: 3, y: 4))]); l.part = PartTag(part: .hair)
        p.edit(p.root) { $0.layers = [l, Layer(name: "t", content: .text(TextSpec())), Layer(name: "s", content: .shape(ShapeSpec()))] }
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)).comps, p.comps)
    }

    func testEveryPropertyCanBeReadAndSet() throws {
        var l = Layer(name: "t", content: .text(TextSpec()))
        let e = try XCTUnwrap(EffectLibrary.byID["ripple"]).instance(), m = Mask(shape: .ellipse), pin = Pin(at: Point(x: 0, y: 0))
        l.effects = [e]; l.masks = [m]; l.puppet = Puppet(pins: [pin])
        let props = Prop.transform + [.volume, .pan, .speed, .textProgress, .effect(e.id, "amount"), .mask(m.id, .feather), .pin(pin.id, .rotation)]
        for p in props {
            var v = try XCTUnwrap(l[p]); v.setKey(7, at: 1); l[p] = v
            XCTAssertEqual(l[p]?.at(1), 7)
        }
        XCTAssertEqual(Set(l.animatedProps), Set(props))
    }

    func testEffectLibraryIsWellFormed() {
        XCTAssertEqual(Set(EffectLibrary.all.map(\.id)).count, EffectLibrary.all.count)
        XCTAssertEqual(Set(EffectLibrary.all.map(\.title)).count, EffectLibrary.all.count)
        for d in EffectLibrary.all {
            XCTAssertFalse(d.params.isEmpty, d.id)
            XCTAssertEqual(Set(d.params.map(\.key)).count, d.params.count, d.id)
            for p in d.params { XCTAssertTrue(p.range.contains(p.initial), "\(d.id) \(p.key)") }
        }
        for c in EffectCategory.allCases { XCTAssertFalse(EffectLibrary.inCategory(c).isEmpty, c.rawValue) }
        print("MEASURE effects: \(EffectLibrary.all.count)")
    }
}
