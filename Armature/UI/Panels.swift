import SwiftUI
import UniformTypeIdentifiers

// MARK: Tools

struct ToolsPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @EnvironmentObject var settings: Settings
    var body: some View {
        let all = settings.advanced ? settings.current.tools + Tool.allCases.filter { !settings.current.tools.contains($0) } : Array(settings.current.tools.prefix(9))
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 66), spacing: 4)], spacing: 4) {
                ForEach(all) { t in
                    Button { run(t) } label: {
                        VStack(spacing: 5) { IconView(Icon(t), size: 24); Text(t.title).font(Face.small).lineLimit(1).minimumScaleFactor(0.8) }
                            .foregroundStyle(isOn(t) ? Ink.markText : Ink.text).frame(maxWidth: .infinity, minHeight: 58).contentShape(Rectangle())
                    }.buttonStyle(PressStyle()).accessibilityIdentifier("tool-\(t.rawValue)")
                }
            }.padding(8).padding(.trailing, ui.isWide ? 0 : 74)
        }
        .shakes(store.failures)
    }
    private func isOn(_ t: Tool) -> Bool {
        guard let l = store.selected else { return false }
        switch t { case .motionBlur: return l.motionBlur; case .mask: return !l.masks.isEmpty; case .parent: return l.parent != nil; case .nodes: return l.graph != nil; default: return false }
    }
    private func need(_ f: (Layer) -> Void) { if let l = store.selected { f(l) } else { store.fail("Select one layer first.") } }
    private func open(_ p: Panel) { ui.open(p, in: settings.current) }
    private func run(_ t: Tool) {
        switch t {
        case .split: store.split()
        case .duplicate: store.duplicateSelection()
        case .delete: animate(Motion.panel) { store.deleteSelection() }
        case .rippleDelete: animate(Motion.panel) { store.deleteSelection(ripple: true) }
        case .keyframe: need { store.toggleKey(store.focus ?? .x, on: $0.id) }
        case .curves: open(.graph)
        case .effects, .presets, .transition: open(.effects); if t == .transition { NotificationCenter.default.post(name: .showEffects, object: EffectCategory.reveal) }
        case .mask: need { l in store.editLayer(l.id, "Add mask", sound: .addLayer) { let s = Renderer.size(of: l, in: store.project, comp: store.comp); $0.masks.append(Mask(shape: .ellipse, width: Animated(s.width * 0.6), height: Animated(s.height * 0.6))) }; open(.properties) }
        case .parent, .blend, .speed: need { _ in open(.properties) }
        case .crop: need { l in store.editLayer(l.id, "Crop") { let s = Renderer.size(of: l, in: store.project, comp: store.comp); $0.masks.append(Mask(shape: .rectangle, width: Animated(s.width), height: Animated(s.height))) }; open(.properties) }
        case .reverse: need { l in store.edit("Reverse \(l.name)", sound: .effect) { $0.reverse(l.id) } }
        case .freeze: need { l in var made: UUID?; store.edit("Freeze frame", sound: .addLayer) { made = $0.freeze(l.id, at: store.time, length: 1) }; if let made { store.selection = [made] } else { store.fail("Move the playhead over the middle of the clip to freeze it.") } }
        case .volume: need { _ in open(.audio) }
        case .text: ui.adding = false; store.add(Layer(name: "Text", content: .text(TextSpec()), start: store.time, duration: 4)); ui.sheet = .text
        case .shape: store.add(Layer(name: "Shape", content: .shape(ShapeSpec()), start: store.time, duration: 4))
        case .captions: ui.sheet = .captions
        case .cutout: need { l in Task { await AITools.cutOut(l, store) } }
        case .group: store.group()
        case .nest: animate(Motion.panel) { store.precompose() }
        case .null: store.add(Layer(name: "Null", content: .null, start: store.time, duration: max(2, store.duration - store.time)))
        case .adjustment: store.add(Layer(name: "Adjustment", content: .adjustment, start: store.time, duration: max(2, store.duration - store.time)))
        case .camera: store.add(Layer(name: "Camera", content: .camera(zoom: max(store.comp.width, store.comp.height) * 1.2), start: 0, duration: max(2, store.duration)))
        case .motionBlur: need { l in store.editLayer(l.id, l.motionBlur ? "Motion blur off" : "Motion blur on") { $0.motionBlur.toggle() } }
        case .nodes: need { l in if l.graph == nil { store.editLayer(l.id, "Open as nodes") { $0.graph = NodeGraph(stack: $0.effects); $0.effects = [] } }; open(.nodes) }
        case .character: open(.character)
        case .marker: store.toggleMarker()
        case .beats: need { l in Task { await AITools.findBeats(l, store) } }
        }
    }
}
extension Notification.Name { static let showEffects = Notification.Name("showEffects") }

// MARK: Properties

