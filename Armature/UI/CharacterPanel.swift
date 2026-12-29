import SwiftUI

/// Tools that look at a clip. They sit with the clip's other properties.
struct SmartTools: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    var layer: Layer
    var body: some View {
        let kind = layer.mediaID.flatMap { store.project.mediaRef($0) }?.kind
        Section(title: "Smart tools", startOpen: false) {
            if kind != .audio {
                row(layer.cutout == nil ? "Remove background" : "Bring background back", "Finds the person or main subject.") { Task { await AITools.cutOut(layer, store) } }
                row("Blur background", "Keeps the subject sharp.") { background("Blur the background") }
                row("Replace background", "Puts a colour behind the subject. Drop any picture below it instead.") { background("White background") }
                row("Improve picture", "Balances brightness, contrast and tint.") { AITools.enhance(layer, store) }
                row("Separate character", "Cuts a figure into parts you can move.") { ui.sheet = .separate }
                row("Remove object", layer.masks.isEmpty ? "Add a mask around it first." : "Fills what the masks surround.") { Task { await AITools.remove(layer, store) } }
            }
            if kind == .image { row("Upscale", "Four times larger, up to 8192 pixels.") { Task { await AITools.upscale(layer, store) } } }
            if kind == .video {
                row("Track with the mask", layer.masks.isEmpty ? "Add a mask around the object first." : "The mask follows what it surrounds.") { Task { await AITools.track(layer, store, .mask) } }
                row("Track with a null", layer.masks.isEmpty ? "Add a mask around the object first." : "Link text or pictures to it as their parent.") { Task { await AITools.track(layer, store, .null) } }
            }
            if layer.mediaID.flatMap({ store.project.mediaRef($0) })?.hasAudio == true {
                row("Captions from speech", "Listens on this device.") { ui.sheet = .captions }
                row("Find beats", "Marks them on the timeline.") { Task { await AITools.findBeats(layer, store) } }
                row("Cut on the beat", "Splits picture clips on every second beat.") { store.selection = []; _ = AITools.cutOnBeats(store) }
            }
        }
    }
    /// The assistant already knows how; its log shows the steps.
    private func background(_ words: String) { store.select(layer.id); Task { await ui.assistant.ask(words, store); if let t = ui.assistant.entries.last?.trouble { store.fail(t) } } }
    private func row(_ title: String, _ note: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(alignment: .leading, spacing: 1) { Text(title).font(Face.label).foregroundStyle(Ink.text); Text(note).font(Face.small).foregroundStyle(Ink.faint) }.frame(maxWidth: .infinity, minHeight: 46, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(PressStyle()).accessibilityIdentifier("smart-\(title)")
    }
}

