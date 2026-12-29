import SwiftUI

/// Small pictures and sound shapes for clips, made in the background and kept.
@MainActor
final class ClipArt: ObservableObject {
    private var frames: [String: CGImage] = [:], waves: [UUID: [Float]] = [:], asked: Set<String> = []
    @Published private(set) var version = 0
    private let store: MediaStore, mixer: Mixer
    private let work = DispatchQueue(label: "clip art", qos: .utility)
    init(folder: URL, mixer: Mixer) { store = MediaStore(folder: folder); self.mixer = mixer }

    func frame(_ ref: MediaRef, _ t: Double) -> CGImage? {
        // One picture per second is enough to recognise a clip.
        let key = "\(ref.id) \(ref.kind == .image ? 0 : Int(max(0, t)))"
        if let f = frames[key] { return f }
        guard asked.insert(key).inserted else { return nil }
        work.async { [store] in
            guard let img = store.image(ref, at: max(0, t.rounded(.down)), scale: 0.25, mode: .nearest) else { return }
            let k = 96 / max(1, img.extent.height), small = img.transformed(by: CGAffineTransform(scaleX: k, y: k))
            guard let cg = GPU.cgImage(small, small.extent.integral) else { return }
            DispatchQueue.main.async { if self.frames.count > 600 { self.frames.removeAll(); self.asked.removeAll() }; self.frames[key] = cg; self.version += 1 }
        }
        return nil
    }
    func wave(_ ref: MediaRef) -> [Float]? {
        if let w = waves[ref.id] { return w }
        guard asked.insert("wave \(ref.id)").inserted else { return nil }
        work.async { [mixer] in
            guard let p = try? mixer.source(ref).peaks else { return }
            DispatchQueue.main.async { withAnimation(Motion.panel) { self.waves[ref.id] = p; self.version += 1 } }
        }
        return nil
    }
}