struct PropertiesPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @EnvironmentObject var settings: Settings
    var body: some View {
        if let l = store.selected {
            ScrollView {
                VStack(spacing: 0) {
                    if case .text(let s) = l.content { text(l, s) }
                    if case .shape(let s) = l.content { shape(l, s) }
                    if case .solid(let c) = l.content { Section(title: "Colour") { RGBARow(title: "Fill", value: c) { v in store.editLayer(l.id, "Change colour") { $0.content = .solid(v) } } } }
                    transform(l)
                    if l.mediaID != nil || l.compID != nil { speed(l) }
                    if !l.effects.isEmpty || l.graph != nil { effects(l) }
                    if !l.masks.isEmpty { masks(l) }
                    LookSection(layer: l)
                    blending(l)
                    if l.mediaID != nil { SmartTools(layer: l) }
                    if settings.advanced { linking(l) }
                }
                .padding(.bottom, 70)
            }
            .disabled(l.locked).opacity(l.locked ? 0.5 : 1)
            .id(l.id).transition(.asymmetric(insertion: .offset(x: 26).combined(with: .opacity), removal: .opacity))
            .shakes(store.failures)
        } else {
            Hint(icon: .properties, title: store.selection.isEmpty ? "Nothing selected" : "\(store.selection.count) layers selected", text: store.selection.isEmpty ? "Tap a layer in the preview or the timeline to change it." : "Select one layer to change its values.")
        }
    }

    private func transform(_ l: Layer) -> some View {
        let c = store.comp
        return Section(title: "Transform") {
            PropRow(layer: l, prop: .x, title: "Position X", range: -c.width...c.width, digits: 0)
            PropRow(layer: l, prop: .y, title: "Position Y", range: -c.height...c.height, digits: 0)
            PropRow(layer: l, prop: .scaleX, title: "Scale", range: 0...4, initial: 1, unit: "%", factor: 100, digits: 0, twin: .scaleY)
            PropRow(layer: l, prop: .rotation, title: "Rotation", range: -360...360, unit: "°")
            PropRow(layer: l, prop: .opacity, title: "Opacity", range: 0...1, initial: 1, unit: "%", factor: 100, digits: 0)
            if settings.advanced {
                PropRow(layer: l, prop: .scaleY, title: "Height only", range: -4...4, initial: 1, unit: "%", factor: 100, digits: 0)
                PropRow(layer: l, prop: .z, title: "Depth", range: -1500...3000, digits: 0)
                PropRow(layer: l, prop: .rotationX, title: "Tilt", range: -180...180, unit: "°")
                PropRow(layer: l, prop: .rotationY, title: "Swing", range: -180...180, unit: "°")
                PropRow(layer: l, prop: .anchorX, title: "Anchor X", range: -c.width...c.width, digits: 0)
                PropRow(layer: l, prop: .anchorY, title: "Anchor Y", range: -c.height...c.height, digits: 0)
            }
            if case .camera(let zoom) = l.content { ValueRow(title: "Lens", value: zoom, range: 100...6000, initial: c.height * 1.2, digits: 0) { v in store.liveLayer(l.id, "Change lens") { $0.content = .camera(zoom: v) } } done: { store.finishGesture() } }
            Toggle(isOn: Binding(get: { l.motionBlur }, set: { v in store.editLayer(l.id, v ? "Motion blur on" : "Motion blur off") { $0.motionBlur = v } })) { Text("Motion blur").font(Face.label).foregroundStyle(Ink.soft) }.tint(Ink.markText).frame(minHeight: 44)
        }
    }

    private func speed(_ l: Layer) -> some View {
        Section(title: "Speed", startOpen: false) {
            PropRow(layer: l, prop: .speed, title: "Rate", range: -8...8, initial: 1, unit: "×", digits: 2)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) { ForEach(SpeedPreset.all, id: \.name) { p in Button(p.name) { store.editLayer(l.id, "\(p.name) speed", sound: .effect) { $0.speed = p.curve(inset: $0.inset, duration: $0.duration) }; store.focus = .speed }.buttonStyle(ChipStyle()) } }
            }
            HStack { Text("Between frames").font(Face.label).foregroundStyle(Ink.soft); Choice(items: [(FrameMode.nearest, "Sharp"), (.blend, "Blend"), (.flow, "Optical flow")], value: l.frameMode) { v in store.editLayer(l.id, "Frame mode") { $0.frameMode = v } } }
        }
    }

    private func effects(_ l: Layer) -> some View {
        Section(title: l.graph == nil ? "Effects" : "Effects in nodes") {
            ForEach(l.graph?.effects ?? l.effects) { e in EffectRows(layer: l, effect: e) }
            if l.graph == nil { Button("Save as preset") { let id = l.id; ui.open(.effects, in: settings.current); Task { try? await Task.sleep(for: .seconds(0.6)); NotificationCenter.default.post(name: .savePreset, object: id) } }.buttonStyle(ChipStyle()) }
        }
    }

    private func masks(_ l: Layer) -> some View {
        Section(title: "Masks") {
            ForEach(l.masks) { m in
                VStack(spacing: 0) {
                    HStack(spacing: 2) {
                        Choice(items: Mask.Shape.allCases.map { ($0, $0 == .path ? "Drawn" : $0.rawValue.capitalizedFirst) }, value: m.shape) { v in store.editLayer(l.id, "Mask shape") { edit(&$0, m.id) { $0.shape = v } }; if v == .path { ui.canvas = .draw(m.id) } }
                        IconButton(.move, "Move mask on the canvas", on: ui.canvas == .mask(m.id), size: 18) { ui.canvas = ui.canvas == .mask(m.id) ? .move : .mask(m.id) }
                        IconButton(.delete, "Remove mask", size: 18) { store.editLayer(l.id, "Remove mask") { $0.masks.removeAll { $0.id == m.id } }; ui.canvas = .move }
                    }
                    if m.shape == .path {
                        HStack {
                            Button(ui.canvas == .draw(m.id) ? "Finish drawing" : "Add points") { ui.canvas = ui.canvas == .draw(m.id) ? .move : .draw(m.id) }.buttonStyle(ChipStyle())
                            Button("Round corners") { store.editLayer(l.id, "Round mask") { edit(&$0, m.id) { $0.points = PathPoint.rounded($0.points) } } }.buttonStyle(ChipStyle())
                            Button("Remove last point") { store.editLayer(l.id, "Remove mask point") { edit(&$0, m.id) { _ = $0.points.popLast() } } }.buttonStyle(ChipStyle())
                        }
                    }
                    Choice(items: Mask.Mode.allCases.map { ($0, $0.rawValue.capitalizedFirst) }, value: m.mode) { v in store.editLayer(l.id, "Mask mode") { edit(&$0, m.id) { $0.mode = v } } }
                    Toggle(isOn: Binding(get: { m.inverted }, set: { v in store.editLayer(l.id, "Invert mask") { edit(&$0, m.id) { $0.inverted = v } } })) { Text("Invert").font(Face.label).foregroundStyle(Ink.soft) }.tint(Ink.markText).frame(minHeight: 44)
                    let s = Renderer.size(of: l, in: store.project, comp: store.comp)
                    PropRow(layer: l, prop: .mask(m.id, .feather), title: "Feather", range: 0...400, digits: 0)
                    PropRow(layer: l, prop: .mask(m.id, .expansion), title: "Grow", range: -200...200, digits: 0)
                    PropRow(layer: l, prop: .mask(m.id, .x), title: "Mask X", range: -s.width...s.width, digits: 0)
                    PropRow(layer: l, prop: .mask(m.id, .y), title: "Mask Y", range: -s.height...s.height, digits: 0)
                    if m.shape != .path {
                        PropRow(layer: l, prop: .mask(m.id, .width), title: "Mask width", range: 0...(s.width * 2), initial: s.width * 0.6, digits: 0)
                        PropRow(layer: l, prop: .mask(m.id, .height), title: "Mask height", range: 0...(s.height * 2), initial: s.height * 0.6, digits: 0)
                    }
                    PropRow(layer: l, prop: .mask(m.id, .rotation), title: "Mask turn", range: -180...180, unit: "°")
                    PropRow(layer: l, prop: .mask(m.id, .opacity), title: "Mask opacity", range: 0...1, initial: 1, unit: "%", factor: 100, digits: 0)
                }
            }
        }
    }
    private func edit(_ l: inout Layer, _ id: UUID, _ f: (inout Mask) -> Void) { if let i = l.masks.firstIndex(where: { $0.id == id }) { f(&l.masks[i]) } }

    private func blending(_ l: Layer) -> some View {
        Section(title: "Blending and keying", startOpen: false) {
            Choice(items: BlendMode.allCases.map { ($0, $0.title) }, value: l.blend) { v in store.editLayer(l.id, "Blend \(v.title.lowercased())") { $0.blend = v } }
            Choice(items: [(Layer.Matte?.none, "No matte"), (.alpha, "Matte above"), (.alphaInverted, "Matte inverted"), (.luma, "Brightness matte"), (.lumaInverted, "Darkness matte")], value: l.matte) { v in store.editLayer(l.id, "Matte") { $0.matte = v } }
            Choice(items: [(KeySpec.Kind?.none, "No key"), (.chroma, "Colour key"), (.luma, "Brightness key")], value: l.key?.kind) { v in store.editLayer(l.id, "Key") { $0.key = v.map { KeySpec(kind: $0) } } }
            if let k = l.key {
                if k.kind == .chroma { RGBARow(title: "Colour to remove", value: k.color) { v in store.editLayer(l.id, "Key colour") { $0.key?.color = v } } }
                keyRow(l, "Tolerance", k.tolerance, \.tolerance); keyRow(l, "Softness", k.softness, \.softness)
                if k.kind == .chroma { keyRow(l, "Spill", k.spill, \.spill) }
            }
        }
    }
    private func keyRow(_ l: Layer, _ t: String, _ v: Double, _ p: WritableKeyPath<KeySpec, Double>) -> some View {
        ValueRow(title: t, value: v, range: 0...1, initial: 0.3, unit: "%", factor: 100, digits: 0) { n in store.liveLayer(l.id, t) { $0.key?[keyPath: p] = n } } done: { store.finishGesture() }
    }

    private func linking(_ l: Layer) -> some View {
        Section(title: "Parent", startOpen: false) {
            Menu {
                Button("None") { link(l, nil) }
                ForEach(store.layers.filter { $0.id != l.id && !store.comp.isAncestor(l.id, of: $0.id) }) { o in Button(o.name) { link(l, o.id) } }
            } label: { HStack { IconView(.parent, size: 18); Text(l.parent.flatMap { store.comp.layer($0)?.name } ?? "Not linked").font(Face.label); Spacer(); IconView(.down, size: 14) }.foregroundStyle(Ink.text).padding(.horizontal, 12).frame(height: 40).background(Ink.raised, in: Notched(cut: 6)) }
                .padding(.vertical, 6).accessibilityLabel("Parent layer")
        }
    }
    private func link(_ l: Layer, _ p: UUID?) { if !store.edit(p == nil ? "Unlink \(l.name)" : "Link \(l.name)", sound: .addLayer, { $0.setParent(l.id, to: p, at: store.time) }), l.parent != p { store.fail("That would make a loop of parents.") } }

    // MARK: Text and shape

    private func text(_ l: Layer, _ s: TextSpec) -> some View {
        Section(title: "Text") {
            Button { ui.sheet = .text } label: { HStack { Text(s.text).lineLimit(2).font(Face.body); Spacer(); Text("Edit").font(Face.label).foregroundStyle(Ink.markText) }.foregroundStyle(Ink.text).padding(12).background(Ink.raised, in: Notched(cut: 6)) }.buttonStyle(PressStyle())
            textRow(l, "Size", s.size, 8...600, 120, \.size); textRow(l, "Spacing", s.tracking, -30...120, 0, \.tracking); textRow(l, "Line height", s.lineSpacing, 0.5...3, 1, \.lineSpacing, 2)
            RGBARow(title: "Colour", value: s.color) { v in set(l) { $0.color = v } }
            Toggle(isOn: Binding(get: { s.gradientTo != nil }, set: { v in set(l) { $0.gradientTo = v ? RGBA(r: 0.96, g: 0.55, b: 0.2) : nil } })) { Text("Gradient").font(Face.label).foregroundStyle(Ink.soft) }.tint(Ink.markText).frame(minHeight: 44)
            if let g = s.gradientTo { RGBARow(title: "Second colour", value: g) { v in set(l) { $0.gradientTo = v } }; textRow(l, "Angle", s.gradientAngle, 0...360, 90, \.gradientAngle) }
            textRow(l, "Outline", s.strokeWidth, 0...60, 0, \.strokeWidth)
            if s.strokeWidth > 0 { RGBARow(title: "Outline colour", value: s.strokeColor) { v in set(l) { $0.strokeColor = v } } }
            textRow(l, "Shadow", s.shadowOpacity, 0...1, 0, \.shadowOpacity, 2)
            if s.shadowOpacity > 0 { textRow(l, "Shadow blur", s.shadowBlur, 0...80, 12, \.shadowBlur); textRow(l, "Shadow X", s.shadowX, -100...100, 0, \.shadowX); textRow(l, "Shadow Y", s.shadowY, -100...100, 8, \.shadowY) }
            textRow(l, "Thickness", s.extrude, 0...80, 0, \.extrude)
            if s.extrude > 0 { RGBARow(title: "Side colour", value: s.extrudeColor) { v in set(l) { $0.extrudeColor = v } }; textRow(l, "Side angle", s.extrudeAngle, 0...360, 45, \.extrudeAngle) }
        }
    }
    private func set(_ l: Layer, _ f: @escaping (inout TextSpec) -> Void) { store.editLayer(l.id, "Style text") { if case .text(var s) = $0.content { f(&s); $0.content = .text(s) } } }
    private func textRow(_ l: Layer, _ t: String, _ v: Double, _ r: ClosedRange<Double>, _ initial: Double, _ p: WritableKeyPath<TextSpec, Double>, _ digits: Int = 0) -> some View {
        ValueRow(title: t, value: v, range: r, initial: initial, digits: digits) { n in store.liveLayer(l.id, "Style text") { if case .text(var s) = $0.content { s[keyPath: p] = n; $0.content = .text(s) } } } done: { store.finishGesture() }
    }

    private func shape(_ l: Layer, _ s: ShapeSpec) -> some View {
        func set(_ f: @escaping (inout ShapeSpec) -> Void) { store.editLayer(l.id, "Change shape") { if case .shape(var s) = $0.content { f(&s); $0.content = .shape(s) } } }
        func row(_ t: String, _ v: Double, _ r: ClosedRange<Double>, _ i: Double, _ p: WritableKeyPath<ShapeSpec, Double>, _ d: Int = 0) -> some View {
            ValueRow(title: t, value: v, range: r, initial: i, digits: d) { n in store.liveLayer(l.id, "Change shape") { if case .shape(var s) = $0.content { s[keyPath: p] = n; $0.content = .shape(s) } } } done: { store.finishGesture() }
        }
        return Section(title: "Shape") {
            Choice(items: ShapeSpec.Kind.allCases.filter { $0 != .path }.map { ($0, $0.rawValue.capitalizedFirst) }, value: s.kind) { v in set { $0.kind = v } }
            row("Width", s.width, 2...2400, 400, \.width); if s.kind != .line { row("Height", s.height, 2...2400, 400, \.height) }
            if s.kind == .rectangle { row("Corners", s.corner, 0...600, 0, \.corner) }
            if s.kind == .polygon || s.kind == .star { Stepper(value: Binding(get: { s.sides }, set: { v in set { $0.sides = v } }), in: 3...24) { Text("\(s.sides) points").font(Face.label).foregroundStyle(Ink.soft) }.frame(minHeight: 44) }
            if s.kind == .star { row("Inner size", s.innerRadius, 0.05...1, 0.5, \.innerRadius, 2) }
            if let f = s.fill { RGBARow(title: s.kind == .line ? "Colour" : "Fill", value: f) { v in set { $0.fill = v } } }
            Toggle(isOn: Binding(get: { s.stroke != nil }, set: { v in set { $0.stroke = v ? .white : nil } })) { Text("Outline").font(Face.label).foregroundStyle(Ink.soft) }.tint(Ink.markText).frame(minHeight: 44)
            if let k = s.stroke { RGBARow(title: "Outline colour", value: k) { v in set { $0.stroke = v } } }
            if s.stroke != nil || s.kind == .line { row("Line width", s.strokeWidth, 0...120, 8, \.strokeWidth) }
        }
    }
}