struct CharacterPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @AppStorage("poses") private var savedPoses = Data()
    @State private var strength = 1.0
    @State private var speed = 1.0
    @State private var feather = 0.0
    @State private var grow = 0.0

    private var parts: [Layer] { let ids = figureIDs; return store.layers.filter { ids.contains($0.id) } }
    /// The figure of the selected part, or the only one there is.
    private var figureIDs: Set<UUID> {
        if let l = store.selected, l.part != nil { return store.figure(of: l.id) }
        let all = store.layers.filter { $0.part != nil }
        return Set(all.map(\.part!.figure)).count == 1 ? Set(all.map(\.id)) : []
    }
    private var poses: [Pose] { (try? JSONDecoder().decode([Pose].self, from: savedPoses)) ?? [] }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                start
                if !parts.isEmpty { movement; posing; fixing }
                if store.selected != nil { pins }
            }.padding(.bottom, 70)
        }
        .shakes(store.failures)
        .onDisappear { if [.bones, .brush, .pins].contains(ui.canvas) { ui.canvas = .move } }
    }

    private var start: some View {
        Section(title: parts.isEmpty ? "Separate a character" : "Character: \(parts.count) parts") {
            if parts.isEmpty {
                Text("Turns a picture of a person or a drawn figure into layers with joints. Choose the parts you want, check the joints, then animate.").font(Face.label).foregroundStyle(Ink.soft)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
            }
            Button(parts.isEmpty ? "Choose parts" : "Separate another") {
                if let l = store.selected, let k = l.mediaID.flatMap({ store.project.mediaRef($0) })?.kind, k != .audio, l.part == nil { ui.sheet = .separate } else { store.fail("Select a picture or video with a figure in it first.") }
            }.buttonStyle(FilledStyle(strong: parts.isEmpty)).padding(.bottom, 10).accessibilityIdentifier("separate")
        }
    }

    private var movement: some View {
        Section(title: "Movement") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 6)], spacing: 6) {
                ForEach(CharacterMove.allCases) { m in
                    let can = parts.contains { m.needs.contains($0.part!.part) }
                    Button { apply(m) } label: { VStack(spacing: 3) { MovePreview(move: m).frame(height: 54); Text(m.title).font(Face.small).lineLimit(1) }.foregroundStyle(Ink.text).frame(maxWidth: .infinity).padding(.vertical, 6).background(Ink.raised, in: Notched(cut: 6)) }
                        .buttonStyle(PressStyle(sound: nil)).disabled(!can).opacity(can ? 1 : 0.35).accessibilityIdentifier("move-\(m.rawValue)").accessibilityHint(can ? "" : "This figure has no separate part for it")
                }
            }
            ValueRow(title: "Strength", value: strength, range: 0.1...2.5, initial: 1, unit: "%", factor: 100, digits: 0) { strength = $0 } done: {}
            ValueRow(title: "Pace", value: speed, range: 0.25...3, initial: 1, unit: "×", digits: 2) { speed = $0 } done: {}
            Button("Remove movement") { let ids = figureIDs, t = store.time; store.edit("Remove movement", sound: .menuClose) { CharacterMove.still(&$0, at: t, only: ids) } }.buttonStyle(ChipStyle())
        }
    }
    private func apply(_ m: CharacterMove) {
        let ids = figureIDs, a = strength, b = speed; var ok = false
        store.edit(m.title, sound: .effect) { ok = m.apply(to: &$0, strength: a, speed: b, only: ids) }
        if !ok { store.fail("This figure has no separate part for “\(m.title)”.") }
    }

    private var posing: some View {
        Section(title: "Joints and poses") {
            HStack {
                Button(ui.canvas == .bones ? "Stop posing" : "Pose on canvas") { animate(Motion.quick) { ui.canvas = ui.canvas == .bones ? .move : .bones } }.buttonStyle(ChipStyle()).accessibilityIdentifier("pose")
                Button("Key this pose") { let ids = figureIDs, t = store.time; store.edit("Key pose", sound: .keyframe) { c in for i in c.layers.indices where ids.contains(c.layers[i].id) { let k = c.layers[i].contentTime(t); for p in [Prop.rotation, .x, .y] { if var a = c.layers[i][p] { a.setKey(a.at(k), at: k); c.layers[i][p] = a } } } } }.buttonStyle(ChipStyle())
                Spacer()
            }
            if ui.canvas == .bones { Text("Drag a limb to turn it around its joint. Drag a joint dot to move the joint itself.").font(Face.small).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Pose.builtIn + poses) { p in
                        Button(p.name) { let ids = figureIDs, t = store.time; store.edit("Pose \(p.name)", sound: .keyframe) { p.apply(to: &$0, at: t, only: ids) } }.buttonStyle(ChipStyle())
                            .contextMenu { if poses.contains(p) { Button("Delete", role: .destructive) { savedPoses = (try? JSONEncoder().encode(poses.filter { $0.id != p.id })) ?? Data() } } }
                    }
                    Button("Save pose") { let p = Pose.take("Pose \(poses.count + 1)", from: store.comp, at: store.time, only: figureIDs); savedPoses = (try? JSONEncoder().encode(poses + [p])) ?? savedPoses; Sounds.shared.play(.save) }.buttonStyle(ChipStyle())
                }
            }
        }
    }

    private var fixing: some View {
        Section(title: "Correct the parts") {
            if let l = store.selected, l.part != nil, l.mediaID.flatMap({ store.project.mediaRef($0) })?.kind == .image {
                Choice(items: PartEditor.Tool.allCases.map { ($0, $0.title) }, value: ui.brushTool) { ui.brushTool = $0; ui.canvas = .brush }
                Text(ui.brushTool.help).font(Face.small).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true)
                HStack { Button(ui.canvas == .brush ? "Stop painting" : "Paint on canvas") { animate(Motion.quick) { ui.canvas = ui.canvas == .brush ? .move : .brush } }.buttonStyle(ChipStyle()).accessibilityIdentifier("paint"); Spacer() }
                ValueRow(title: "Brush size", value: ui.brush.radius, range: 2...200, initial: 24, digits: 0) { ui.brush.radius = $0 } done: {}
                ValueRow(title: "Hardness", value: ui.brush.hardness, range: 0...1, initial: 0.7, unit: "%", factor: 100, digits: 0) { ui.brush.hardness = $0 } done: {}
                ValueRow(title: "Feather", value: feather, range: 0...20, unit: " px", digits: 1) { feather = $0 } done: {}
                ValueRow(title: "Grow", value: grow, range: -10...10, unit: " px", digits: 1) { grow = $0 } done: {}
                Button("Refine edge") { let f = feather, g = grow; paint("Refine edge") { try PartEditor.edge(l.id, feather: f, grow: g, in: $0, comp: $1, folder: $2) }; feather = 0; grow = 0 }.buttonStyle(ChipStyle()).disabled(feather == 0 && grow == 0)
                if l.part?.rebuiltMask != nil {
                    Toggle(isOn: $ui.showRebuilt) { Text("Mark rebuilt areas").font(Face.label).foregroundStyle(Ink.soft) }.tint(Ink.markText).frame(minHeight: 44).accessibilityIdentifier("show-rebuilt")
                    if ui.showRebuilt { Text("Red areas were hidden in the original picture. Armature filled them with nearby colours, so check them.").font(Face.small).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true) }
                }
            } else if store.selected?.part != nil {
                Text("Parts cut from a video cannot be painted yet. Separate again with corrected joints, or add a mask to this part.").font(Face.label).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
            } else { Text("Select one part to repair its edge, or several parts to merge them.").font(Face.label).foregroundStyle(Ink.soft).padding(.bottom, 8) }
            if store.selection.count > 1, store.layers.filter({ store.selection.contains($0.id) }).allSatisfy({ $0.part != nil }) {
                Button("Merge \(store.selection.count) parts") { let ids = store.selection; paint("Merge parts") { try PartEditor.merge(ids, in: $0, comp: $1, folder: $2) } }.buttonStyle(ChipStyle())
            }
        }
    }
    private func paint(_ title: String, _ f: @escaping (Project, UUID, URL) throws -> PartEditor.Outcome) { Task { await store.repaint(title, f) } }

    private var pins: some View {
        let l = store.selected!
        return Section(title: "Puppet pins", startOpen: l.puppet != nil) {
            HStack {
                Button(ui.canvas == .pins ? "Done with pins" : "Place pins") { animate(Motion.quick) { ui.canvas = ui.canvas == .pins ? .move : .pins } }.buttonStyle(ChipStyle()).accessibilityIdentifier("pins")
                if l.puppet != nil { Button("Remove all") { store.editLayer(l.id, "Remove pins", sound: .menuClose) { $0.puppet = nil }; ui.pin = nil }.buttonStyle(ChipStyle()) }
                Spacer()
            }
            if ui.canvas == .pins { Text("Tap the artwork to place a pin. Drag a pin to bend it; pins you leave alone hold their place.").font(Face.small).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true) }
            if let p = l.puppet {
                ValueRow(title: "Bend", value: p.strength, range: 0...1, initial: 1, unit: "%", factor: 100, digits: 0) { v in store.liveLayer(l.id, "Bend strength") { $0.puppet?.strength = v } } done: { store.finishGesture() }
                ValueRow(title: "Stiffness", value: p.stiffness, range: 0.5...6, initial: 2, digits: 1) { v in store.liveLayer(l.id, "Stiffness") { $0.puppet?.stiffness = v } } done: { store.finishGesture() }
                if let id = ui.pin, let pin = p.pins.first(where: { $0.id == id }) {
                    let s = Renderer.size(of: l, in: store.project, comp: store.comp)
                    Text(pin.name).font(Face.heading).foregroundStyle(Ink.text).padding(.top, 6)
                    PropRow(layer: l, prop: .pin(id, .x), title: "Pin X", range: -s.width...s.width, initial: pin.rest.x, digits: 0); PropRow(layer: l, prop: .pin(id, .y), title: "Pin Y", range: -s.height...s.height, initial: pin.rest.y, digits: 0); PropRow(layer: l, prop: .pin(id, .rotation), title: "Pin turn", range: -180...180, unit: "°")
                    HStack {
                        Button("Sway") { store.editLayer(l.id, "Sway pin", sound: .effect) { q in if let i = q.puppet?.pins.firstIndex(where: { $0.id == id }) { let x = pin.x.at(q.inset), amp = s.width * 0.05; q.puppet!.pins[i].x = Animated(x, keys: (0...max(1, Int(q.duration / 0.6))).map { Keyframe(time: q.inset + Double($0) * 0.6, value: x + ($0 % 2 == 0 ? -amp : amp)) }) } } }.buttonStyle(ChipStyle())
                        Button("Remove pin") { store.editLayer(l.id, "Remove pin") { $0.puppet?.pins.removeAll { $0.id == id }; if $0.puppet?.pins.isEmpty == true { $0.puppet = nil } }; ui.pin = nil }.buttonStyle(ChipStyle())
                    }
                }
            }
        }
    }
}

