import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Turns a sentence into edits. Every step uses the same functions as the buttons, so the result can be seen, changed and undone like any other edit.
///
/// Plain rules come first: they are quick, work on every device and can be tested. When they do not understand a sentence and the device has
/// Apple's own language model, that model rephrases the sentence into words the rules know. It never edits anything itself.
@MainActor
final class Assistant: ObservableObject {
    struct Entry: Identifiable { let id = UUID(); var asked: String; var done: [String]; var trouble: String?; var steps: Set<UUID>; var undone = false }
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var thinking = false
    private var lastEffect: (layer: UUID, effect: UUID)?

    static let examples = ["Make it look cinematic", "Fade in and out", "Slow motion", "Shake it on the beat", "Remove the background and add an outline", "Add the text “Summer” and make it rise word by word", "Zoom in slowly", "Make it vertical"]

    func ask(_ text: String, _ store: EditorStore) async {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !thinking else { return }
        thinking = true; defer { thinking = false }
        store.finishGesture()
        if Self.isUndo(text) {
            if let i = entries.lastIndex(where: { !$0.undone && !$0.steps.isEmpty }) { undo(entries[i].id, store); return }
            store.undo(); entries.append(Entry(asked: text, done: ["Undid the last change"], steps: [])); return
        }
        var plan = Request.parse(text, effects: lastEffect != nil)
        if plan.unknown.count > 0 || plan.acts.isEmpty, let said = await Self.rephrase(text) { let better = Request.parse(said, effects: lastEffect != nil); if better.unknown.count < max(1, plan.unknown.count) || plan.acts.isEmpty { plan = better } }
        let before = Set(store.past.map(\.id)); var done: [String] = [], trouble: String?
        for a in plan.acts {
            store.problem = nil
            if let s = await perform(a, store) { done.append(s) } else { trouble = store.problem?.text ?? "That did not change anything."; break }
        }
        store.problem = nil
        if trouble == nil, !plan.unknown.isEmpty { trouble = "I did not understand “\(plan.unknown.joined(separator: "”, “"))”." }
        entries.append(Entry(asked: text, done: done, trouble: trouble, steps: Set(store.past.map(\.id)).subtracting(before)))
        Sounds.shared.play(done.isEmpty ? .error : .assistantDone)
    }

    func undo(_ id: UUID, _ store: EditorStore) {
        guard let i = entries.firstIndex(where: { $0.id == id }), let first = store.past.first(where: { entries[i].steps.contains($0.id) }) else { return }
        store.rewind(before: first.id); entries[i].undone = true; Sounds.shared.play(.menuClose)
    }

    static func isUndo(_ s: String) -> Bool { ["undo", "undo that", "undo it", "take that back", "go back", "revert", "revert that"].contains(s.lowercased().trimmingCharacters(in: .punctuationCharacters)) }

    // MARK: Doing

    private func targets(_ t: Request.Target, _ store: EditorStore, visual: Bool = true) -> [Layer] {
        func isSound(_ l: Layer) -> Bool { l.mediaID.flatMap { store.project.mediaRef($0) }?.kind == .audio }
        let all = store.layers.filter { l in !l.locked && (!visual || !isSound(l)) && l.content != .null }
        func text(_ l: Layer) -> Bool { if case .text = l.content { return true } else { return false } }
        switch t {
        case .all: return all
        case .texts: return all.filter(text)
        case .sounds: return store.layers.filter { isSound($0) || $0.mediaID.flatMap { store.project.mediaRef($0) }?.hasAudio == true }
        case .named(let n): return store.layers.filter { $0.name.lowercased() == n.lowercased() }.prefix(1).map { $0 }
        case .current:
            let chosen = store.layers.filter { store.selection.contains($0.id) && !$0.locked }
            if !chosen.isEmpty { return chosen }
            return (all.first { $0.isActive(at: store.time) } ?? all.first).map { [$0] } ?? []
        }
    }