/// Colour looks from .cube files.
struct LookSection: View {
    var layer: Layer
    @EnvironmentObject var store: EditorStore
    @State private var choosing = false
    var body: some View {
        if ![.null, .adjustment].contains(layer.content) {
            Section(title: "Colour look", startOpen: layer.look != nil) {
                if let k = layer.look {
                    ValueRow(title: k.name, value: k.amount, range: 0...1, initial: 1, unit: "%", factor: 100, digits: 0) { v in store.liveLayer(layer.id, "Colour look") { $0.look?.amount = v } } done: { store.finishGesture() }
                }
                HStack {
                    Button(layer.look == nil ? "Import a .cube file" : "Change") { choosing = true }.buttonStyle(ChipStyle())
                    if layer.look != nil { Button("Remove") { store.editLayer(layer.id, "Remove colour look") { $0.look = nil } }.buttonStyle(ChipStyle()) }
                    Spacer()
                }.padding(.horizontal, 12)
            }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.data]) { r in
                do {
                    let u = try r.get(), ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
                    _ = try ColorLook.read(u)
                    let name = UUID().uuidString + ".cube"
                    try FileManager.default.copyItem(at: u, to: store.media.folder.appendingPathComponent(name))
                    store.editLayer(layer.id, "Colour look", sound: .effect) { $0.look = Look(file: name, name: String(u.deletingPathExtension().lastPathComponent.prefix(40))) }
                } catch { store.fail(error.localizedDescription) }
            }
        }
    }
}

struct EffectRows: View {
    @EnvironmentObject var store: EditorStore
    var layer: Layer, effect: EffectInstance
    @State private var open = true
    var body: some View {
        if let d = EffectLibrary.byID[effect.effect] {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Button { animate(Motion.panel) { open.toggle() } } label: { HStack(spacing: 6) { IconView(.down, size: 13).rotationEffect(.degrees(open ? 0 : -90)); Text(d.title).font(Face.label) }.foregroundStyle(effect.enabled ? Ink.text : Ink.faint).frame(maxWidth: .infinity, minHeight: 40, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(PressStyle())
                    if layer.graph == nil, layer.effects.count > 1 { IconButton(.down, "Move \(d.title) later", size: 15) { move(1) }; IconButton(.down, "Move \(d.title) earlier", size: 15) { move(-1) }.rotationEffect(.degrees(180)) }
                    IconButton(effect.enabled ? .eye : .eyeOff, effect.enabled ? "Turn \(d.title) off" : "Turn \(d.title) on", size: 17) { store.editLayer(layer.id, effect.enabled ? "\(d.title) off" : "\(d.title) on") { l in if let i = l.effects.firstIndex(where: { $0.id == effect.id }) { l.effects[i].enabled.toggle() }; l.graph?.setEffect(effect.id) { $0.enabled.toggle() } } }
                    IconButton(.delete, "Remove \(d.title)", size: 17) { animate(Motion.panel) { _ = store.editLayer(layer.id, "Remove \(d.title)", sound: .menuClose) { l in l.effects.removeAll { $0.id == effect.id }; if let n = l.graph?.nodes.first(where: { if case .effect(let e) = $0.kind { return e.id == effect.id } else { return false } }) { l.graph?.remove(n.id) } } } }
                }
                if open {
                    ForEach(d.params) { p in
                        let whole = p.range.upperBound - p.range.lowerBound >= 60
                        PropRow(layer: layer, prop: .effect(effect.id, p.key), title: p.title.replacingOccurrences(of: "?", with: ""), range: p.range, initial: p.initial, unit: p.kind == .angle ? "°" : "", digits: whole ? 0 : 2, hue: p.kind == .hue)
                    }
                }
            }
            .padding(.leading, 6).overlay(alignment: .leading) { Rectangle().fill(effect.enabled ? Ink.mark : Ink.line).frame(width: 2) }.padding(.bottom, 8)
        }
    }
    private func move(_ n: Int) { store.editLayer(layer.id, "Reorder effects") { l in guard let i = l.effects.firstIndex(where: { $0.id == effect.id }), l.effects.indices.contains(i + n) else { return }; l.effects.swapAt(i, i + n) } }
}

struct ChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Face.label).foregroundStyle(Ink.text).padding(.horizontal, 11).frame(height: 32).background(configuration.isPressed ? Ink.pressed : Ink.raised, in: Notched(cut: 5)).frame(minHeight: 44).contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { if $1 { Sounds.shared.play(.tap) } }
    }
}

extension PathPoint {
    /// Handles along the line between each point's neighbours, which makes a smooth closed curve.
    static func rounded(_ p: [PathPoint]) -> [PathPoint] {
        guard p.count > 2 else { return p }
        return p.indices.map { i in
            let a = p[(i + p.count - 1) % p.count].p, b = p[(i + 1) % p.count].p, d = Point(x: (b.x - a.x) / 6, y: (b.y - a.y) / 6)
            return PathPoint(p: p[i].p, handleIn: Point(x: -d.x, y: -d.y), handleOut: d)
        }
    }
}
extension Icon { static let move = Icon.crop }