/// A small figure that performs the movement, driven by the same keyframes the real one gets.
struct MovePreview: View {
    var move: CharacterMove
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 24, paused: reduce)) { line in
            Canvas { c, s in
                let comp = Self.made[move]!, t = reduce ? 0.3 : line.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: move.loop * 2), k = s.height / 210
                for l in comp.layers.reversed() {
                    guard let bone = Self.bones.first(where: { $0.0 == l.part!.part }) else { continue }
                    let m = comp.world(l, at: t), a = m.apply(bone.1.x, bone.1.y), b = m.apply(bone.2.x, bone.2.y)
                    let p = CGPoint(x: s.width / 2 + a.x * k, y: s.height / 2 + a.y * k), q = CGPoint(x: s.width / 2 + b.x * k, y: s.height / 2 + b.y * k)
                    c.stroke(Path { $0.move(to: p); $0.addLine(to: q) }, with: .color(bone.0 == .hair || bone.0 == .eyes || bone.0 == .mouth ? Ink.markText : Ink.text), style: StrokeStyle(lineWidth: bone.3 * k * max(0.1, abs(l.transform.scaleY.at(t))), lineCap: .round))
                }
            }
        }.accessibilityHidden(true)
    }
    /// Part, both ends and thickness of a stick figure 200 high.
    private static let bones: [(BodyPart, CGPoint, CGPoint, Double)] = [
        (.eyes, CGPoint(x: -7, y: -74), CGPoint(x: 7, y: -74), 5), (.mouth, CGPoint(x: -4, y: -62), CGPoint(x: 4, y: -62), 5), (.hair, CGPoint(x: -13, y: -88), CGPoint(x: 13, y: -88), 13), (.head, CGPoint(x: 0, y: -72), CGPoint(x: 0, y: -70), 36),
        (.leftUpperArm, CGPoint(x: 17, y: -40), CGPoint(x: 28, y: -12), 9), (.leftForearm, CGPoint(x: 28, y: -12), CGPoint(x: 34, y: 16), 8), (.rightUpperArm, CGPoint(x: -17, y: -40), CGPoint(x: -28, y: -12), 9), (.rightForearm, CGPoint(x: -28, y: -12), CGPoint(x: -34, y: 16), 8),
        (.upperTorso, CGPoint(x: 0, y: -36), CGPoint(x: 0, y: -8), 30), (.lowerTorso, CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 8), 26), (.leftUpperLeg, CGPoint(x: 9, y: 14), CGPoint(x: 12, y: 50), 12), (.leftLowerLeg, CGPoint(x: 12, y: 50), CGPoint(x: 13, y: 88), 10), (.rightUpperLeg, CGPoint(x: -9, y: 14), CGPoint(x: -12, y: 50), 12), (.rightLowerLeg, CGPoint(x: -12, y: 50), CGPoint(x: -13, y: 88), 10),
    ]
    private static let made: [CharacterMove: Composition] = {
        var c = Composition(name: "", width: 200, height: 420)
        c.layers = bones.map { var l = Layer(name: $0.0.rawValue, content: .null, duration: 8); l.part = PartTag(part: $0.0); return l }
        CharacterReader.rig(&c, joints: [.head: CGPoint(x: 0, y: -52), .spine: CGPoint(x: 0, y: -2), .root: CGPoint(x: 0, y: 6), .leftShoulder: CGPoint(x: 17, y: -40), .leftElbow: CGPoint(x: 28, y: -12), .rightShoulder: CGPoint(x: -17, y: -40), .rightElbow: CGPoint(x: -28, y: -12), .leftHip: CGPoint(x: 9, y: 14), .leftKnee: CGPoint(x: 12, y: 50), .rightHip: CGPoint(x: -9, y: 14), .rightKnee: CGPoint(x: -12, y: 50)])
        return Dictionary(uniqueKeysWithValues: CharacterMove.allCases.map { m in var q = c; m.apply(to: &q, strength: 1.2, speed: 1); return (m, q) })
    }()
}