    /// Returns what was done in words, or nil when nothing happened.
    private func perform(_ a: Request.Act, _ store: EditorStore) async -> String? {
        let who = EditorStore.Author.assistant
        func each(_ t: Request.Target, _ title: String, sound: UISound? = .effect, _ f: (inout Layer) -> Void) -> String? {
            let ids = Set(targets(t, store).map(\.id))
            guard !ids.isEmpty else { store.fail("There is no layer to change. Add a video, picture or text first."); return nil }
            guard store.edit(title, by: who, sound: sound, { c in for i in c.layers.indices where ids.contains(c.layers[i].id) { f(&c.layers[i]) } }) else { return nil }
            return title + (ids.count == 1 ? " on \(store.comp.layer(ids.first!)?.name ?? "the layer")" : " on \(ids.count) layers")
        }
        switch a {
        case .effect(let id, let strength, let t):
            guard let d = EffectLibrary.byID[id] else { return nil }
            var made: (UUID, UUID)?
            let r = each(t, "Add \(d.title)") { l in
                var e = d.instance()
                if strength != 1 { Self.scale(&e, d, strength) }
                if d.category == .reveal { e.values["progress"] = Animated(1, keys: [Keyframe(time: l.inset, value: 0), Keyframe(time: l.inset + min(0.7, l.duration * 0.6), value: 1)]) }
                if l.graph != nil { l.graph!.append(e) } else { l.effects.append(e) }
                made = (l.id, e.id)
            }
            if let made { lastEffect = made }
            return r
        case .preset(let name, let t):
            guard let p = (BuiltInPresets.all + PresetStore.shared.all).first(where: { $0.name.lowercased() == name.lowercased() }) else { return nil }
            var made: (UUID, UUID)?
            let r = each(t, "Apply \(p.name)") { PresetStore.apply(p, to: &$0); if let e = $0.effects.last { made = ($0.id, e.id) } }
            if let made { lastEffect = made }
            return r
        case .stronger(let k):
            guard let last = lastEffect, let l = store.comp.layer(last.layer), let e = (l.graph?.effects ?? l.effects).first(where: { $0.id == last.effect }), let d = EffectLibrary.byID[e.effect] else { store.fail("Tell me which effect to change first."); return nil }
            let ok = store.editLayer(l.id, k > 1 ? "Stronger \(d.title)" : "Softer \(d.title)", by: who, sound: .effect) { l in
                if let i = l.effects.firstIndex(where: { $0.id == e.id }) { Self.scale(&l.effects[i], d, k) }
                l.graph?.setEffect(e.id) { Self.scale(&$0, d, k) }
            }
            return ok ? (k > 1 ? "Made \(d.title) stronger" : "Made \(d.title) softer") : nil
        case .clearEffects(let t): return each(t, "Remove effects", sound: .menuClose) { $0.effects = []; $0.graph = nil }
        case .adjust(let key, let by, let t):
            return each(t, by > 0 ? "Raise \(key)" : "Lower \(key)") { l in
                let d = EffectLibrary.byID["primary"]!
                if !l.effects.contains(where: { $0.effect == "primary" }) { l.effects.insert(d.instance(Dictionary(uniqueKeysWithValues: d.params.map { ($0.key, 0.0) })), at: 0) }
                let i = l.effects.firstIndex { $0.effect == "primary" }!, r = d.param(key)!.range
                var v = l.effects[i].values[key] ?? Animated(0); v.map { min(r.upperBound, max(r.lowerBound, $0 + by)) }; l.effects[i].values[key] = v
            }
        case .fade(let inn, let out, let t):
            return each(t, inn && out ? "Fade in and out" : inn ? "Fade in" : "Fade out", sound: .keyframe) { l in
                let a = l.inset, b = a + l.duration, d = min(0.6, l.duration / 3), v = l.transform.opacity.at(a + l.duration / 2)
                if inn { l.transform.opacity.setKey(0, at: a); l.transform.opacity.setKey(v, at: a + d) }
                if out { l.transform.opacity.setKey(v, at: b - d); l.transform.opacity.setKey(0, at: b) }
            }
        case .zoom(let to, let slow, let t):
            return each(t, to > 1 ? "Zoom in" : "Zoom out", sound: .keyframe) { l in
                let a = l.inset, d = slow ? l.duration : min(0.5, l.duration), at = slow ? a : min(max(a, l.contentTime(store.time)), a + l.duration - d)
                for p in [Prop.scaleX, .scaleY] { let v = l[p]!.at(at); l[p] = to > 1 ? Animated(v, keys: [.init(time: at, value: v), .init(time: at + d, value: v * to)]) : Animated(v, keys: [.init(time: at, value: v / to), .init(time: at + d, value: v)]) }
            }
        case .slide(let dx, let dy, let inn, let t):
            let c = store.comp
            return each(t, inn ? "Slide in" : "Slide out", sound: .keyframe) { l in
                let s = Renderer.size(of: l, in: store.project, comp: c), a = l.inset, b = a + l.duration, d = min(0.6, l.duration / 2)
                func go(_ p: Prop, _ far: Double) { var v = l[p]!; let rest = v.at(inn ? a + d : b - d); v = Animated(rest, keys: inn ? [.init(time: a, value: rest + far, ease: .easeOut), .init(time: a + d, value: rest)] : [.init(time: b - d, value: rest, ease: .easeIn), .init(time: b, value: rest + far)]); l[p] = v }
                if dx != 0 { go(.x, dx * (c.width + s.width * abs(l.transform.scaleX.at(a))) / 2) }
                if dy != 0 { go(.y, dy * (c.height + s.height * abs(l.transform.scaleY.at(a))) / 2) }
            }
        case .spin(let turns, let t): return each(t, "Spin", sound: .keyframe) { l in let v = l.transform.rotation.at(l.inset); l.transform.rotation = Animated(v, keys: [.init(time: l.inset, value: v, ease: .linear), .init(time: l.inset + l.duration, value: v + 360 * turns)]) }
        case .rotate(let deg, let t): return each(t, "Rotate \(Int(deg))°") { l in l.transform.rotation.offset(by: deg) }
        case .scale(let k, let t): return each(t, k > 1 ? "Make larger" : "Make smaller") { l in l.transform.scaleX.multiply(by: k); l.transform.scaleY.multiply(by: k) }
        case .move(let x, let y, let t): let c = store.comp; return each(t, "Move") { l in l.transform.x.offset(by: x * c.width); l.transform.y.offset(by: y * c.height) }
        case .centre(let t): return each(t, "Centre") { l in l.transform.x = Animated(0); l.transform.y = Animated(0) }
        case .opacity(let v, let t): return each(t, "Opacity \(Int(v * 100))%") { l in l.transform.opacity = Animated(v) }
        case .speed(let k, let t): return each(t, k < 1 ? "Slow motion" : "Speed up") { l in
                l.speed.multiply(by: k); if k < 1, l.frameMode == .nearest { l.frameMode = .blend }
                // The clip still shows the same stretch of its source, for longer or shorter.
                if l.mediaID != nil { l.inset /= k; l.duration /= k; for p in Prop.transform + [.volume, .pan] { l[p]?.stretch(1 / k) } }
            }
        case .speedRamp(let name, let t): return SpeedPreset.all.first { $0.name.lowercased() == name }.flatMap { p in each(t, "\(p.name) speed") { $0.speed = p.curve(inset: $0.inset, duration: $0.duration) } }
        case .reverse(let t): let ids = targets(t, store).map(\.id); return store.edit("Reverse", by: who, sound: .effect) { c in for i in ids { c.reverse(i) } } ? "Reversed" : nil
        case .freeze: guard let l = targets(.current, store).first else { store.fail("There is no clip to freeze."); return nil }; var ok = false; store.edit("Freeze frame", by: who) { ok = $0.freeze(l.id, at: store.time, length: 1) != nil }; if !ok { store.fail("Move the playhead over the middle of the clip to freeze it.") }; return ok ? "Froze the frame at the playhead for one second" : nil
        case .split: let ids = targets(.current, store, visual: false).map(\.id); let ok = store.edit("Split", by: who, sound: .tap) { c in for i in ids { _ = c.split(i, at: store.time) } }; if !ok { store.fail("Move the playhead over the middle of a clip to split it.") }; return ok ? "Split at the playhead" : nil
        case .delete(let t): let l = targets(t, store, visual: false); return !l.isEmpty && store.edit("Delete", by: who, sound: .menuClose, { c in for x in l { c.delete(x.id, at: store.time) } }) ? "Deleted \(l.count == 1 ? l[0].name : "\(l.count) layers")" : nil
        case .duplicate(let t): let l = targets(t, store); return store.edit("Duplicate", by: who, sound: .addLayer) { c in for x in l { _ = c.duplicate(x.id) } } ? "Duplicated" : nil
        case .addText(let s, let move, let unit):
            var x = TextSpec(); x.text = s; if let move { x.move = move; x.unit = unit ?? .character }
            x.size = min(store.comp.width, store.comp.height) * 0.11; x.text = Captions.wrap(s, spec: x, width: store.comp.width)
            store.add(Layer(name: s, content: .text(x), start: store.time, duration: 4), title: "Add text", by: who); return "Added the text “\(s)”"
        case .animateText(let move, let unit):
            return each(.texts, "Animate text", sound: .keyframe) { l in if case .text(var x) = l.content { x.move = move; if let unit { x.unit = unit }; l.content = .text(x) } }
        case .background(let how):
            guard let l = targets(.current, store).first(where: { $0.mediaID != nil }) else { store.fail("Select a picture or video first."); return nil }
            if l.cutout == nil { guard await AITools.cutOut(l, store, by: who) else { return nil } }
            guard how != .remove, let cut = store.comp.layer(l.id) else { return "Removed the background of \(l.name)" }
            store.edit(how == .blur ? "Blur background" : "New background", by: who) { c in
                guard let i = c.index(l.id) else { return }
                var under = cut; under.id = UUID(); under.name = l.name + " background"; under.cutout = nil; under.muted = true; under.effects = []; under.graph = nil
                if case .color(let v) = how { under.content = .solid(v); under.transform = Transform(); under.masks = []; under.speed = Animated(1) } else { under.effects = [EffectLibrary.byID["bokehBlur"]!.instance()] }
                c.layers.insert(under, at: i + 1)
            }
            return how == .blur ? "Blurred the background behind \(l.name)" : "Put a new background behind \(l.name)"
        case .enhance: guard let l = targets(.current, store).first else { store.fail("Select a picture or video first."); return nil }; return AITools.enhance(l, store, by: who) ? "Balanced brightness, contrast and tint of \(l.name)" : nil
        case .upscale: guard let l = targets(.current, store).first else { store.fail("Select a picture first."); return nil }; return await AITools.upscale(l, store, by: who) ? "Made \(l.name) larger with the upscaling model" : nil
        case .beats(let cut):
            if !store.comp.markers.contains(where: \.isBeat) {
                let sounds = targets(.sounds, store, visual: false)
                guard let l = sounds.first(where: { store.project.mediaRef($0.mediaID!)?.kind == .audio }) ?? sounds.first else { store.fail("Add music first."); return nil }
                guard await AITools.findBeats(l, store, by: who) else { return nil }
            }
            guard cut else { return "Marked the beats on the timeline" }
            return AITools.cutOnBeats(store, by: who) ? "Cut the clips on every second beat" : nil
        case .onBeat(let id, let t):
            if !store.comp.markers.contains(where: \.isBeat) { guard await perform(.beats(cut: false), store) != nil else { return nil } }
            let beats = store.comp.markers.filter(\.isBeat).map(\.time).sorted(), d = EffectLibrary.byID[id]!, key = d.param("amount") != nil ? "amount" : d.params[0].key
            return each(t, "\(d.title) on the beat") { l in
                var e = d.instance(), full = d.param(key)!.initial; if full == 0 { full = d.param(key)!.range.upperBound * 0.4 }
                var keys: [Keyframe] = [], last = -1.0
                for b in beats where l.isActive(at: b) { let c = l.contentTime(b); if c - last > 0.05 { if last >= 0 || c > l.inset + 0.06 { keys.append(.init(time: max(last + 0.01, c - 0.04), value: 0)) }; keys.append(.init(time: c, value: full, ease: .easeOut)); last = min(c + 0.22, (beats.first { $0 > b + 0.01 }.map { l.contentTime($0) - 0.06 } ?? c + 0.22)); keys.append(.init(time: last, value: 0)) } }
                e.values[key] = Animated(0, keys: keys); l.effects.append(e)
            }
        case .volume(let v, let t):
            let ids = Set(targets(t == .current && store.selection.isEmpty ? .sounds : t, store, visual: false).map(\.id))
            return !ids.isEmpty && store.edit(v == 0 ? "Mute" : "Volume \(Int(v * 100))%", by: who) { c in for i in c.layers.indices where ids.contains(c.layers[i].id) { if v == 0 { c.layers[i].muted = true } else { c.layers[i].muted = false; c.layers[i].volume = Animated(v) } } } ? (v == 0 ? "Muted the sound" : "Set the volume to \(Int(v * 100))%") : nil
        case .cleanSound:
            let ids = Set(targets(.sounds, store, visual: false).map(\.id))
            guard !ids.isEmpty else { store.fail("There is no sound to clean."); return nil }
            return store.edit("Clean up sound", by: who) { c in for i in c.layers.indices where ids.contains(c.layers[i].id) { c.layers[i].audio.denoise = 0.7; c.layers[i].audio.voice = 0.5 } } ? "Reduced noise and lifted the voice" : nil
        case .duck:
            guard let l = store.selected else { store.fail("Select the clip with the voice first."); return nil }
            return await AITools.duck(l, store, by: who) ? "Lowered the other sounds while \(l.name) speaks" : nil
        case .captions:
            guard let l = targets(.sounds, store, visual: false).first else { store.fail("There is no speech to caption."); return nil }
            guard let lines = await AITools.listen(l, store, language: .current) else { return nil }
            return store.edit("Add captions", by: who, sound: .success) { c in c.layers.insert(contentsOf: Captions.layers(lines, style: .clean, comp: c), at: 0) } ? "Added \(lines.count) captions" : nil
        case .reframe(let w, let h): return await AITools.reframe(store, width: w, height: h, by: who) ? "Reframed to \(Int(w)) by \(Int(h)) around the subject" : nil
        case .character(let m, let k):
            var only: Set<UUID>?
            if let l = store.selected, l.part != nil { only = store.figure(of: l.id) }
            var ok = false
            store.edit(m.title, by: who, sound: .effect) { ok = m.apply(to: &$0, strength: k, speed: 1, only: only) }
            if !ok { store.fail("There is no separated character with the parts for this. Separate one in the Character panel first.") }
            return ok ? "Added \(m.title.lowercased()) to the character" : nil
        case .seek(let t): store.seek(t); return "Moved the playhead to \(clock(t, fps: store.project.fps))"
        case .rename(let n): guard let l = targets(.current, store, visual: false).first else { store.fail("Select a layer first."); return nil }; return store.editLayer(l.id, "Rename layer", by: who) { $0.name = n } ? "Renamed it to \(n)" : nil
        }
    }