struct SpeedPreset {
    var name: String, points: [(Double, Double)]
    static let all = [
        SpeedPreset(name: "Steady", points: [(0, 1)]), SpeedPreset(name: "Montage", points: [(0, 0.7), (0.3, 5), (0.45, 0.4), (0.75, 3.5), (1, 0.8)]),
        SpeedPreset(name: "Hero", points: [(0, 1.2), (0.35, 3.8), (0.5, 0.3), (0.7, 0.3), (1, 2)]), SpeedPreset(name: "Bullet", points: [(0, 4), (0.32, 4), (0.42, 0.2), (0.62, 0.2), (0.72, 4), (1, 4)]),
        SpeedPreset(name: "Jump cut", points: [(0, 0.6), (0.48, 6), (0.52, 6), (1, 0.6)]), SpeedPreset(name: "Flash in", points: [(0, 6), (0.45, 1), (1, 1)]), SpeedPreset(name: "Flash out", points: [(0, 1), (0.55, 1), (1, 6)]),
    ]
    func curve(inset: Double, duration: Double) -> Animated { points.count == 1 ? Animated(points[0].1) : Animated(1, keys: points.map { Keyframe(time: inset + $0.0 * duration, value: $0.1) }) }
}

// MARK: Effects

struct UserPreset: Codable, Identifiable, Hashable { var id = UUID(); var name: String; var collection = "My presets"; var effects: [EffectInstance]; var transform: Transform?; var length: Double }

@MainActor final class PresetStore: ObservableObject {
    static let shared = PresetStore()
    @Published private(set) var all: [UserPreset] = []
    private let url: URL
    init(url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("presets.json")) { self.url = url; all = (try? JSONDecoder().decode([UserPreset].self, from: Data(contentsOf: url))) ?? [] }
    func add(_ p: UserPreset) throws { all.insert(p, at: 0); try save() }
    func remove(_ id: UUID) throws { all.removeAll { $0.id == id }; try save() }
    private func save() throws { try JSONEncoder().encode(all).write(to: url, options: .atomic) }
    func file(_ p: UserPreset) throws -> URL { let u = FileManager.default.temporaryDirectory.appendingPathComponent(p.name.fileName + ".armaturepreset"); try JSONEncoder().encode(p).write(to: u, options: .atomic); return u }
    /// Keyframes move with the clip: they start at its beginning and stretch to its length.
    static func apply(_ p: UserPreset, to l: inout Layer) {
        let k = p.length > 0 ? l.duration / p.length : 1, inset = l.inset
        func fit(_ a: Animated) -> Animated { Animated(a.base, keys: a.keys.map { var q = $0; q.id = UUID(); q.time = inset + q.time * k; return q }) }
        l.effects += p.effects.map { EffectInstance(effect: $0.effect, enabled: $0.enabled, values: $0.values.mapValues(fit)) }
        if let t = p.transform { for q in Prop.transform { var from = Layer(name: "", content: .null); from.transform = t; if let a = from[q], a.isAnimated { l[q] = fit(a) } } }
    }
    static func make(_ name: String, _ collection: String, from l: Layer) -> UserPreset {
        func rel(_ a: Animated) -> Animated { Animated(a.base, keys: a.keys.map { var q = $0; q.time -= l.inset; return q }) }
        var t: Transform?
        if Prop.transform.contains(where: { l[$0]?.isAnimated == true }) { var c = l; for q in Prop.transform { c[q] = rel(l[q]!) }; t = c.transform }
        return UserPreset(name: name, collection: collection, effects: (l.graph?.effects ?? l.effects).map { e in var e = e; e.values = e.values.mapValues(rel); return e }, transform: t, length: l.duration)
    }
}
extension Notification.Name { static let savePreset = Notification.Name("savePreset") }

struct EffectsPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var settings: Settings
    @StateObject private var presets = PresetStore.shared
    enum Shelf: Hashable { case all, favourites, recent, presets, category(EffectCategory) }
    @State private var shelf = Shelf.all
    @State private var text = ""
    @State private var saving: UUID?
    @State private var name = ""
    @State private var collection = "My presets"
    @State private var importing = false
    @State private var share: URL?

    private var shown: [EffectDef] {
        if !text.isEmpty { return EffectLibrary.search(text) }
        switch shelf {
        case .all: return EffectLibrary.all
        case .favourites: return EffectLibrary.all.filter { settings.favourites.contains($0.id) }
        case .recent: return settings.recent.compactMap { EffectLibrary.byID[$0] }
        case .category(let c): return EffectLibrary.inCategory(c)
        case .presets: return []
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            DissolveField(prompt: "Search \(EffectLibrary.all.count) effects", text: $text).padding(.horizontal, 10).padding(.top, 8).accessibilityIdentifier("effect-search")
            Choice(items: [(Shelf.all, "All"), (.favourites, "Favourites"), (.recent, "Recent"), (.presets, "Presets")] + EffectCategory.allCases.map { (.category($0), $0.title) }, value: shelf) { shelf = $0 }.padding(.horizontal, 10)
            ScrollView {
                if shelf == .presets && text.isEmpty { shelfOfPresets } else if shown.isEmpty {
                    Hint(icon: .search, title: text.isEmpty ? "Nothing here yet" : "No effect called that", text: text.isEmpty ? "Tap the star on an effect to keep it here." : "Try a word like blur, light or shake.").frame(minHeight: 180)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 150), spacing: 8)], spacing: 10) {
                        ForEach(shown) { d in
                            EffectTile(def: d, star: settings.favourites.contains(d.id)) { if store.selection.isEmpty { store.fail("Select a layer, then choose an effect.") } else { animate(Motion.land) { store.addEffect(d) }; settings.used(d.id) } } onStar: { if settings.favourites.remove(d.id) == nil { settings.favourites.insert(d.id) } }
                        }
                    }.padding(10).padding(.bottom, 70)
                }
            }
        }
        .shakes(store.failures)
        .onReceive(NotificationCenter.default.publisher(for: .showEffects)) { if let c = $0.object as? EffectCategory { animate(Motion.panel) { shelf = .category(c) } } }
        .onReceive(NotificationCenter.default.publisher(for: .savePreset)) { saving = $0.object as? UUID; name = "" }
        .alert("Save preset", isPresented: Binding(get: { saving != nil }, set: { if !$0 { saving = nil } })) {
            TextField("Name", text: $name); TextField("Collection", text: $collection)
            Button("Save") { if let l = saving.flatMap({ store.comp.layer($0) }) { keep(PresetStore.make(name.isEmpty ? l.name : name, collection.isEmpty ? "My presets" : collection, from: l)); shelf = .presets } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Saves the effects and keyframes of the selected layer.") }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data]) { r in
            do { let u = try r.get(), ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }; keep(try UserPreset.read(Data(contentsOf: u, options: .mappedIfSafe))) } catch { store.fail("This file is not an Armature preset.") }
        }
        .sheet(item: Binding(get: { share.map(Shared.init) }, set: { share = $0?.url })) { ShareSheet(items: [$0.url]) }
    }
    private func keep(_ p: UserPreset) { do { try presets.add(p); Sounds.shared.play(.save) } catch { store.fail("The preset could not be saved. \(error.localizedDescription)") } }

    private var shelfOfPresets: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack { Button("Save from selection") { if let l = store.selected { saving = l.id; name = "" } else { store.fail("Select the layer whose look you want to save.") } }.buttonStyle(ChipStyle()); Button("Import file") { importing = true }.buttonStyle(ChipStyle()) }
            ForEach(Dictionary(grouping: BuiltInPresets.all + presets.all, by: \.collection).sorted { $0.key < $1.key }, id: \.key) { group, items in
                Text(group).font(Face.heading).foregroundStyle(Ink.text).padding(.top, 8)
                ForEach(items) { p in
                    HStack {
                        Button { if let l = store.selected { store.editLayer(l.id, "Apply \(p.name)", sound: .effect) { PresetStore.apply(p, to: &$0) } } else { store.fail("Select a layer, then choose a preset.") } } label: {
                            VStack(alignment: .leading, spacing: 2) { Text(p.name).font(Face.label).foregroundStyle(Ink.text); Text(p.effects.compactMap { EffectLibrary.byID[$0.effect]?.title }.joined(separator: ", ")).font(Face.small).foregroundStyle(Ink.faint).lineLimit(1) }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(PressStyle())
                        IconButton(.export, "Share \(p.name)", size: 17) { do { share = try presets.file(p) } catch { store.fail(error.localizedDescription) } }
                        if presets.all.contains(p) { IconButton(.delete, "Delete \(p.name)", size: 17) { try? presets.remove(p.id) } }
                    }
                }
            }
        }.padding(10).padding(.bottom, 70).frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct Shared: Identifiable { var url: URL; var id: URL { url } }
struct ShareSheet: UIViewControllerRepresentable { var items: [Any]; func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }; func updateUIViewController(_ v: UIActivityViewController, context: Context) {} }