/// Shows what was found, lets the user move joints and choose parts, then cuts.
struct SeparateSheet: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @Environment(\.dismiss) private var dismiss
    @State private var reading: CharacterReader.Reading?
    @State private var problem: String?
    @State private var wanted = Set(BodyPart.allCases).subtracting([.other])
    @State private var rebuild = true
    @State private var whole = true
    @State private var seen: [Joint: CGPoint] = [:]
    @State private var working: Double?
    @State private var held: Joint?

    private static let groups: [(String, [BodyPart])] = [("Head", [.head, .hair, .face, .eyes, .eyebrows, .mouth, .neck]), ("Body", [.upperTorso, .lowerTorso, .clothing, .accessories]), ("Left arm", Separation.leftArm), ("Right arm", Separation.rightArm), ("Left leg", Separation.leftLeg), ("Right leg", Separation.rightLeg)]

    var body: some View {
        NavigationStack {
            Group {
                if let problem { Hint(icon: .character, title: "This picture cannot be separated", text: problem) }
                else if let r = reading {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            picture(r).frame(maxHeight: 420).frame(maxWidth: .infinity)
                            Text(r.note).font(Face.label).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
                            choose
                            if isVideo {
                                Choice(items: [(true, "Whole clip"), (false, "Only this frame")], value: whole) { whole = $0 }
                                if whole { Text(CharacterVideo.limits + " Joints you move here are corrected in the same way on every frame.").font(Face.small).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true) }
                            }
                            if !isVideo || !whole { Toggle(isOn: $rebuild) { VStack(alignment: .leading, spacing: 2) { Text("Rebuild hidden areas").font(Face.label).foregroundStyle(Ink.text); Text("Fills what other parts covered with nearby colours, so moving a part leaves no hole. Rebuilt pixels are invented and can be shown in red.").font(Face.small).foregroundStyle(Ink.faint) } }.tint(Ink.markText) }
                        }.padding(18)
                    }
                    .safeAreaInset(edge: .bottom) { Button("Separate \(wanted.count) parts", action: cut).buttonStyle(FilledStyle()).disabled(wanted.isEmpty).padding(12).frame(maxWidth: .infinity).background(Ink.panel).accessibilityIdentifier("cut-parts") }
                } else { VStack(spacing: 14) { ProgressView(); Text("Looking for the figure and its joints").font(Face.label).foregroundStyle(Ink.soft) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            .background(Ink.panel).navigationTitle("Separate character").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .overlay { if let working { Busy(text: "Cutting out the parts", progress: working) } }
        }
        .interactiveDismissDisabled(working != nil).task { await read() }
    }

    private var layer: Layer? { store.selected }
    private var isVideo: Bool { layer?.mediaID.flatMap { store.project.mediaRef($0) }?.kind == .video }
    private func read() async {
        guard let l = layer, let ref = l.mediaID.flatMap({ store.project.mediaRef($0) }), ref.kind != .audio else { problem = "Select a picture or video first."; return }
        let frames = store.media, t = l.sourceTime(content: l.contentTime(min(max(store.time, l.start), l.end - store.frame)))
        let r: Result<CharacterReader.Reading, Error> = await Task.detached(priority: .userInitiated) { Result { guard let i = frames.image(ref, at: t, scale: 1, mode: .nearest), let cg = GPU.cgImage(i) else { throw CharacterReader.Failure.noFigure }; return try CharacterReader.read(cg) } }.value
        switch r { case .success(let v): seen = v.figure.joints; withAnimation(Motion.panel) { reading = v }; case .failure(let e): problem = e.localizedDescription }
    }

    private func picture(_ r: CharacterReader.Reading) -> some View {
        let w = Double(r.figure.alpha.w), h = Double(r.figure.alpha.h)
        return GeometryReader { g in
            let k = min(g.size.width / w, g.size.height / h), at = { (p: CGPoint) in CGPoint(x: p.x * k, y: p.y * k) }
            ZStack(alignment: .topLeading) {
                Image(decorative: r.image, scale: 1).resizable().frame(width: w * k, height: h * k)
                Canvas { c, _ in
                    for b in Separation.bones(r.figure.joints) where ![.neck, .head].contains(b.part) { c.stroke(Path { $0.move(to: at(b.a)); $0.addLine(to: at(b.b)) }, with: .color(.black.opacity(0.6)), lineWidth: 4); c.stroke(Path { $0.move(to: at(b.a)); $0.addLine(to: at(b.b)) }, with: .color(.white), lineWidth: 2) }
                }.frame(width: w * k, height: h * k).allowsHitTesting(false)
                ForEach(Joint.allCases) { j in
                    if let p = r.figure.joints[j] {
                        Circle().fill(held == j ? Ink.mark : .white).overlay(Circle().stroke(.black.opacity(0.7), lineWidth: 1.5)).frame(width: held == j ? 20 : 13, height: held == j ? 20 : 13).frame(width: 40, height: 40).contentShape(Circle()).position(at(p))
                            .gesture(DragGesture(coordinateSpace: .named("figure")).onChanged { held = j; reading?.figure.joints[j] = CGPoint(x: min(w, max(0, $0.location.x / k)), y: min(h, max(0, $0.location.y / k))) }.onEnded { _ in held = nil })
                            .accessibilityLabel("\(j.rawValue.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }) joint")
                    }
                }
            }.coordinateSpace(.named("figure")).frame(width: w * k, height: h * k).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.aspectRatio(w / h, contentMode: .fit)
    }

    private var choose: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Text("Parts").font(Face.heading).foregroundStyle(Ink.text); Spacer(); Button("All") { wanted = Set(BodyPart.allCases).subtracting([.other]) }.buttonStyle(ChipStyle()); Button("None") { wanted = [] }.buttonStyle(ChipStyle()) }
            ForEach(Self.groups, id: \.0) { name, parts in
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(Face.small).foregroundStyle(Ink.faint)
                    ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) { ForEach(parts) { p in
                        let on = wanted.contains(p)
                        Button { animate(Motion.quick) { if on { wanted.remove(p) } else { wanted.insert(p) } } } label: { Text(p.title).font(Face.label).foregroundStyle(on ? Ink.onMark : Ink.text).padding(.horizontal, 11).frame(height: 32).background(on ? Ink.mark : Ink.raised, in: Notched(cut: 5)).frame(minHeight: 44) }
                            .buttonStyle(PressStyle()).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("part-\(p.rawValue)")
                    } } }
                }
            }
        }
    }

    private func cut() {
        guard let l = layer, let r = reading, let ref = l.mediaID.flatMap({ store.project.mediaRef($0) }) else { return }
        if ref.kind == .video && whole { let fix = CharacterVideo.Fix(seen: seen, wanted: r.figure.joints), w = wanted; dismiss(); Task { await store.separateVideo(l, ref, wanted: w, fix: fix) }; return }
        working = 0
        let folder = store.media.folder, wanted = wanted, rebuild = rebuild
        Task {
            let out: Result<([Layer], [MediaRef]), Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    // A frame of a video becomes a picture of its own first, so corrections have an original to go back to.
                    var source = ref, extra: [MediaRef] = []
                    if ref.kind == .video { source = MediaRef(name: ref.name + " frame", file: try Library.writePNG(r.image, to: folder), kind: .image, width: Double(r.image.width), height: Double(r.image.height)); extra = [source] }
                    let made = try CharacterReader.separate(r, wanted: wanted, rebuild: rebuild, folder: folder, name: l.name, source: source.id) { p in Task { @MainActor in if working != nil { working = p } } }
                    return (made.layers, made.media + extra)
                }
            }.value
            working = nil
            switch out {
            case .failure(let e): problem = e.localizedDescription
            case .success(let (parts, media)): store.placeFigure(parts, media, instead: l, size: CGSize(width: r.image.width, height: r.image.height)); dismiss(); ui.canvas = .bones
            }
        }
    }
}