    /// More or less of an effect: moves the settings that carry its strength away from or towards nothing.
    private static func scale(_ e: inout EffectInstance, _ d: EffectDef, _ k: Double) {
        let names = ["amount", "strength", "radius", "size", "mix", "angle", "intensity"]
        let keys = d.params.filter { p in names.contains(p.key) && p.kind != .toggle }.map(\.key)
        for key in keys.isEmpty ? d.params.prefix(1).map(\.key) : keys { let r = d.param(key)!.range; var v = e.values[key] ?? Animated(d.param(key)!.initial); v.map { min(r.upperBound, max(r.lowerBound, $0 * k)) }; e.values[key] = v }
    }

    // MARK: Apple's language model

    static var modelReady: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) { return SystemLanguageModel.default.isAvailable }
        #endif
        return false
    }
    private static func rephrase(_ s: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *), SystemLanguageModel.default.isAvailable {
            let session = LanguageModelSession(instructions: "You translate video editing wishes into short commands separated by semicolons. Use only commands of these forms: \(Request.vocabulary). Answer with the commands only. If nothing fits, answer NONE.")
            guard let r = try? await session.respond(to: s) else { return nil }
            return r.content.contains("NONE") ? nil : r.content
        }
        #endif
        return nil
    }
}

extension NodeGraph {
    /// Adds an effect just before the result, like the end of a stack.
    mutating func append(_ e: EffectInstance) {
        guard let out = nodes.first(where: { $0.kind == .output }) else { return }
        let n = Node(kind: .effect(e), x: out.x, y: out.y + 90), feed = wires.first { $0.to == out.id }?.from
        nodes.append(n)
        if let feed { connect(feed, to: n.id) }
        connect(n.id, to: out.id)
    }
}