struct TimelinePanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @EnvironmentObject var settings: Settings
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var pinch: Double?
    @State private var scrub: Double?
    @State private var drag: Drag?
    @State private var guide: Double?
    struct Drag: Equatable { enum Kind { case move, start, end }; var id: UUID, kind: Kind, start: Double, end: Double, rows: Int = 0 }

    private var style: Workspace.Style { settings.current.style }
    private var height: Double { settings.current.trackHeight }

    /// The clip layout puts clips that follow each other on one track; the others give every layer its own row.
    private var rows: [[Layer]] {
        guard style == .clips else { return store.layers.map { [$0] } }
        var out: [[Layer]] = []
        for l in store.layers {
            if let i = out.lastIndex(where: { row in row.allSatisfy { $0.end <= l.start + 1e-6 || $0.start >= l.end - 1e-6 } }), i == out.count - 1 { out[i].append(l) } else { out.append([l]) }
        }
        return out
    }

    var body: some View {
        GeometryReader { g in
            let head = style == .clips ? 0.0 : g.size.width > 560 ? 158 : 46, zero = head + (g.size.width - head) * (style == .clips ? 0.5 : 0.3), z = ui.zoom
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) {
                    ruler(zero, z).frame(height: 26).contentShape(Rectangle()).gesture(scrubbing(z))
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 3) {
                            ForEach(rows, id: \.first!.id) { row in
                                track(row, zero, z, head, g.size.width)
                                if row.count == 1, store.selection == [row[0].id], ui.expanded { lanes(row[0], zero, z, head).transition(.opacity.combined(with: .move(edge: .top))) }
                            }
                        }
                        .padding(.vertical, 4).padding(.bottom, 80)
                        .frame(maxWidth: .infinity, minHeight: max(0, g.size.height - 26), alignment: .top)
                        .background(Color.black.opacity(0.001).onTapGesture { store.selection = [] }.gesture(scrubbing(z)))
                    }
                    .scrollDisabled(drag != nil)
                }
                playhead(zero, g.size.height)
                if let guide { Rectangle().fill(Ink.mark).frame(width: 1).offset(x: zero + (guide - store.time) * z).allowsHitTesting(false) }
            }
            .clipped()
            .simultaneousGesture(MagnifyGesture().onChanged { v in if pinch == nil { pinch = ui.zoom }; ui.zoom = min(900, max(4, pinch! * v.magnification)) }.onEnded { _ in pinch = nil })
            // Empty space takes the effect to the selected layer.
            .dropDestination(for: String.self) { items, _ in drop(items, on: store.selection.first) }
        }
        .background(Ink.well)
        .moves(Motion.panel, store.layers.map(\.id)).moves(Motion.panel, store.selection).moves(Motion.panel, ui.expanded)
        .accessibilityIdentifier("timeline")
    }

    private func drop(_ items: [String], on id: UUID?) -> Bool {
        guard let id, let e = items.first, let d = EffectLibrary.byID[e] else { return false }
        store.addEffect(d, to: id); settings.used(e); return true
    }

    private func scrubbing(_ z: Double) -> some Gesture {
        DragGesture(minimumDistance: 4).onChanged { v in
            if scrub == nil { scrub = store.time }
            store.seek(scrub! - v.translation.width / z)
        }.onEnded { v in
            // Let go while moving and it coasts to a stop, like a jog wheel.
            let extra = (v.predictedEndTranslation.width - v.translation.width) / z * 0.35
            scrub = nil
            if !reduce, abs(extra) > 0.05 { coast(from: store.time, by: -extra) }
        }
    }
    private func coast(from: Double, by d: Double) {
        Task { @MainActor in
            let begin = Date()
            while scrub == nil, !store.isPlaying {
                let p = min(1, Date().timeIntervalSince(begin) / 0.45)
                store.seek(from + d * (1 - pow(1 - p, 3)))
                if p >= 1 { break }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    // MARK: Ruler and playhead

    private func ruler(_ zero: Double, _ z: Double) -> some View {
        Canvas { c, s in
            let steps = [1 / store.project.fps, 5 / store.project.fps, 0.5, 1, 2, 5, 10, 30, 60, 300], step = steps.first { $0 * z >= 58 } ?? 600, small = step / 5
            var t = max(0, ((store.time - zero / z) / small).rounded(.down) * small)
            while t <= store.time + (s.width - zero) / z {
                let x = zero + (t - store.time) * z, major = abs((t / step).rounded() * step - t) < small / 2
                c.fill(Path(CGRect(x: x, y: major ? 15 : 20, width: 1, height: major ? 11 : 6)), with: .color(major ? Ink.soft : Ink.line))
                if major { c.draw(Text(step < 0.5 ? clock(t, fps: store.project.fps) : String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) + (step == 0.5 && t.truncatingRemainder(dividingBy: 1) > 0.1 ? ".5" : "")).font(Face.clock(11)).foregroundStyle(Ink.faint), at: CGPoint(x: x + 4, y: 9), anchor: .leading) }
                t += small
            }
            for m in store.comp.markers {
                let x = zero + (m.time - store.time) * z
                if x < -10 || x > s.width + 10 { continue }
                if m.isBeat { c.fill(Path(ellipseIn: CGRect(x: x - 2, y: 20, width: 4, height: 4)), with: .color(Ink.markText)) }
                else { c.fill(Path { p in p.addLines([CGPoint(x: x - 5, y: 12), CGPoint(x: x + 5, y: 12), CGPoint(x: x, y: 24)]); p.closeSubpath() }, with: .color(Ink.tape(m.color))) }
            }
        }
        .background(Ink.panel).accessibilityHidden(true)
    }

    private func playhead(_ x: Double, _ h: Double) -> some View {
        ZStack(alignment: .top) {
            Rectangle().fill(Ink.playhead).frame(width: 1.5, height: h)
            Path { p in p.addLines([CGPoint(x: 0, y: 0), CGPoint(x: 13, y: 0), CGPoint(x: 13, y: 9), CGPoint(x: 6.5, y: 16), CGPoint(x: 0, y: 9)]); p.closeSubpath() }.fill(Ink.playhead).frame(width: 13, height: 16)
        }
        .offset(x: x - 6.5).allowsHitTesting(false)
        .accessibilityElement().accessibilityLabel("Playhead").accessibilityValue(clock(store.time, fps: store.project.fps))
        .accessibilityAdjustableAction { store.seek(store.time + ($0 == .increment ? 1 : -1)) }
    }

    // MARK: Rows

    private func track(_ row: [Layer], _ zero: Double, _ z: Double, _ head: Double, _ width: Double) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Ink.panel.opacity(0.45)).frame(height: height)
            ForEach(row) { l in
                let x = zero + (l.start - store.time) * z, w = max(3, l.duration * z)
                if x < width + 40 && x + w > -40 {
                    clip(l, w, z, visible: max(0, -x)...max(0.1, min(w, width - x))).offset(x: x, y: drag?.id == l.id && drag?.kind == .move ? -2 : 0)
                }
            }
            if head > 0 { header(row[0], head) }
        }
        .frame(height: height).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        .dropDestination(for: String.self) { items, at in
            let t = store.time + (at.x - zero) / z
            return drop(items, on: (row.first { $0.start <= t && $0.end > t } ?? row[0]).id)
        }
        .offset(y: drag?.id == row[0].id ? Double(drag!.rows) * (height + 3) : 0).zIndex(drag?.id == row[0].id ? 1 : 0)
    }

    private func header(_ l: Layer, _ w: Double) -> some View {
        let on = store.selection.contains(l.id)
        return HStack(spacing: 6) {
            Rectangle().fill(on ? Ink.mark : Ink.tape(l.color)).frame(width: 4)
            IconView(icon(l), size: 16).foregroundStyle(on ? Ink.markText : Ink.soft)
            if w > 100 {
                Text(l.name).font(Face.small).foregroundStyle(on ? Ink.text : Ink.soft).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Button { store.edit(l.hidden ? "Show layer" : "Hide layer") { c in if let i = c.index(l.id) { c.layers[i].hidden.toggle() } } } label: { IconView(l.hidden ? .eyeOff : .eye, size: 15).foregroundStyle(l.hidden ? Ink.markText : Ink.faint).frame(width: 24, height: height).contentShape(Rectangle()) }
                    .buttonStyle(PressStyle()).accessibilityLabel(l.hidden ? "Show \(l.name)" : "Hide \(l.name)")
                Button { store.edit(l.locked ? "Unlock layer" : "Lock layer") { c in if let i = c.index(l.id) { c.layers[i].locked.toggle() } } } label: { IconView(l.locked ? .lock : .unlock, size: 15).foregroundStyle(l.locked ? Ink.markText : Ink.faint).frame(width: 24, height: height).contentShape(Rectangle()) }
                    .buttonStyle(PressStyle()).accessibilityLabel(l.locked ? "Unlock \(l.name)" : "Lock \(l.name)")
            }
        }
        .padding(.trailing, 4).frame(width: w, height: height, alignment: .leading).background(on ? Ink.raised : Ink.panel).contentShape(Rectangle())
        .onTapGesture { store.select(l.id); Sounds.shared.play(.tap) }
        .gesture(DragGesture(minimumDistance: 8).onChanged { v in
            let i = store.comp.index(l.id) ?? 0
            drag = Drag(id: l.id, kind: .move, start: l.start, end: l.end, rows: min(store.layers.count - 1 - i, max(-i, Int((v.translation.height / (height + 3)).rounded()))))
        }.onEnded { _ in
            let n = drag?.rows ?? 0; drag = nil
            if n != 0 { store.edit("Reorder layers", sound: .addLayer) { c in if let i = c.index(l.id) { let m = c.layers.remove(at: i); c.layers.insert(m, at: i + n) } } }
        })
        .accessibilityElement(children: .contain).accessibilityLabel(l.name)
    }

    private func icon(_ l: Layer) -> Icon {
        if l.part != nil { return .bone }
        switch l.content {
        case .media(let id): switch store.project.mediaRef(id)?.kind { case .image: return .image; case .audio: return .sound; default: return .media }
        case .text: return .text
        case .shape, .solid: return .shape
        case .adjustment: return .adjustment
        case .null: return .null
        case .comp: return .nest
        case .camera: return .camera
        }
    }

    private func clip(_ l: Layer, _ w: Double, _ z: Double, visible: ClosedRange<Double>) -> some View {
        let on = store.selection.contains(l.id), h = height
        return ZStack(alignment: .leading) {
            Notched(cut: 6).fill(Ink.tape(l.color))
            ClipFill(layer: l, zoom: z, visible: visible, art: ui.art, project: store.project).clipShape(Notched(cut: 6))
            HStack(spacing: 5) {
                Text(l.name).font(Face.small).foregroundStyle(.white).lineLimit(1).shadow(color: .black.opacity(0.7), radius: 2)
                if l.effects.count + (l.graph?.effects.count ?? 0) > 0 { IconView(.effects, size: 13).foregroundStyle(.white) }
                if l.speed.isAnimated || l.speed.base != 1 { IconView(.speed, size: 13).foregroundStyle(.white) }
            }
            .padding(.leading, 8 + visible.lowerBound).padding(.bottom, h > 40 ? h - 22 : 0).allowsHitTesting(false)
            KeyDots(layer: l, zoom: z).allowsHitTesting(false)
            if on {
                Selected(size: CGSize(width: w, height: h))
                handle(l, .start, z).offset(x: -4); handle(l, .end, z).offset(x: w - 16)
            }
            if store.landed?.layer == l.id { Landing(count: store.landed!.count).clipShape(Notched(cut: 6)).allowsHitTesting(false) }
        }
        .frame(width: w, height: h).opacity(l.hidden ? 0.4 : 1).contentShape(Rectangle())
        .scaleEffect(drag?.id == l.id && drag?.kind == .move ? 1.02 : 1).shadow(color: .black.opacity(drag?.id == l.id ? 0.4 : 0), radius: 8, y: 4).moves(Motion.land, drag?.id)
        .onTapGesture { store.select(l.id); Sounds.shared.play(.tap) }
        .gesture(moving(l, z))
        .accessibilityElement().accessibilityLabel("\(l.name) clip").accessibilityValue("\(clock(l.start, fps: store.project.fps)) to \(clock(l.end, fps: store.project.fps))")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).accessibilityIdentifier("clip-\(l.name)")
        .contextMenu {
            Button("Split at playhead") { store.select(l.id); store.split() }
            Button("Duplicate") { store.select(l.id); store.duplicateSelection() }
            if let id = l.compID { Button("Open nested composition") { animate(Motion.stage) { store.open(id) } } }
            Button("Add to selection") { store.select(l.id, extend: true) }
            Button("Delete and close gap") { store.select(l.id); store.deleteSelection(ripple: true) }
            Button("Delete", role: .destructive) { store.select(l.id); store.deleteSelection() }
        }
    }

    private func moving(_ l: Layer, _ z: Double) -> some Gesture {
        // A plain drag over an unselected clip scrubs, so nobody moves a clip by accident.
        DragGesture(minimumDistance: 4).onChanged { v in
            guard store.selection.contains(l.id), !l.locked else {
                if scrub == nil { scrub = store.time }
                store.seek(scrub! - v.translation.width / z); return
            }
            if drag == nil { drag = Drag(id: l.id, kind: .move, start: l.start, end: l.end); UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            guard let d = drag else { return }
            let ids = store.selection, by = stick([d.start, d.end], v.translation.width / z, z, ids)
            let now = store.comp.layer(l.id)?.start ?? l.start, step = store.snapped(max(0, d.start + by)) - now
            store.live("Move \(l.name)") { c in for id in ids { if let o = c.layer(id) { c.move(id, to: o.start + step) } } }
        }.onEnded { _ in store.finishGesture(); if drag != nil { Sounds.shared.play(.addLayer) }; drag = nil; guide = nil; scrub = nil }
    }

    private func handle(_ l: Layer, _ kind: Drag.Kind, _ z: Double) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(Ink.mark).frame(width: 9, height: height * 0.7).overlay(Rectangle().fill(Ink.onMark).frame(width: 1.5, height: height * 0.3))
            .frame(width: 20, height: height).contentShape(Rectangle().inset(by: -6))
            .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { v in
                if drag == nil { drag = Drag(id: l.id, kind: kind, start: l.start, end: l.end) }
                guard let d = drag else { return }
                let edge = kind == .start ? d.start : d.end, t = store.snapped(edge + stick([edge], v.translation.width / z, z, [l.id]))
                store.live("Trim \(l.name)") { c in if kind == .start { c.trimStart(l.id, to: t) } else { c.trimEnd(l.id, to: t) } }
            }.onEnded { _ in store.finishGesture(); drag = nil; guide = nil; Sounds.shared.play(.tap) })
            .accessibilityElement().accessibilityLabel(kind == .start ? "Trim start" : "Trim end")
    }

    /// Pulls edges onto the playhead, markers, beats and other clips when they come within nine points.
    private func stick(_ edges: [Double], _ by: Double, _ z: Double, _ ids: Set<UUID>) -> Double {
        guard ui.snapping else { guide = nil; return by }
        let s = Composition.snap(edges.map { $0 + by }, to: store.comp.snapTimes(excluding: ids, playhead: store.time), within: 9 / z)
        if let s, guide != s.time { UISelectionFeedbackGenerator().selectionChanged() }
        guide = s?.time
        return by + (s?.offset ?? 0)
    }

    // MARK: Keyframe lanes

    private func lanes(_ l: Layer, _ zero: Double, _ z: Double, _ head: Double) -> some View {
        VStack(spacing: 1) {
            ForEach(l.animatedProps, id: \.self) { p in
                ZStack(alignment: .leading) {
                    Rectangle().fill(store.focus == p ? Ink.raised : Ink.panel.opacity(0.7))
                    ForEach(l[p]?.keys ?? []) { k in
                        KeyMark(on: store.keySelection.contains(k.id))
                            .offset(x: zero + (k.time - l.inset + l.start - store.time) * z - 12)
                            .onTapGesture { store.focus = p; animate(Motion.land) { store.keySelection = [k.id] }; store.seek(k.time - l.inset + l.start); Sounds.shared.play(.keyframe) }
                            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global).onChanged { v in
                                if drag == nil { drag = Drag(id: k.id, kind: .move, start: k.time, end: k.time) }
                                let t = store.snapped(drag!.start + v.translation.width / z)
                                store.liveLayer(l.id, "Move keyframe") { l in l[p]?.update(k.id) { $0.time = t } }
                            }.onEnded { _ in store.finishGesture(); drag = nil })
                            .accessibilityLabel("Keyframe, \(p.title)")
                    }
                    Text(p.title(in: l)).font(Face.small).foregroundStyle(store.focus == p ? Ink.markText : Ink.soft).lineLimit(1)
                        .padding(.horizontal, 8).frame(width: max(head, 90), height: 24, alignment: .leading).background(Ink.panel).onTapGesture { store.focus = p }
                }
                .frame(height: 24)
            }
            if l.animatedProps.isEmpty {
                Text("No keyframes. Tap the diamond beside a value to add one.").font(Face.small).foregroundStyle(Ink.faint).frame(maxWidth: .infinity, minHeight: 24).background(Ink.panel.opacity(0.7))
            }
        }
    }
}