enum BuiltInPresets {
    private static func e(_ id: String, _ v: [String: Double] = [:], _ keys: [String: [(Double, Double)]] = [:]) -> EffectInstance {
        var i = EffectLibrary.byID[id]!.instance(v)
        for (k, p) in keys { i.values[k] = Animated(p[0].1, keys: p.map { Keyframe(time: $0.0, value: $0.1) }) }
        return i
    }
    private static func p(_ n: String, _ c: String, _ fx: [EffectInstance], _ move: ((inout Transform) -> Void)? = nil) -> UserPreset { var t: Transform?; if let move { var x = Transform(); move(&x); t = x }; return UserPreset(name: n, collection: c, effects: fx, transform: t, length: 1) }
    private static func k(_ v: (Double, Double)...) -> Animated { Animated(v[0].1, keys: v.map { Keyframe(time: $0.0, value: $0.1) }) }
    static let all: [UserPreset] = [
        p("Blockbuster", "Looks", [e("tealOrange", ["amount": 0.75]), e("vignetteShape", ["amount": 0.45]), e("filmGrain", ["amount": 0.12]), e("letterbox")]),
        p("Night city", "Looks", [e("splitTone", ["shadow hue": 0.55, "highlight hue": 0.95, "amount": 0.5]), e("glow", ["amount": 0.8]), e("halation", ["amount": 0.7])]),
        p("Sunday morning", "Looks", [e("fadedFilm", ["fade": 0.4, "warmth": 0.7]), e("softFocus", ["radius": 18, "mix": 0.3]), e("lightLeak", ["amount": 0.5])]),
        p("Silver screen", "Looks", [e("noir"), e("filmGrain", ["amount": 0.35]), e("vignetteShape", ["amount": 0.7])]),
        p("Home video", "Looks", [e("vhs"), e("primary", ["saturation": 0.4, "contrast": -0.1]), e("crt", ["curve": 0.2, "mask": 0.2])]),
        p("Harsh sun", "Looks", [e("bleachBypass"), e("primary", ["exposure": 0.3, "highlights": 0.3, "temperature": 0.3]), e("bloom", ["amount": 0.5])]),
        p("Beat hit", "Moves", [e("lensSplit", [:], ["amount": [(0, 1.6), (0.4, 0)]]), e("zoomBlur", [:], ["amount": [(0, 0.6), (0.35, 0)]])]),
        p("Impact shake", "Moves", [e("shake", ["speed": 5], ["amount": [(0, 0.9), (0.5, 0)]]), e("motionBlurDir", [:], ["amount": [(0, 0.8), (0.3, 0)]])]),
        p("Glitch in", "Moves", [e("glitchReveal", [:], ["progress": [(0, 0), (0.35, 1)]]), e("rgbSplit", [:], ["amount": [(0, 1.8), (0.5, 0)]])]),
        p("Burn in", "Moves", [e("burnReveal", [:], ["progress": [(0, 0), (0.6, 1)]])]), p("Ink in", "Moves", [e("inkReveal", [:], ["progress": [(0, 0), (0.7, 1)]])]),
        p("Whip in", "Moves", [e("whipIn", [:], ["progress": [(0, 0), (0.35, 1)]])]), p("Zoom in", "Moves", [e("zoomIn", [:], ["progress": [(0, 0), (0.35, 1)]])]),
        p("Slow push", "Moves", []) { $0.scaleX = k((0, 1), (1, 1.18)); $0.scaleY = k((0, 1), (1, 1.18)) },
        p("Spin in", "Moves", [e("spinBlur", [:], ["angle": [(0, 70), (0.4, 0)]])]) { $0.rotation = k((0, -90), (0.4, 0)); $0.opacity = k((0, 0), (0.15, 1)) },
        p("Card flip", "Moves", []) { $0.rotationY = k((0, 90), (0.4, 0)) },
        p("Fade in and out", "Moves", []) { $0.opacity = k((0, 0), (0.15, 1), (0.85, 1), (1, 0)) },
    ]
}

/// The effect running on a small picture. Moving effects move; still ones sweep from nothing to their normal strength.
struct EffectTile: View {
    var def: EffectDef, star: Bool, add: () -> Void, onStar: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var frames: [CGImage] = []
    @State private var n = 0
    var body: some View {
        Button(action: add) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    Rectangle().fill(Ink.well)
                    if !frames.isEmpty { TimelineView(.animation(minimumInterval: 1 / 12, paused: reduce || frames.count < 2)) { t in Image(decorative: frames[reduce ? frames.count - 1 : Int(t.date.timeIntervalSinceReferenceDate * 12) % frames.count], scale: 1).resizable().aspectRatio(contentMode: .fill) }.transition(.opacity) }
                }
                .aspectRatio(1.35, contentMode: .fit).clipShape(Notched(cut: 7))
                .overlay(alignment: .topLeading) { IconView(.star, size: 15, filled: star).foregroundStyle(star ? Ink.mark : .white).shadow(color: .black.opacity(0.7), radius: 2).frame(width: 34, height: 34).contentShape(Rectangle()).onTapGesture(perform: onStar).accessibilityLabel(star ? "Remove from favourites" : "Add to favourites").accessibilityAddTraits(.isButton) }
                Text(def.title).font(Face.small).foregroundStyle(Ink.text).lineLimit(2, reservesSpace: true).multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(PressStyle(sound: nil)).draggable(def.id).accessibilityLabel(def.title).accessibilityIdentifier("effect-\(def.id)")
        .task(id: def.id) {
            // One frame of every tile comes before the movement of any.
            if let s = await EffectPreviews.shared.still(def) { withAnimation(.easeOut(duration: 0.25)) { frames = [s] } }
            let f = await EffectPreviews.shared.frames(def)
            if !f.isEmpty, !Task.isCancelled { frames = f }
        }
    }
}

actor EffectPreviews {
    static let shared = EffectPreviews()
    private var made: [String: [CGImage]] = [:]
    private let source: CIImage = EffectPreviews.scene(0)
    func frames(_ d: EffectDef) -> [CGImage] {
        if let f = made[d.id] { return f }
        let count = d.moves || d.usesTime || d.category == .reveal ? 18 : 1
        let out = (0..<count).compactMap { Task.isCancelled ? nil : draw(d, $0) }
        if out.count == count { made[d.id] = out }
        return out
    }
    func still(_ d: EffectDef) -> CGImage? { made[d.id]?.first ?? (Task.isCancelled ? nil : draw(d, 6)) }
    private func draw(_ d: EffectDef, _ i: Int) -> CGImage? {
        let r = CGRect(x: 0, y: 0, width: 162, height: 120)
        var v = Dictionary(uniqueKeysWithValues: d.params.map { ($0.key, $0.initial) })
        if d.category == .reveal { v["progress"] = min(1, Double(i) / 13) }
        let t = Double(i) / 12, img = d.usesTime ? Self.scene(t) : source
        return GPU.cgImage(d.apply(EffectInput(image: img, rect: r, time: t + 0.4, unit: 0.22, values: v, sample: { Self.scene(t + $0) })).composited(over: CIImage(color: .black).cropped(to: r)).cropped(to: r), r)
    }
    /// A small landscape with a figure: skin tones, a bright sun, dark and fine parts, so every kind of effect has something to work on.
    static func scene(_ t: Double) -> CIImage {
        let f = UIGraphicsImageRendererFormat(); f.scale = 1; f.opaque = true
        let ui = UIGraphicsImageRenderer(size: CGSize(width: 162, height: 120), format: f).image { x in
            let c = x.cgContext, sky = CGGradient(colorsSpace: GPU.sRGB, colors: [CGColor(srgbRed: 0.24, green: 0.42, blue: 0.5, alpha: 1), CGColor(srgbRed: 0.95, green: 0.74, blue: 0.5, alpha: 1)] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: 84), options: .drawsAfterEndLocation)
            c.setFillColor(CGColor(srgbRed: 1, green: 0.97, blue: 0.86, alpha: 1)); c.fillEllipse(in: CGRect(x: 112, y: 22, width: 25, height: 25))
            func hill(_ y: Double, _ h: Double, _ k: Double, _ col: CGColor) { c.beginPath(); c.move(to: CGPoint(x: 0, y: 120)); for x in stride(from: 0.0, through: 162, by: 3) { c.addLine(to: CGPoint(x: x, y: y - sin(x * k) * h - sin(x * k * 2.7 + 1) * h * 0.4)) }; c.addLine(to: CGPoint(x: 162, y: 120)); c.setFillColor(col); c.fillPath() }
            hill(78, 9, 0.045, CGColor(srgbRed: 0.33, green: 0.42, blue: 0.42, alpha: 1)); hill(95, 6, 0.06, CGColor(srgbRed: 0.17, green: 0.26, blue: 0.24, alpha: 1))
            let px = 58 + sin(t * 3) * 14
            c.setFillColor(CGColor(srgbRed: 0.75, green: 0.24, blue: 0.18, alpha: 1)); c.addPath(CGPath(roundedRect: CGRect(x: px - 15, y: 68, width: 30, height: 52), cornerWidth: 11, cornerHeight: 11, transform: nil)); c.fillPath()
            c.setFillColor(CGColor(srgbRed: 0.88, green: 0.66, blue: 0.53, alpha: 1)); c.fillEllipse(in: CGRect(x: px - 11, y: 42, width: 22, height: 27))
            c.setFillColor(CGColor(srgbRed: 0.13, green: 0.09, blue: 0.08, alpha: 1)); c.addArc(center: CGPoint(x: px, y: 52), radius: 13, startAngle: .pi, endAngle: 0, clockwise: false); c.fillPath()
        }
        return CIImage(cgImage: ui.cgImage!)
    }
}