extension Animated {
    /// Spreads keyframes over a longer or shorter time.
    mutating func stretch(_ k: Double) { self = Animated(base, keys: keys.map { var q = $0; q.time *= k; return q }) }
}

/// The words the assistant knows.
struct Request {
    enum Target: Equatable { case current, all, texts, sounds, named(String) }
    enum Backdrop: Equatable { case remove, blur, color(RGBA) }
    enum Act: Equatable {
        case effect(String, Double, Target), preset(String, Target), stronger(Double), clearEffects(Target), adjust(String, Double, Target)
        case fade(in: Bool, out: Bool, Target), zoom(Double, slow: Bool, Target), slide(Double, Double, in: Bool, Target), spin(Double, Target), rotate(Double, Target), scale(Double, Target), move(Double, Double, Target), centre(Target), opacity(Double, Target)
        case speed(Double, Target), speedRamp(String, Target), reverse(Target), freeze, split, delete(Target), duplicate(Target)
        case addText(String, TextSpec.Move?, TextSpec.Unit?), animateText(TextSpec.Move, TextSpec.Unit?), background(Backdrop), enhance, upscale, beats(cut: Bool), onBeat(String, Target)
        case volume(Double, Target), cleanSound, duck, captions, reframe(Double, Double), character(CharacterMove, Double), seek(Double), rename(String)
    }
    var acts: [Act] = [], unknown: [String] = []