struct KeyMark: View {
    var on: Bool
    var body: some View {
        Rectangle().fill(on ? Ink.mark : Ink.text).frame(width: 9, height: 9).rotationEffect(.degrees(on ? 225 : 45)).scaleEffect(on ? 1.45 : 1)
            .shadow(color: .black.opacity(0.4), radius: 1).frame(width: 24, height: 24).contentShape(Rectangle()).moves(Motion.land, on)
    }
}

private struct KeyDots: View {
    var layer: Layer, zoom: Double
    var body: some View {
        Canvas { c, s in
            let times = Set(layer.animatedProps.flatMap { layer[$0]?.keys.map(\.time) ?? [] })
            for t in times {
                let x = (t - layer.inset) * zoom
                guard x >= -4, x <= s.width + 4 else { continue }
                c.fill(Path { p in p.addLines([CGPoint(x: x, y: s.height - 9), CGPoint(x: x + 4, y: s.height - 5), CGPoint(x: x, y: s.height - 1), CGPoint(x: x - 4, y: s.height - 5)]) }, with: .color(.white))
            }
        }
    }
}

/// The selected clip's outline, drawn as if by a grease pencil going round it once.
private struct Selected: View {
    var size: CGSize
    @State private var drawn = 0.0
    var body: some View {
        Notched(cut: 6).inset(by: 1).trim(from: 0, to: drawn).stroke(Ink.mark, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .onAppear { animate(.timingCurve(0.5, 0, 0.1, 1, duration: 0.42)) { drawn = 1 } }.allowsHitTesting(false)
    }
}

/// An effect landing on a clip: a bright edge runs through it.
private struct Landing: View {
    var count: Int
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        GeometryReader { g in
            Rectangle().fill(LinearGradient(colors: [.clear, .white.opacity(0.75), Ink.mark, .clear], startPoint: .leading, endPoint: .trailing)).frame(width: 90)
                .keyframeAnimator(initialValue: -100.0, trigger: count) { [reduce] v, x in v.offset(x: reduce ? -100 : x) } keyframes: { _ in
                    KeyframeTrack { CubicKeyframe(-100, duration: 0.01); CubicKeyframe(min(g.size.width, 700) + 20, duration: 0.55); MoveKeyframe(-100) }
                }
        }
    }
}

