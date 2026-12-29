import SwiftUI

/// A value with a scrubbing scale. Drag anywhere on it; the number can also be typed.
struct ValueRow: View {
    var title: String, value: Double, range: ClosedRange<Double>
    var initial = 0.0, unit = "", factor = 1.0, digits = 1
    var hue = false
    var keyed: Bool?, onKey: (() -> Void)?
    var set: (Double) -> Void, done: () -> Void
    @State private var from: Double?
    @State private var typing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let onKey {
                Button(action: onKey) { IconView(.keyframe, size: 15, filled: keyed == true).foregroundStyle(keyed == nil ? Ink.faint : Ink.markText).frame(width: 30, height: 40).contentShape(Rectangle()) }
                    .buttonStyle(PressStyle(sound: nil)).accessibilityLabel(keyed == true ? "Remove \(title) keyframe" : "Add \(title) keyframe")
            }
            Text(title).font(Face.label).foregroundStyle(Ink.soft).lineLimit(2).frame(width: 92, alignment: .leading)
            GeometryReader { g in
                let w = g.size.width, span = range.upperBound - range.lowerBound, p = min(1, max(0, (value - range.lowerBound) / span)), z = min(1, max(0, (initial - range.lowerBound) / span))
                ZStack(alignment: .leading) {
                    if hue { Capsule().fill(LinearGradient(colors: (0...6).map { Color(hue: Double($0) / 6, saturation: 0.8, brightness: 0.9) }, startPoint: .leading, endPoint: .trailing)).frame(height: 5) }
                    else {
                        Capsule().fill(Ink.pressed).frame(height: 4)
                        Capsule().fill(Ink.soft).frame(width: max(0, abs(p - z) * w), height: 4).offset(x: min(p, z) * w)
                    }
                    Rectangle().fill(from == nil ? Ink.text : Ink.mark).frame(width: 3.5, height: from == nil ? 18 : 24).offset(x: p * (w - 3.5)).moves(Motion.quick, from == nil)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2).onChanged { v in
                    if from == nil { from = value }
                    // Dragging away from the row makes the scale finer.
                    let fine = 1 / (1 + max(0, abs(v.translation.height) - 30) / 50)
                    var n = from! + v.translation.width / max(1, w) * span * fine
                    if abs(n - initial) < span * 0.012 { n = initial }
                    set(min(range.upperBound, max(range.lowerBound, n)))
                }.onEnded { _ in from = nil; done() })
                .onTapGesture(count: 2) { set(initial); done(); Sounds.shared.play(.tap) }
            }
            .frame(height: 40)
            if typing {
                TextField("", text: $text).keyboardType(.numbersAndPunctuation).font(Face.number).multilineTextAlignment(.trailing).focused($focused).frame(width: 60).submitLabel(.done).onSubmit(commit).onChange(of: focused) { if !$1 { commit() } }
            } else {
                Text(shown).font(Face.number).foregroundStyle(Ink.text).frame(width: 60, alignment: .trailing).contentShape(Rectangle())
                    .onTapGesture { text = String(format: "%.\(digits)f", value * factor); typing = true; focused = true }
            }
        }
        .frame(minHeight: 40)
        .accessibilityElement(children: .combine).accessibilityLabel(title).accessibilityValue(shown)
        .accessibilityAdjustableAction { set(min(range.upperBound, max(range.lowerBound, value + (range.upperBound - range.lowerBound) * ($0 == .increment ? 0.05 : -0.05)))); done() }
        .accessibilityIdentifier("value-\(title)")
    }
    private var shown: String { String(format: "%.\(digits)f", value * factor) + unit }
    private func commit() {
        guard typing else { return }
        typing = false
        if let v = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) { set(v / factor); done() }
    }
}

/// A row for one keyframeable property of the selected layer.
struct PropRow: View {
    @EnvironmentObject var store: EditorStore
    var layer: Layer, prop: Prop, title: String, range: ClosedRange<Double>
    var initial = 0.0, unit = "", factor = 1.0, digits = 1, hue = false
    /// Changed together with this one, such as height with width.
    var twin: Prop?
    var body: some View {
        let c = layer.contentTime(store.time), a = layer[prop] ?? Animated(initial)
        ValueRow(title: title, value: a.at(c), range: range, initial: initial, unit: unit, factor: factor, digits: digits, hue: hue, keyed: a.isAnimated ? a.key(at: c) != nil : nil,
                 onKey: { animate(Motion.land) { store.toggleKey(prop, on: layer.id); if let twin, (layer[twin]?.key(at: c) != nil) == (a.key(at: c) != nil) { store.toggleKey(twin, on: layer.id); store.focus = prop } } },
                 set: { v in store.set(prop, v, on: layer.id, title: "Change \(title.lowercased())"); if let twin { store.set(twin, v, on: layer.id) } }, done: { store.finishGesture() })
            .background(store.focus == prop ? Ink.raised : .clear)
            .simultaneousGesture(TapGesture().onEnded { if a.isAnimated { store.focus = prop } })
    }
}

struct Choice<T: Hashable>: View {
    var items: [(T, String)], value: T, pick: (T) -> Void
    @Namespace private var mark
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(items, id: \.0) { v, name in
                    Button { animate(Motion.quick) { pick(v) } } label: {
                        Text(name).font(Face.label).foregroundStyle(v == value ? Ink.onMark : Ink.text).padding(.horizontal, 11).frame(height: 32)
                            .background { if v == value { Notched(cut: 5).fill(Ink.mark).matchedGeometryEffect(id: "m", in: mark) } else { Notched(cut: 5).fill(Ink.raised) } }
                            .frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(PressStyle()).accessibilityAddTraits(v == value ? .isSelected : [])
                }
            }
        }
    }
}

struct Section<Content: View>: View {
    var title: String, startOpen = true
    @ViewBuilder var content: () -> Content
    @State private var open: Bool?
    var body: some View {
        let on = open ?? startOpen
        VStack(alignment: .leading, spacing: 2) {
            Button { animate(Motion.panel) { open = !on } } label: {
                HStack { Text(title).font(Face.heading).foregroundStyle(Ink.text); Spacer(); IconView(.down, size: 15).foregroundStyle(Ink.faint).rotationEffect(.degrees(on ? 0 : -90)) }.frame(minHeight: 40).contentShape(Rectangle())
            }.buttonStyle(PressStyle()).accessibilityValue(on ? "Open" : "Closed")
            if on { content().transition(.opacity.combined(with: .offset(y: -8))) }
        }
        .padding(.horizontal, 12).clipped()
        .overlay(alignment: .bottom) { Rectangle().fill(Ink.line).frame(height: 1) }
    }
}

struct RGBARow: View {
    var title: String, value: RGBA, set: (RGBA) -> Void
    var body: some View {
        ColorPicker(selection: Binding(get: { Color(red: value.r, green: value.g, blue: value.b, opacity: value.a) }, set: { c in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a); set(RGBA(r: min(1, max(0, r)), g: min(1, max(0, g)), b: min(1, max(0, b)), a: a))
        })) { Text(title).font(Face.label).foregroundStyle(Ink.soft) }.frame(minHeight: 44)
    }
}

struct Hint: View {
    var icon: Icon, title: String, text: String
    var body: some View {
        VStack(spacing: 8) {
            IconView(icon, size: 30).foregroundStyle(Ink.faint)
            Text(title).font(Face.heading).foregroundStyle(Ink.text); Text(text).font(Face.label).foregroundStyle(Ink.soft).multilineTextAlignment(.center)
        }.padding(24).frame(maxWidth: 340).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