extension EditorStore {
    /// Puts separated parts where the picture was. A null carries the picture's own position, so the whole figure still moves as one.
    func placeFigure(_ parts: [Layer], _ media: [MediaRef], instead l: Layer, size: CGSize) {
        var holder = Layer(name: l.name + " figure", content: .null, start: l.start, duration: l.duration)
        holder.inset = l.inset; holder.transform = l.transform; holder.parent = l.parent
        let k = (l.mediaID.flatMap { project.mediaRef($0) }?.width ?? size.width) / size.width
        holder.transform.scaleX.multiply(by: k); holder.transform.scaleY.multiply(by: k); holder.transform.anchorX.multiply(by: 1 / k); holder.transform.anchorY.multiply(by: 1 / k); holder.transform.opacity = Animated(1)
        perform("Separate \(l.name)", sound: .success) { p in
            p.media += media
            p.edit(compID) { c in
                guard let i = c.index(l.id) else { return }
                c.layers[i].hidden = true
                let ready = parts.map { q -> Layer in var q = q; q.start = l.start; q.duration = l.duration; q.inset = l.inset; if q.parent == nil { q.parent = holder.id }; return q }
                c.layers.insert(contentsOf: ready + [holder], at: i)
            }
        }
        selection = Set((parts.first { $0.part?.part == .head } ?? parts.first).map { [$0.id] } ?? [])
    }