private struct ClipFill: View {
    var layer: Layer, zoom: Double, visible: ClosedRange<Double>
    @ObservedObject var art: ClipArt
    var project: Project
    @State private var grown = 0.0
    var body: some View {
        Canvas { c, s in
            guard let id = layer.mediaID, let ref = project.mediaRef(id) else { return }
            let _ = art.version
            let soundOnly = ref.kind == .audio, strip = soundOnly ? 0 : ref.hasAudio && s.height > 40 ? s.height * 0.66 : s.height
            if !soundOnly {
                let w = max(24, strip * ref.width / max(1, ref.height))
                var x = (visible.lowerBound / w).rounded(.down) * w
                while x < visible.upperBound {
                    if let f = art.frame(ref, layer.sourceTime(content: layer.inset + (x + w / 2) / zoom)) { c.draw(Image(decorative: f, scale: 1), in: CGRect(x: x, y: 0, width: w, height: strip)) }
                    x += w
                }
                c.fill(Path(CGRect(x: visible.lowerBound, y: 0, width: visible.upperBound - visible.lowerBound, height: strip)), with: .color(.black.opacity(0.16)))
            }
            if ref.hasAudio, soundOnly || s.height > 40, let w = art.wave(ref), !w.isEmpty {
                let top = strip, h = s.height - top, per = PCM.rate / Double(PCM.peakStep)
                var p = Path()
                for x in stride(from: visible.lowerBound.rounded(.down), to: visible.upperBound, by: 2) {
                    let a = layer.inset + x / zoom, i = Int(layer.sourceTime(content: a) * per), j = max(i + 1, Int(layer.sourceTime(content: a + 2 / zoom) * per))
                    guard i >= 0, i < w.count else { continue }
                    let v = Double(w[i..<min(j, w.count)].max() ?? 0) * max(0, layer.volume.at(a)), y = max(1, min(1, v) * (h - 4)) * grown
                    p.addRect(soundOnly ? CGRect(x: x, y: top + (h - y) / 2, width: 1.3, height: y) : CGRect(x: x, y: s.height - y - 1, width: 1.3, height: y))
                }
                c.fill(p, with: .color(.white.opacity(0.85)))
            }
        }
        .modifier(Grow(amount: grown))
        .onAppear { animate(.spring(response: 0.6, dampingFraction: 0.7)) { grown = 1 } }
    }
    private struct Grow: ViewModifier, Animatable { var amount: Double; var animatableData: Double { get { amount } set { amount = newValue } }; func body(content: Content) -> some View { content.opacity(0.4 + 0.6 * amount) } }
}

extension Prop {
    var title: String {
        switch self {
        case .x: return "Position X"
        case .y: return "Position Y"
        case .z: return "Depth"
        case .scaleX: return "Width"
        case .scaleY: return "Height"
        case .rotation: return "Rotation"
        case .rotationX: return "Tilt"
        case .rotationY: return "Swing"
        case .anchorX: return "Anchor X"
        case .anchorY: return "Anchor Y"
        case .opacity: return "Opacity"
        case .volume: return "Volume"
        case .pan: return "Pan"
        case .speed: return "Speed"
        case .effect(_, let k): return k.capitalizedFirst
        case .mask(_, let m): return "Mask " + m.rawValue
        case .pin(_, let p): return "Pin " + p.rawValue
        case .textProgress: return "Reveal"
        }
    }
    func title(in l: Layer) -> String {
        switch self {
        case .effect(let id, let k): let e = l.effects.first { $0.id == id } ?? l.graph?.effect(id); return (e.flatMap { EffectLibrary.byID[$0.effect]?.title } ?? "Effect") + ", " + k
        case .pin(let id, let p): return (l.puppet?.pins.first { $0.id == id }?.name ?? "Pin") + " " + p.rawValue
        default: return title
        }
    }
}