// MARK: Media, layers, history

struct MediaPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @State private var replacing = false
    var body: some View {
        if store.project.media.isEmpty { Hint(icon: .media, title: "No media yet", text: "Use the yellow button to bring in videos, pictures and sounds.") } else {
            ScrollView {
                if let l = store.selected, l.content != .null, l.content != .adjustment { Choice(items: [(false, "Add as a new layer"), (true, "Put in \(l.name)")], value: replacing) { replacing = $0 }.padding(.horizontal, 10) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 150), spacing: 8)], spacing: 10) {
                    ForEach(store.project.media.filter { $0.name != "" }) { m in MediaTile(ref: m, art: ui.art) { if replacing, let l = store.selected { if store.replace(l.id, with: m) { replacing = false } } else { place(m) } } }
                    ForEach(store.project.comps.filter { $0.id != store.project.root && !store.project.contains(store.compID, in: $0.id) }) { c in
                        Button { store.add(Layer(name: c.name, content: .comp(c.id), start: store.time, duration: max(0.5, c.duration))) } label: { VStack(alignment: .leading, spacing: 5) { ZStack { Rectangle().fill(Ink.raised); IconView(.nest, size: 26).foregroundStyle(Ink.soft) }.aspectRatio(1.35, contentMode: .fit).clipShape(Notched(cut: 7)); Text(c.name).font(Face.small).foregroundStyle(Ink.text).lineLimit(1) } }.buttonStyle(PressStyle(sound: nil))
                    }
                }.padding(10).padding(.bottom, 70)
            }
        }
    }
    private func place(_ m: MediaRef) {
        var l = Layer(name: m.name, content: .media(m.id), start: store.time, duration: m.kind == .image ? 4 : m.duration)
        if m.kind != .audio { let k = min(store.comp.width / m.width, store.comp.height / m.height); l.transform.scaleX = Animated(k); l.transform.scaleY = Animated(k) }
        store.add(l)
    }
}
private struct MediaTile: View {
    var ref: MediaRef; @ObservedObject var art: ClipArt; var add: () -> Void
    var body: some View {
        Button(action: add) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack { Rectangle().fill(Ink.raised); if ref.kind == .audio { IconView(.sound, size: 26).foregroundStyle(Ink.soft) } else if let f = art.frame(ref, 0) { Image(decorative: f, scale: 1).resizable().aspectRatio(contentMode: .fill) } }.aspectRatio(1.35, contentMode: .fit).clipShape(Notched(cut: 7))
                Text(ref.name).font(Face.small).foregroundStyle(Ink.text).lineLimit(1)
            }
        }.buttonStyle(PressStyle(sound: nil)).accessibilityLabel("Add \(ref.name)")
    }
}

struct LayersPanel: View {
    @EnvironmentObject var store: EditorStore
    @State private var renaming: UUID?
    @State private var name = ""
    /// Children sit under their parents.
    private var tree: [(Layer, Int)] {
        var out: [(Layer, Int)] = []
        func add(_ p: UUID?, _ d: Int) { for l in store.layers where l.parent == p || (p == nil && l.parent.map { store.comp.layer($0) == nil } == true) { if d < 20 { out.append((l, d)); add(l.id, d + 1) } } }
        add(nil, 0); return out
    }
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(tree, id: \.0.id) { l, d in
                    HStack(spacing: 8) {
                        Rectangle().fill(Ink.tape(l.color)).frame(width: 4, height: 26)
                        Text(l.name).font(Face.label).foregroundStyle(store.selection.contains(l.id) ? Ink.markText : Ink.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        IconButton(l.hidden ? .eyeOff : .eye, l.hidden ? "Show \(l.name)" : "Hide \(l.name)", size: 16) { store.edit(l.hidden ? "Show layer" : "Hide layer") { c in if let i = c.index(l.id) { c.layers[i].hidden.toggle() } } }
                    }
                    .padding(.leading, 10 + Double(d) * 14).frame(minHeight: 42).background(store.selection.contains(l.id) ? Ink.raised : .clear).contentShape(Rectangle())
                    .onTapGesture { store.select(l.id); Sounds.shared.play(.tap) }.onLongPressGesture { renaming = l.id; name = l.name }
                    .accessibilityElement(children: .contain).accessibilityLabel(l.name).accessibilityIdentifier("layer-\(l.name)")
                }
            }.padding(.vertical, 6).padding(.bottom, 70)
        }
        .overlay { if store.layers.isEmpty { Hint(icon: .layers, title: "No layers", text: "Everything you add shows up here, with linked layers under their parent.") } }
        .alert("Rename layer", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) { TextField("Name", text: $name); Button("Rename") { if let r = renaming, !name.isEmpty { let n = name; store.editLayer(r, "Rename layer") { $0.name = n } } }; Button("Cancel", role: .cancel) {} }
    }
}