    static let vocabulary = "add <effect name>, lower the music under my voice, make it cinematic, fade in, fade out, zoom in slowly, zoom out, slide in from the left, spin, rotate 45 degrees, make it bigger, make it smaller, move left, opacity 50%, slow motion, speed up, reverse, freeze, split, delete, duplicate, brighter, darker, warmer, cooler, more contrast, more saturation, black and white, add the text \"words\", make the text rise word by word, remove the background, blur the background, enhance, upscale, find the beats, cut on the beat, shake on the beat, mute, volume 50%, clean up the sound, add captions, make it vertical, make it square, make it landscape, make the character walk, wave, blink, breathe, dance, stronger, softer"

    private static let colors: [String: RGBA] = ["white": .white, "black": .black, "red": RGBA(r: 0.85, g: 0.15, b: 0.12), "blue": RGBA(r: 0.12, g: 0.35, b: 0.8), "green": RGBA(r: 0.1, g: 0.6, b: 0.25), "yellow": RGBA(r: 0.96, g: 0.8, b: 0.15), "orange": RGBA(r: 0.95, g: 0.5, b: 0.1), "pink": RGBA(r: 0.95, g: 0.5, b: 0.65), "purple": RGBA(r: 0.45, g: 0.2, b: 0.65), "grey": RGBA(r: 0.5, g: 0.5, b: 0.5), "gray": RGBA(r: 0.5, g: 0.5, b: 0.5)]
    /// Everyday words for looks and effects. Longer phrases are tried first.
    private static let looks: [(String, Act)] = [
        ("black and white", .effect("noir", 1, .current)), ("old movie", .effect("oldFilm", 1, .current)), ("old film", .effect("oldFilm", 1, .current)), ("home video", .preset("Home video", .current)), ("silver screen", .preset("Silver screen", .current)),
        ("cinematic", .preset("Blockbuster", .current)), ("movie look", .preset("Blockbuster", .current)), ("film look", .preset("Blockbuster", .current)), ("retro", .preset("Home video", .current)), ("nineties", .preset("Home video", .current)), ("90s", .preset("Home video", .current)), ("vintage", .effect("fadedFilm", 1, .current)), ("nostalgic", .preset("Sunday morning", .current)),
        ("dreamy", .effect("dream", 1, .current)), ("cyberpunk", .preset("Night city", .current)), ("night city", .preset("Night city", .current)), ("rgb", .effect("rgbSplit", 1, .current)), ("glitch", .effect("glitchBlocks", 1, .current)), ("outline", .effect("alphaOutline", 1, .current)), ("shadow", .effect("dropShadow", 1, .current)), ("cartoon", .effect("toon", 1, .current)), ("comic", .effect("comic", 1, .current)), ("sketch", .effect("pencil", 1, .current)), ("drawing", .effect("pencil", 1, .current)), ("painting", .effect("oilPaint", 1, .current)), ("pixel", .effect("pixellate", 1, .current)), ("neon", .effect("neon", 1, .current)), ("sun rays", .effect("godRays", 1, .current)), ("light rays", .effect("godRays", 1, .current)), ("grain", .effect("filmGrain", 1, .current)), ("black bars", .effect("letterbox", 1, .current)), ("trails", .effect("lightTrails", 1, .current)), ("mirror", .effect("mirrorHalf", 1, .current)), ("shake", .effect("shake", 1, .current)), ("blur", .effect("gaussian", 1, .current)), ("glow", .effect("glow", 1, .current)), ("sharp", .effect("sharpen", 1, .current)), ("round corners", .effect("roundCorners", 1, .current)), ("bounce", .effect("bounceY", 1, .current)), ("sepia", .effect("sepia", 1, .current)), ("snow", .effect("snow", 1, .current)), ("rain", .effect("rain", 1, .current)), ("fire", .effect("embers", 1, .current)), ("sparks", .effect("embers", 1, .current)), ("stars", .effect("starfield", 1, .current)), ("pulse", .effect("pulseZoom", 1, .current)), ("flash", .effect("strobe", 1, .current)),
    ]