    func separateVideo(_ l: Layer, _ ref: MediaRef, wanted: Set<BodyPart>, fix: CharacterVideo.Fix) async {
        let folder = media.folder, fps = min(30, project.fps), p = l.sourceTime(content: l.inset), q = l.sourceTime(content: l.inset + l.duration), a = max(0, min(p, q)), b = min(ref.duration, max(p, q))
        guard let made = await run("Separating the figure on every frame", { progress, stop in try CharacterVideo.separate(ref, folder: folder, from: a, to: b, fps: fps, wanted: wanted, fix: fix, progress: progress, stop: stop) }) else { return }
        placeFigure(CharacterVideo.layers(made, of: l), [], instead: l, size: CGSize(width: ref.width, height: ref.height))
        if made.found < made.frames * 9 / 10 { fail("The figure was found on \(made.found) of \(made.frames) frames. On the others its parts are empty.") }
    }

    /// Changes to a part's picture. They run off the main thread and end as one undo step.
    func repaint(_ title: String, _ f: @escaping (Project, UUID, URL) throws -> PartEditor.Outcome) async {
        let p = project, c = compID, folder = media.folder
        guard let out = await run(title, { _, _ in try f(p, c, folder) }) else { return }
        guard perform(title, sound: .effect, { $0 = out.project }) else { return }
        if let made = out.made { selection = [made] }
    }
}