struct HistoryPanel: View {
    @EnvironmentObject var store: EditorStore
    var body: some View {
        if store.past.isEmpty { Hint(icon: .history, title: "No changes yet", text: "Every change you or the assistant make is listed here and can be undone.") } else {
            ScrollView { LazyVStack(spacing: 2) { ForEach(store.past.reversed()) { s in
                HStack(spacing: 8) {
                    IconView(s.author == .assistant ? .assistant : .brush, size: 16).foregroundStyle(s.author == .assistant ? Ink.markText : Ink.faint)
                    Text(s.title).font(Face.label).foregroundStyle(Ink.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Undo to here") { animate(Motion.panel) { store.rewind(before: s.id) } }.font(Face.small).foregroundStyle(Ink.markText).frame(minHeight: 44)
                }.padding(.horizontal, 12)
            } }.padding(.bottom, 70) }
        }
    }
}

// MARK: Sound

struct SoundPanel: View {
    @EnvironmentObject var store: EditorStore
    var body: some View {
        if let l = store.selected, let ref = l.mediaID.flatMap({ store.project.mediaRef($0) }), ref.hasAudio {
            ScrollView {
                VStack(spacing: 0) {
                    VoiceRow()
                    Section(title: "Level") {
                        PropRow(layer: l, prop: .volume, title: "Volume", range: 0...2, initial: 1, unit: "%", factor: 100, digits: 0)
                        PropRow(layer: l, prop: .pan, title: "Balance", range: -1...1, unit: "%", factor: 100, digits: 0)
                        HStack { Button(l.muted ? "Unmute" : "Mute") { store.editLayer(l.id, l.muted ? "Unmute" : "Mute") { $0.muted.toggle() } }.buttonStyle(ChipStyle()); Button("Fade in and out") { store.editLayer(l.id, "Fade sound") { let a = $0.inset, b = a + $0.duration, f = min(0.6, $0.duration / 3), v = $0.volume.at(a + $0.duration / 2); $0.volume = Animated(v, keys: [.init(time: a, value: 0), .init(time: a + f, value: v), .init(time: b - f, value: v), .init(time: b, value: 0)]) } }.buttonStyle(ChipStyle()); Button("Find beats") { Task { await AITools.findBeats(l, store) } }.buttonStyle(ChipStyle()); Spacer() }
                    }
                    Section(title: "Voice over music") {
                        HStack { Button("Lower other sounds while this speaks") { Task { await AITools.duck(l, store) } }.buttonStyle(ChipStyle()); Spacer() }.padding(.horizontal, 12)
                    }
                    Section(title: "Clean up") { row(l, "Less noise", l.audio.denoise, 0...1, \.denoise); row(l, "Clear voice", l.audio.voice, 0...1, \.voice) }
                    Section(title: "Equaliser") { ForEach(Array(["60 Hz", "230 Hz", "910 Hz", "3.6 kHz", "14 kHz"].enumerated()), id: \.offset) { i, n in ValueRow(title: n, value: l.audio.eq[i], range: -18...18, unit: " dB", digits: 0) { v in store.liveLayer(l.id, "Equaliser") { $0.audio.eq[i] = v } } done: { store.finishGesture() } } }
                    Section(title: "Space and pitch") {
                        row(l, "Reverb", l.audio.reverb, 0...1, \.reverb); row(l, "Echo", l.audio.echo, 0...1, \.echo)
                        if l.audio.echo > 0 { ValueRow(title: "Echo time", value: l.audio.echoTime, range: 0.05...1, initial: 0.3, unit: " s", digits: 2) { v in store.liveLayer(l.id, "Echo time") { $0.audio.echoTime = v } } done: { store.finishGesture() } }
                        ValueRow(title: "Pitch", value: l.audio.pitch, range: -12...12, unit: " st", digits: 0) { v in store.liveLayer(l.id, "Pitch") { $0.audio.pitch = v.rounded() } } done: { store.finishGesture() }
                        Toggle(isOn: Binding(get: { l.audio.keepPitch }, set: { v in store.editLayer(l.id, "Keep pitch") { $0.audio.keepPitch = v } })) { Text("Keep pitch when speed changes").font(Face.label).foregroundStyle(Ink.soft) }.tint(Ink.markText).frame(minHeight: 44)
                    }
                }.padding(.bottom, 70)
            }
        } else { VStack(spacing: 0) { VoiceRow(); Hint(icon: .sound, title: "No sound selected", text: "Select a clip with sound to change its level, clean it up or find its beats.") } }
    }
    private func row(_ l: Layer, _ t: String, _ v: Double, _ r: ClosedRange<Double>, _ p: WritableKeyPath<AudioFX, Double>) -> some View { ValueRow(title: t, value: v, range: r, unit: "%", factor: 100, digits: 0) { n in store.liveLayer(l.id, t) { $0.audio[keyPath: p] = n } } done: { store.finishGesture() } }
}

// MARK: Curves

struct CurvesPanel: View {
    @EnvironmentObject var store: EditorStore
    @State private var from: Keyframe?
    @State private var handle: Ease?
    var body: some View {
        if let l = store.selected, let p = store.focus ?? l.animatedProps.first, let a = l[p], a.isAnimated {
            VStack(spacing: 0) {
                HStack { Menu { ForEach(l.animatedProps, id: \.self) { q in Button(q.title(in: l)) { store.focus = q } } } label: { HStack(spacing: 5) { Text(p.title(in: l)).font(Face.heading); IconView(.down, size: 13) }.foregroundStyle(Ink.text).frame(minHeight: 40) }; Spacer(); Text(String(format: "%.2f", a.at(l.contentTime(store.time)))).font(Face.number).foregroundStyle(Ink.soft) }.padding(.horizontal, 12)
                plot(l, p, a)
                if let k = a.keys.first(where: { store.keySelection.contains($0.id) }) {
                    ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) {
                        ForEach(Ease.presets, id: \.name) { e in Button { store.editLayer(l.id, "\(e.name) curve", sound: .keyframe) { $0[p]?.update(k.id) { $0.ease = e.ease; $0.hold = false } } } label: { EaseGlyph(ease: e.ease, name: e.name, on: k.ease == e.ease && !k.hold) }.buttonStyle(PressStyle(sound: nil)) }
                        Button(k.hold ? "Holding" : "Hold") { store.editLayer(l.id, "Hold keyframe") { $0[p]?.update(k.id) { $0.hold.toggle() } } }.buttonStyle(ChipStyle())
                        Button("Delete key") { store.editLayer(l.id, "Remove keyframe") { $0[p]?.removeKey(k.id) } }.buttonStyle(ChipStyle())
                    }.padding(.horizontal, 10) }.frame(height: 62)
                } else { Text("Tap a point to shape the curve after it.").font(Face.small).foregroundStyle(Ink.faint).frame(height: 40) }
            }
        } else { Hint(icon: .curves, title: "No curve to show", text: "Add two keyframes to a value, then shape the movement between them here.") }
    }

    private func plot(_ l: Layer, _ p: Prop, _ a: Animated) -> some View {
        GeometryReader { g in
            let t0 = min(l.inset, a.keys.first!.time), t1 = max(l.inset + l.duration, a.keys.last!.time), n = 200
            let v = (0...n).map { a.at(t0 + (t1 - t0) * Double($0) / Double(n)) }, lo = v.min()!, hi = v.max()!, pad = max((hi - lo) * 0.18, abs(hi) * 0.02 + 0.01), low = lo - pad, high = hi + pad
            let x = { (t: Double) in 14 + (t - t0) / max(1e-6, t1 - t0) * (g.size.width - 28) }, y = { (q: Double) in g.size.height - (q - low) / (high - low) * g.size.height }
            ZStack {
                Canvas { c, s in
                    for i in 0...4 { c.fill(Path(CGRect(x: 0, y: s.height * Double(i) / 4, width: s.width, height: 0.5)), with: .color(Ink.line)) }
                    c.stroke(Path { q in q.addLines(v.enumerated().map { CGPoint(x: x(t0 + (t1 - t0) * Double($0) / Double(n)), y: y($1)) }) }, with: .color(Ink.text), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                    let now = x(l.contentTime(store.time)); c.fill(Path(CGRect(x: now, y: 0, width: 1.5, height: s.height)), with: .color(Ink.playhead))
                }.accessibilityHidden(true)
                ForEach(Array(a.keys.enumerated()), id: \.element.id) { i, k in
                    if store.keySelection.contains(k.id), i + 1 < a.keys.count, !k.hold {
                        let m = a.keys[i + 1], w = x(m.time) - x(k.time), h = y(m.value) - y(k.value)
                        // A flat segment still needs handles that can be reached.
                        let tall = abs(h) < 24 ? (h < 0 ? -24.0 : 24.0) : h
                        ForEach([0, 1], id: \.self) { e in
                            let q = e == 0 ? CGPoint(x: x(k.time) + k.ease.x1 * w, y: y(k.value) + k.ease.y1 * tall) : CGPoint(x: x(k.time) + k.ease.x2 * w, y: y(k.value) + k.ease.y2 * tall), o = e == 0 ? CGPoint(x: x(k.time), y: y(k.value)) : CGPoint(x: x(m.time), y: y(m.value))
                            Path { r in r.move(to: o); r.addLine(to: q) }.stroke(Ink.markText, lineWidth: 1).allowsHitTesting(false)
                            Circle().fill(Ink.mark).frame(width: 13, height: 13).frame(width: 40, height: 40).contentShape(Circle()).position(q)
                                .highPriorityGesture(DragGesture(minimumDistance: 1).onChanged { d in
                                    if handle == nil { handle = k.ease }
                                    let dx = d.translation.width / max(1, w), dy = d.translation.height / tall
                                    store.liveLayer(l.id, "Shape curve") { $0[p]?.update(k.id) { q in if e == 0 { q.ease.x1 = min(1, max(0, handle!.x1 + dx)); q.ease.y1 = handle!.y1 + dy } else { q.ease.x2 = min(1, max(0, handle!.x2 + dx)); q.ease.y2 = handle!.y2 + dy } } }
                                }.onEnded { _ in handle = nil; store.finishGesture() }).accessibilityLabel(e == 0 ? "Outgoing handle" : "Incoming handle")
                        }
                    }
                    KeyMark(on: store.keySelection.contains(k.id)).frame(width: 40, height: 40).contentShape(Rectangle()).position(x: x(k.time), y: y(k.value))
                        .onTapGesture { animate(Motion.land) { store.focus = p; store.keySelection = [k.id] }; Sounds.shared.play(.keyframe) }
                        .gesture(DragGesture(minimumDistance: 3).onChanged { d in
                            if from == nil { from = k; store.focus = p; store.keySelection = [k.id] }
                            let t = store.snapped(from!.time + d.translation.width / (g.size.width - 28) * (t1 - t0)), v = from!.value - d.translation.height / g.size.height * (high - low)
                            store.liveLayer(l.id, "Move keyframe") { $0[p]?.update(k.id) { $0.time = t; $0.value = v } }
                        }.onEnded { _ in from = nil; store.finishGesture() }).accessibilityLabel("Keyframe \(i + 1)")
                }
            }
        }.background(Ink.well).clipped()
    }
}
private struct EaseGlyph: View {
    var ease: Ease, name: String, on: Bool
    var body: some View {
        VStack(spacing: 2) {
            Canvas { c, s in c.stroke(Path { p in p.addLines((0...24).map { let u = Double($0) / 24; return CGPoint(x: 3 + u * (s.width - 6), y: s.height - 7 - ease.value(u) * (s.height - 14)) }) }, with: .foreground, lineWidth: 2) }.frame(width: 44, height: 32)
            Text(name).font(Face.small)
        }.foregroundStyle(on ? Ink.onMark : Ink.text).padding(.horizontal, 5).padding(.vertical, 3).background(on ? Ink.mark : Ink.raised, in: Notched(cut: 5))
    }
}

// MARK: Nodes