    static func parse(_ text: String, effects: Bool = false) -> Request {
        var r = Request()
        // Quoted words are content, not commands, so they are set aside before the sentence is taken apart.
        var quotes: [String] = [], s = text.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
        for q in ["\"([^\"]+)\"", "(?<![a-zA-Z])'([^']+)'(?![a-zA-Z])", "‘([^’]+)’(?![a-zA-Z])"] { while let m = s.range(of: q, options: .regularExpression) { let inner = String(s[m].dropFirst().dropLast()); s.replaceSubrange(m, with: " q\(quotes.count)q "); quotes.append(inner) } }
        s = s.lowercased().replacingOccurrences(of: "fade in and out", with: "fadeinout").replacingOccurrences(of: "fade it in and out", with: "fadeinout").replacingOccurrences(of: "black and white", with: "monochrome").replacingOccurrences(of: "shadows and highlights", with: "shadowhighlight").replacingOccurrences(of: "teal and orange", with: "tealorange").replacingOccurrences(of: "dust and scratches", with: "dustscratches").replacingOccurrences(of: "zoom and turn", with: "zoomturn").replacingOccurrences(of: "%", with: " percent")
        let parts = s.replacingOccurrences(of: "(?<!\\d)[.;!?\\n]+|[.;!?\\n]+(?!\\d)|, *(and )?(then )?|\\band then\\b|\\bthen\\b|\\band\\b|\\bafter that\\b", with: "|", options: .regularExpression).split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var target = Target.current
        for p in parts {
            let act = one(p, quotes, &target, r.acts.last, effects || r.acts.contains { if case .effect = $0 { return true } else if case .preset = $0 { return true } else { return false } })
            switch act {
            case .some(let a):
                // "Add text X and make it rise word by word" is one text, not two steps.
                if case .animateText(let m, let u) = a, case .addText(let t, _, _)? = r.acts.last { r.acts[r.acts.count - 1] = .addText(t, m, u) } else { r.acts.append(a) }
            case .none: if p.split(separator: " ").contains(where: { !["please", "ok", "okay", "thanks", "hey", "hi", "it", "also", "now"].contains($0) }) { r.unknown.append(quotes.enumerated().reduce(p) { $0.replacingOccurrences(of: "q\($1.offset)q", with: "\"\($1.element)\"") }) }
            }
        }
        return r
    }