struct NodesPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @State private var pan = CGSize.zero
    @State private var panned = CGSize.zero
    @State private var zoom = 1.0
    @State private var zoomed = 1.0
    @State private var grab: (UUID, Double, Double)?
    @State private var wire: (from: UUID, to: CGPoint)?
    private let size = CGSize(width: 132, height: 54)
    var body: some View {
        if let l = store.selected, let g = l.graph {
            VStack(spacing: 0) {
                HStack(spacing: 2) {
                    Menu { ForEach(EffectCategory.allCases) { c in Menu(c.title) { ForEach(EffectLibrary.inCategory(c)) { d in Button(d.title) { store.addEffect(d) } } } } } label: { chip(.effects, "Effect") }
                    Menu { ForEach(BlendMode.allCases) { m in Button(m.title) { add(l, .merge(m, amount: 1)) } } } label: { chip(.blend, "Merge") }
                    Menu { ForEach(store.layers.filter { $0.id != l.id }) { o in Button(o.name) { add(l, .layer(o.id)) } } } label: { chip(.layers, "Layer") }
                    Button { add(l, .matte) } label: { chip(.mask, "Matte") }.buttonStyle(PressStyle())
                    Spacer()
                    if let n = ui.node { IconButton(.delete, "Delete node", size: 18) { store.editLayer(l.id, "Delete node", sound: .menuClose) { $0.graph?.remove(n) }; ui.node = nil } }
                }.padding(.horizontal, 6)
                GeometryReader { r in
                    ZStack(alignment: .topLeading) {
                        Rectangle().fill(Ink.well).contentShape(Rectangle()).onTapGesture { ui.node = nil }
                            .gesture(DragGesture().onChanged { pan = CGSize(width: panned.width + $0.translation.width, height: panned.height + $0.translation.height) }.onEnded { _ in panned = pan })
                        Canvas { c, s in
                            let step = 24 * zoom
                            for x in stride(from: pan.width.truncatingRemainder(dividingBy: step), to: s.width, by: step) { for y in stride(from: pan.height.truncatingRemainder(dividingBy: step), to: s.height, by: step) { c.fill(Path(CGRect(x: x, y: y, width: 1.2, height: 1.2)), with: .color(Ink.line)) } }
                            for w in g.wires { guard let a = g.nodes.first(where: { $0.id == w.from }), let b = g.nodes.first(where: { $0.id == w.to }) else { continue }; curve(&c, out(a), port(b, w.input), ui.node == a.id || ui.node == b.id) }
                            if let w = wire, let a = g.nodes.first(where: { $0.id == w.from }) { curve(&c, out(a), w.to, true) }
                        }.allowsHitTesting(false).accessibilityHidden(true)
                        ForEach(g.nodes) { n in node(l, g, n) }
                    }.clipped().coordinateSpace(.named("nodes"))
                    .simultaneousGesture(MagnifyGesture().onChanged { zoom = min(2, max(0.35, zoomed * $0.magnification)) }.onEnded { _ in zoomed = zoom })
                }
            }
        } else if let l = store.selected {
            VStack { Hint(icon: .nodes, title: "This layer uses a simple effect list", text: "Open it as nodes to branch, merge and mix effects or bring in other layers."); Button("Open as nodes") { animate(Motion.panel) { _ = store.editLayer(l.id, "Open as nodes") { $0.graph = NodeGraph(stack: $0.effects); $0.effects = [] } } }.buttonStyle(FilledStyle()).padding(.bottom, 24).accessibilityIdentifier("open-nodes") }
        } else { Hint(icon: .nodes, title: "Nothing selected", text: "Select a layer to see its effect graph.") }
    }
    private func chip(_ i: Icon, _ t: String) -> some View { HStack(spacing: 5) { IconView(i, size: 16); Text(t).font(Face.label) }.foregroundStyle(Ink.text).padding(.horizontal, 8).frame(minHeight: 44) }
    private func add(_ l: Layer, _ k: NodeGraph.Kind) { let n = NodeGraph.Node(kind: k, x: (60 - pan.width) / zoom + Double((l.graph?.nodes.count ?? 0) % 4) * 26, y: (170 - pan.height) / zoom); store.editLayer(l.id, "Add node", sound: .addLayer) { $0.graph?.nodes.append(n) }; ui.node = n.id }
    private func place(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * zoom + pan.width, y: y * zoom + pan.height) }
    private func out(_ n: NodeGraph.Node) -> CGPoint { place(n.x + size.width, n.y + size.height / 2) }
    private func port(_ n: NodeGraph.Node, _ i: Int) -> CGPoint { place(n.x, n.y + size.height * Double(i + 1) / Double(n.kind.inputs + 1)) }
    private func curve(_ c: inout GraphicsContext, _ a: CGPoint, _ b: CGPoint, _ on: Bool) { let d = max(30, abs(b.x - a.x) * 0.5); var p = Path(); p.move(to: a); p.addCurve(to: b, control1: CGPoint(x: a.x + d, y: a.y), control2: CGPoint(x: b.x - d, y: b.y)); c.stroke(p, with: .color(on ? Ink.mark : Ink.faint), style: StrokeStyle(lineWidth: on ? 2.5 : 2, lineCap: .round)) }

    private func title(_ k: NodeGraph.Kind) -> (Icon, String) {
        switch k {
        case .source: return (.media, "This layer")
        case .layer(let id): return (.layers, store.comp.layer(id)?.name ?? "Missing layer")
        case .effect(let e): return (.effects, EffectLibrary.byID[e.effect]?.title ?? "Effect")
        case .merge(let m, _): return (.blend, m.title)
        case .matte: return (.mask, "Matte")
        case .output: return (.preview, "Result")
        }
    }
    private func node(_ l: Layer, _ g: NodeGraph, _ n: NodeGraph.Node) -> some View {
        let t = title(n.kind), on = ui.node == n.id, at = place(n.x, n.y)
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 7) { IconView(t.0, size: 18); Text(t.1).font(Face.label).lineLimit(2).minimumScaleFactor(0.8) }.foregroundStyle(Ink.text).frame(width: size.width - 22, height: size.height, alignment: .leading).padding(.horizontal, 11)
                .background(Ink.raised, in: Notched(cut: 8)).overlay(Notched(cut: 8).strokeBorder(on ? Ink.mark : Ink.line, lineWidth: on ? 2.5 : 1)).shadow(color: .black.opacity(0.18), radius: on ? 8 : 3, y: 2)
                .onTapGesture { animate(Motion.quick) { ui.node = n.id }; Sounds.shared.play(.tap) }
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("nodes")).onChanged { d in
                    if grab?.0 != n.id { grab = (n.id, n.x, n.y); ui.node = n.id }
                    store.liveLayer(l.id, "Move node") { l in if let i = l.graph?.nodes.firstIndex(where: { $0.id == n.id }) { l.graph!.nodes[i].x = grab!.1 + d.translation.width / zoom; l.graph!.nodes[i].y = grab!.2 + d.translation.height / zoom } }
                }.onEnded { _ in grab = nil; store.finishGesture() })
            ForEach(0..<n.kind.inputs, id: \.self) { i in
                dot(g.wires.contains { $0.to == n.id && $0.input == i }).offset(x: -17, y: size.height * Double(i + 1) / Double(n.kind.inputs + 1) - 17)
                    .onTapGesture { store.editLayer(l.id, "Disconnect", sound: .menuClose) { $0.graph?.wires.removeAll { $0.to == n.id && $0.input == i } } }.accessibilityLabel("Input \(i + 1) of \(t.1)")
            }
            if n.kind != .output {
                dot(true).offset(x: size.width - 17, y: size.height / 2 - 17)
                    .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("nodes")).onChanged { wire = (n.id, $0.location) }.onEnded { d in
                        wire = nil
                        // Lands on the nearest input within reach.
                        let ports = g.nodes.flatMap { m in (0..<m.kind.inputs).map { (m.id, $0, hypot(port(m, $0).x - d.location.x, port(m, $0).y - d.location.y)) } }
                        guard let best = ports.min(by: { $0.2 < $1.2 }), best.2 < 44 else { return }
                        if !store.editLayer(l.id, "Connect", sound: .keyframe, { $0.graph?.connect(n.id, to: best.0, input: best.1) }) { store.fail("That connection would make a loop.") }
                    }).accessibilityLabel("Output of \(t.1)")
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading).scaleEffect(zoom, anchor: .topLeading).offset(x: at.x, y: at.y)
        .accessibilityElement(children: .contain).accessibilityLabel("Node \(t.1)").accessibilityIdentifier("node-\(t.1)")
    }
    private func dot(_ full: Bool) -> some View { Circle().strokeBorder(Ink.text, lineWidth: 2).background(Circle().fill(full ? Ink.text : Ink.well)).frame(width: 13, height: 13).frame(width: 34, height: 34).contentShape(Circle()) }
}