    private static func one(_ s: String, _ quotes: [String], _ target: inout Target, _ before: Act?, _ hasEffect: Bool) -> Act? {
        let words = Set(s.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        func has(_ w: String...) -> Bool { w.contains { $0.contains(" ") ? s.contains($0) : words.contains($0) } }
        func number(_ pattern: String) -> Double? { s.range(of: pattern, options: .regularExpression).flatMap { m in s[m].range(of: "-?\\d+(\\.\\d+)?", options: .regularExpression).flatMap { Double(s[m][$0]) } } }
        let quote = s.range(of: "q\\d+q", options: .regularExpression).flatMap { Int(s[$0].dropFirst().dropLast()) }.map { quotes[$0] }
        if has("everything", "all", "every layer", "all layers") { target = .all } else if has("text", "title", "words", "caption", "captions") { target = .texts } else if has("music", "song", "sound", "audio") { target = .sounds } else if let quote, has("on", "layer") { target = .named(quote) } else if has("video", "clip", "picture", "photo", "image", "this") { target = .current }
        let t = target
        let much = has("very", "strong", "strongly", "really", "extreme", "a lot", "heavy", "intense") ? 1.7 : has("slightly", "subtle", "a little", "a bit", "light", "gentle", "soft", "softly") && !has("light rays", "light leak", "light trails") ? 0.5 : 1.0
        let step = much == 1 ? 0.35 : much > 1 ? 0.7 : 0.18

        // Text
        func motion() -> TextSpec.Move? {
            for (w, m) in [("typewriter", TextSpec.Move.typewriter), ("type", .typewriter), ("typed", .typewriter), ("wave", .wave), ("scatter", .scatter), ("rise", .rise), ("drop", .drop), ("fall", .drop), ("pop", .scale), ("slide", .slide), ("spin", .spin), ("stretch", .stretch), ("blur", .blurIn), ("fade", .fade)] where words.contains(w) || words.contains(w + "s") { return m }
            return nil
        }
        let unit: TextSpec.Unit? = has("word by word", "each word", "words") ? .word : has("letter by letter", "character by character", "each letter", "letters") ? .character : has("line by line", "each line") ? .line : nil
        if has("add", "write", "put", "create", "insert", "say", "saying"), has("text", "title", "write", "say", "saying", "words", "heading") || (quote != nil && !has("layer")) {
            if let quote { return .addText(quote, motion(), unit) }
            if let r = s.range(of: "(saying|that says|text|title|write) ", options: .regularExpression) { let rest = s[r.upperBound...].replacingOccurrences(of: "saying ", with: "").replacingOccurrences(of: "that says ", with: "").trimmingCharacters(in: .whitespaces); if !rest.isEmpty { return .addText(rest.capitalizedFirst, nil, nil) } }
            return .addText("Your text", motion(), unit)
        }
        var wasText = t == .texts; if case .addText? = before { wasText = true }
        if wasText, let m = motion(), has("make", "animate", "let", "it", "text", "title") || unit != nil { return .animateText(m, unit) }
        if has("rename"), let n = quote { return .rename(n) }

        // Background, sound, helpers
        if has("background", "backdrop") {
            if has("blur", "blurry", "blurred", "defocus") { return .background(.blur) }
            if let c = colors.first(where: { words.contains($0.key) }) { return .background(.color(c.value)) }
            if has("remove", "delete", "erase", "cut out", "without", "no", "transparent", "get rid of") { return .background(.remove) }
        }
        if has("cut out", "cutout", "isolate") { return .background(.remove) }
        if has("duck", "ducking", "under the voice", "under my voice", "when i speak", "while i speak") { return .duck }
        if has("caption", "captions", "subtitles", "subtitle", "transcribe") { return .captions }
        if has("noise", "clean up", "hiss") && has("sound", "audio", "voice", "noise", "hiss"), !has("add") { return .cleanSound }
        if has("mute", "silence", "silent") { return .volume(0, t) }
        if has("volume", "louder", "quieter") { return .volume(number("-?\\d+(\\.\\d+)? ?percent").map { min(2, max(0, $0 / 100)) } ?? (has("louder", "up") ? 1.5 : 0.5), t) }
        if has("beat", "beats", "rhythm") {
            if has("cut", "split") { return .beats(cut: true) }
            for (w, a) in looks { if s.contains(w), case .effect(let id, _, _) = a { return .onBeat(id, t == .sounds ? .current : t) } }
            if has("zoom") { return .onBeat("pulseZoom", t == .sounds ? .current : t) }
            return .beats(cut: false)
        }
        if has("vertical", "portrait", "tiktok", "reel", "reels", "shorts", "9:16", "story") { return .reframe(1080, 1920) }
        if has("square", "1:1") { return .reframe(1080, 1080) }
        if has("landscape", "horizontal", "widescreen", "youtube", "16:9") { return .reframe(1920, 1080) }
        if has("upscale", "higher resolution", "increase the resolution") { return .upscale }
        if has("enhance", "improve", "auto correct", "fix the colours", "fix the colors", "fix the lighting", "look better") { return .enhance }

        // Character
        if has("character", "figure", "person", "him", "her", "them", "arm", "arms", "eyes", "hair", "head", "mouth") || has("walk", "walking", "blink", "blinking", "breathe", "breathing", "dance", "dancing", "nod") {
            for (w, m) in [("walk", CharacterMove.walk), ("run", .run), ("dance", .dance), ("dancing", .dance), ("wave", .wave), ("waving", .wave), ("blink", .blink), ("breath", .breathing), ("nod", .nod), ("bob", .headBob), ("talk", .talk), ("speak", .talk), ("look around", .eyes), ("hair", .hair), ("swing", .arms), ("bounce", .bounce), ("jump", .bounce), ("tilt", .headTurn), ("idle", .idle)] where s.contains(w) { return .character(m, much) }
        }

        // Time
        if has("reverse", "backwards", "backward") { return .reverse(t) }
        if has("freeze") { return .freeze }
        for n in ["montage", "hero", "bullet", "jump cut", "flash in", "flash out"] where s.contains(n) && (has("speed", "ramp", "velocity", "time") || n == "bullet") { return .speedRamp(n, t) }
        if has("speed ramp", "velocity", "ramp") { return .speedRamp("hero", t) }
        if has("slow motion", "slowmo", "slow mo", "slower", "slow down", "slow it down", "half speed") { return .speed(number("\\d+(\\.\\d+)? ?percent").map { max(0.05, $0 / 100) } ?? 0.5, t) }
        if has("faster", "speed up", "speed it up", "double speed", "fast forward") { return .speed(number("\\d+(\\.\\d+)? ?(x|times)").map { min(20, max(1, $0)) } ?? 2, t) }
        if let k = number("\\d+(\\.\\d+)? ?x( speed)?\\b"), has("speed") || s.hasSuffix("x") { return k > 0 ? .speed(min(20, k), t) : nil }
        if has("split", "cut here", "cut it here", "cut") { return .split }
        if has("duplicate", "copy") { return .duplicate(t) }
        if has("go to", "jump to"), let n = number("\\d+(\\.\\d+)?") { return .seek(n) }
        if has("start", "beginning") && has("go", "jump") { return .seek(0) }

        // Strength of the last effect
        if hasEffect, has("stronger", "more intense", "more of it", "increase it", "even more") { return .stronger(much > 1 ? 2.2 : 1.5) }
        if hasEffect, has("softer", "weaker", "subtler", "less intense", "less of it", "too much", "too strong", "tone it down") { return .stronger(0.6) }
        if has("remove", "clear", "delete", "without", "no"), has("effect", "effects", "filters", "filter") { return .clearEffects(t) }

        // Colour
        if has("monochrome", "grayscale", "greyscale") { return .effect("noir", 1, t) }
        for (w, key, dir) in [("brighter", "exposure", 1.0), ("lighter", "exposure", 1), ("darker", "exposure", -1), ("warmer", "temperature", 1), ("cooler", "temperature", -1), ("colder", "temperature", -1)] where words.contains(w) { return .adjust(key, dir * step * (key == "exposure" ? 1.5 : 1), t) }
        for (w, key) in [("contrast", "contrast"), ("saturation", "saturation"), ("saturated", "saturation"), ("colourful", "saturation"), ("colorful", "saturation"), ("vibrant", "vibrance"), ("exposure", "exposure"), ("brightness", "exposure"), ("temperature", "temperature")] where words.contains(w) { return .adjust(key, (has("less", "lower", "reduce", "decrease", "down") ? -1 : 1) * step, t) }

        // Movement
        if words.contains("fadeinout") { return .fade(in: true, out: true, t) }
        if has("fade in", "fade it in") || (has("fade") && has("in")) { return .fade(in: true, out: has("out"), t) }
        if has("fade out", "fade it out", "fade away") || (has("fade") && has("out", "away")) { return .fade(in: false, out: true, t) }
        if case .fade? = before, s == "out" { return .fade(in: false, out: true, t) }
        if has("slide", "fly", "come", "enter", "leave", "exit") {
            let out = has("out", "leave", "exit", "away"), x = has("left") ? -1.0 : has("right") ? 1 : 0, y = has("top", "above", "up") ? -1.0 : has("bottom", "below", "down") ? 1 : 0
            return .slide(x == 0 && y == 0 ? -1 : x, x != 0 ? 0 : y, in: !out, t)
        }
        if has("zoom") && !has("blur") { return .zoom(has("out") ? 0.8 : much > 1 ? 1.6 : 1.25, slow: has("slowly", "slow", "gradually"), t) }
        if has("spin", "spinning") { return .spin(1, t) }
        if has("rotate", "turn", "tilt"), let d = number("-?\\d+(\\.\\d+)?") { return .rotate(has("left", "counterclockwise", "anticlockwise") ? -d : d, t) }
        if has("opacity", "transparent", "transparency", "see through") { let v = number("\\d+(\\.\\d+)? ?percent"); return .opacity(v.map { min(1, $0 / 100) } ?? 0.5, t) }
        if has("bigger", "larger", "enlarge", "scale up") { return .scale(much > 1 ? 1.8 : much < 1 ? 1.1 : 1.35, t) }
        if has("smaller", "shrink", "scale down") { return .scale(much > 1 ? 0.5 : much < 1 ? 0.9 : 0.7, t) }
        if has("centre", "center", "middle") { return .centre(t) }
        if has("move", "put", "place") { let x = has("left") ? -0.2 : has("right") ? 0.2 : 0, y = has("up", "top") ? -0.2 : has("down", "bottom") ? 0.2 : 0; if x != 0 || y != 0 { return .move(x, y, t) } }

        // Looks and effects by name
        func aim(_ a: Act) -> Act {
            let to = t == .sounds ? Target.current : t
            switch a { case .effect(let id, _, _): return .effect(id, much, to); case .preset(let n, _): return .preset(n, to); default: return a }
        }
        let plain = s.replacingOccurrences(of: "[^a-z0-9]", with: "", options: .regularExpression)
        let named = EffectLibrary.all.filter { let n = $0.title.lowercased(); return n.count > 3 && (s.contains(n) || (n.contains(" ") && plain.contains(n.replacingOccurrences(of: " and ", with: "").replacingOccurrences(of: " ", with: "")))) }.max { $0.title.count < $1.title.count }
        if has("delete", "remove", "get rid of") { return named == nil ? .delete(t) : .clearEffects(t) }
        if let p = BuiltInPresets.all.first(where: { $0.name.count > 4 && s.contains($0.name.lowercased()) }) { return .preset(p.name, t == .sounds ? .current : t) }
        if let named, named.title.count > 5 || !looks.contains(where: { s.contains($0.0) }) { return aim(.effect(named.id, 1, t)) }
        if let l = looks.sorted(by: { $0.0.count > $1.0.count }).first(where: { s.contains($0.0) }) { return aim(l.1) }
        return nil
    }
}
