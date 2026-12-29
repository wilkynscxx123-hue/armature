import SwiftUI

// MARK: Pointer

/// Where the pointer or finger is, shared so the background, the lamp and the panels all react to the same place.
final class Pointer: ObservableObject {
    @Published var at: CGPoint?
    @Published var size = CGSize(width: 1, height: 1)
    /// -1...1 each way from the middle.
    var lean: CGVector {
        guard let p = at else { return .zero }
        return CGVector(dx: (p.x / max(1, size.width) - 0.5) * 2, dy: (p.y / max(1, size.height) - 0.5) * 2)
    }
}

extension View {
    /// Follows the pointer on iPad and the finger on iPhone without taking touches from anything.
    func tracksPointer(_ p: Pointer) -> some View {
        background(GeometryReader { g in Color.clear.onAppear { p.size = g.size }.onChange(of: g.size) { p.size = $1 } })
            .onContinuousHover { if case .active(let at) = $0 { p.at = at } else { p.at = nil } }
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { p.at = $0.location }.onEnded { _ in p.at = nil })
    }

    /// A soft lamp under the pointer.
    func lamp(_ p: Pointer, radius: CGFloat = 190, strength: Double = 1) -> some View { modifier(Lamp(pointer: p, radius: radius, strength: strength)) }

    /// A short physical shake each time `trigger` changes, with a red edge that fades.
    func shakes(_ trigger: Int) -> some View { modifier(Shake(trigger: trigger)) }

    /// One reflection crossing the text. `every` is the pause between passes; 0 plays it once.
    func glint(_ strength: Double = 0.8, every: Double = 5) -> some View { modifier(Glint(strength: strength, every: every)) }
}

/// Eases towards its target like something with weight, whatever the frame rate is.
struct Follower {
    var value = CGVector.zero, speed = CGVector.zero, last: Date?
    mutating func step(to t: CGVector, _ now: Date, stiffness k: Double = 38, damping c: Double = 11) {
        let dt = min(1.0 / 20, max(0, last.map { now.timeIntervalSince($0) } ?? 0)); last = now
        speed.dx += ((t.dx - value.dx) * k - speed.dx * c) * dt; speed.dy += ((t.dy - value.dy) * k - speed.dy * c) * dt
        value.dx += speed.dx * dt; value.dy += speed.dy * dt
    }
}
private final class FollowerBox { var f = Follower() }

private struct Lamp: ViewModifier {
    @ObservedObject var pointer: Pointer
    var radius: CGFloat, strength: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var shown = CGPoint(x: -999, y: -999)
    @State private var on = 0.0
    func body(content: Content) -> some View {
        // Laid over the content, because SwiftUI shaders blank out scroll views and text fields.
        content
            .overlay {
                RadialGradient(colors: [.white.opacity(0.13 * strength), .white.opacity(0.05 * strength), .clear], center: .center, startRadius: 0, endRadius: radius * 1.3)
                    .frame(width: radius * 2.6, height: radius * 2.6).position(shown).opacity(on).blendMode(.plusLighter).allowsHitTesting(false).accessibilityHidden(true)
            }
            .onChange(of: pointer.at) { old, new in
                guard !reduce else { return }
                if let new {
                    // It lights up where the pointer is instead of flying in from its last place.
                    if old == nil { shown = new }
                    withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.8)) { shown = new }
                    withAnimation(.easeOut(duration: 0.25)) { on = 1 }
                } else { withAnimation(.easeOut(duration: 0.6)) { on = 0 } }
            }
    }
}


private struct Shake: ViewModifier {
    var trigger: Int
    @Environment(\.accessibilityReduceMotion) private var reduce
    struct Pose { var x = 0.0, turn = 0.0, edge = 0.0 }
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: Pose(), trigger: trigger) { [reduce] v, p in
            v.offset(x: reduce ? 0 : p.x).rotationEffect(.degrees(reduce ? 0 : p.turn))
                .overlay { Notched().strokeBorder(Ink.playhead, lineWidth: 1.5).opacity(p.edge).allowsHitTesting(false) }
        } keyframes: { _ in
            // Knocked once, then it settles: each swing is smaller than the one before.
            KeyframeTrack(\.x) { CubicKeyframe(-7, duration: 0.05); CubicKeyframe(5.5, duration: 0.07); CubicKeyframe(-3.5, duration: 0.07); CubicKeyframe(1.8, duration: 0.07); SpringKeyframe(0, duration: 0.2, spring: .snappy) }
            KeyframeTrack(\.turn) { CubicKeyframe(-0.5, duration: 0.05); CubicKeyframe(0.4, duration: 0.07); SpringKeyframe(0, duration: 0.3) }
            KeyframeTrack(\.edge) { LinearKeyframe(1, duration: 0.06); LinearKeyframe(1, duration: 0.35); CubicKeyframe(0, duration: 0.5) }
        }
    }
}

private struct Glint: ViewModifier {
    var strength: Double, every: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var size = CGSize(width: 1, height: 1)
    @State private var start = Date()
    func body(content: Content) -> some View {
        let sweep = 1.5
        if reduce { content } else {
            TimelineView(.animation(minimumInterval: 1 / 60, paused: every == 0 && Date().timeIntervalSince(start) > sweep + 0.2)) { line in
                let t = line.date.timeIntervalSince(start), n = every == 0 ? t : t.truncatingRemainder(dividingBy: sweep + every)
                let p = min(1, n / sweep), eased = p * p * (3 - 2 * p)
                content.colorEffect(ShaderLibrary.glint(.float2(size), .float(eased), .float(strength)), isEnabled: p < 1)
            }
            .background(GeometryReader { g in Color.clear.onAppear { size = g.size }.onChange(of: g.size) { size = $1 } })
        }
    }
}

// MARK: Gravity well

/// The hole stays in place. The dust disc around it leans towards the pointer; left alone it drifts slowly.
struct GravityWell: View {
    @ObservedObject var pointer: Pointer
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var phase
    @State private var box = FollowerBox()
    private let begin = Date()
    var body: some View {
        GeometryReader { g in
            TimelineView(.animation(minimumInterval: 1 / 60, paused: reduce || phase != .active)) { line in
                let t = reduce ? 12 : line.date.timeIntervalSince(begin) + 12
                let idle = CGVector(dx: sin(t * 0.21) * 0.35, dy: cos(t * 0.17) * 0.3)
                let lean: CGVector = { box.f.step(to: pointer.at == nil ? idle : pointer.lean, line.date, stiffness: 14, damping: 6.5); return box.f.value }()
                Rectangle().fill(Ink.desk).colorEffect(ShaderLibrary.gravityWell(.float2(g.size), .float(t), .float2(lean.dx, lean.dy), .float(scheme == .light ? 1 : 0)))
            }
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
}

// MARK: Liquid add button

struct GooItem: Identifiable { var id: String { title }; var icon: Icon; var title: String; var action: () -> Void }

/// One drop that splits into several. Blurring the drops together and keeping only the dense part makes them pull apart like liquid.
struct GooMenu: View {
    var items: [GooItem]
    @Binding var open: Bool
    var label = "Add"
    var corner = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var opened = Date.distantPast
    private let main: CGFloat = 30, small: CGFloat = 25

    /// An arc above the button, or two quarter rings when it sits in the bottom right corner. No label touches the next circle.
    private func place(_ i: Int) -> CGPoint {
        if corner {
            let outer = items.count - 2, far = i < outer, r = far ? 190.0 : 100.0
            let a = (far ? -176 + 86 * Double(i) / Double(max(1, outer - 1)) : -155 + 45 * Double(i - outer)) * .pi / 180
            return CGPoint(x: cos(a) * r, y: sin(a) * r)
        }
        let n = Double(max(1, items.count - 1)), a = Angle.degrees(-172 + 164 * (items.count == 1 ? 0.5 : Double(i) / n)).radians
        return CGPoint(x: cos(a) * 150, y: sin(a) * 150)
    }
    /// Every drop has its own weight, so no two arrive the same way.
    private func spring(_ i: Int) -> Animation {
        .spring(response: 0.42 + Double((i * 7) % 5) * 0.05, dampingFraction: 0.56 + Double((i * 3) % 4) * 0.06).delay(open ? Double(i) * 0.035 : Double(items.count - i) * 0.018)
    }

    var body: some View {
        ZStack {
            if open { Color.black.opacity(0.001).frame(width: 2000, height: 2000).onTapGesture { toggle() }.accessibilityHidden(true) }
            GooSurface(items: items.count, place: place, open: open, spring: spring, main: main, small: small).allowsHitTesting(false)
            if open && !reduce { GooSpray(start: opened, count: 26).allowsHitTesting(false) }
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                Button { toggle(); item.action() } label: {
                    VStack(spacing: 5) {
                        IconView(item.icon, size: 22).foregroundStyle(Ink.onMark).frame(width: small * 2, height: small * 2)
                        Text(item.title).font(Face.small).foregroundStyle(Ink.text).fixedSize()
                            .padding(.horizontal, 7).padding(.vertical, 3).background(Ink.panel, in: Capsule())
                    }
                    // The yellow circle is drawn elsewhere, so without this only the icon's lines could be touched.
                    .contentShape(Rectangle()).offset(y: 13)
                }
                .buttonStyle(PressStyle(sound: nil))
                .scaleEffect(open ? 1 : 0.2).opacity(open ? 1 : 0)
                .offset(x: open ? place(i).x : 0, y: open ? place(i).y : 0)
                .animation(reduce ? Motion.calm : spring(i), value: open)
                .allowsHitTesting(open).accessibilityHidden(!open)
                .accessibilityIdentifier("add-\(item.title)")
            }
            Button(action: toggle) {
                IconView(.plus, size: 26).foregroundStyle(Ink.onMark).rotationEffect(.degrees(open ? 135 : 0)).frame(width: main * 2, height: main * 2).contentShape(Circle())
            }
            .buttonStyle(PressStyle(sound: nil)).moves(Motion.land, open)
            .accessibilityLabel(open ? "Close menu" : label).accessibilityIdentifier("add")
        }
        .frame(width: main * 2, height: main * 2)
    }
    private func toggle() {
        opened = Date()
        Sounds.shared.play(open ? .menuClose : .menuOpen)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        open.toggle()
    }
}

private struct GooSurface: View {
    var items: Int, place: (Int) -> CGPoint, open: Bool, spring: (Int) -> Animation, main: CGFloat, small: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        // Each drop is a real view so its own spring moves it; the mask then melts them into one surface.
        Rectangle().fill(Ink.mark).frame(width: 440, height: 440)
            .mask {
                Canvas { c, s in
                    c.addFilter(.alphaThreshold(min: 0.5, color: .black)); c.addFilter(.blur(radius: 9))
                    c.drawLayer { l in for i in 0...items { if let d = l.resolveSymbol(id: i) { l.draw(d, at: CGPoint(x: s.width / 2, y: s.height / 2)) } } }
                } symbols: {
                    Circle().frame(width: main * 2 + 4, height: main * 2 + 4).scaleEffect(x: open ? 0.93 : 1, y: open ? 1.06 : 1).animation(Motion.land, value: open).tag(items)
                    ForEach(0..<items, id: \.self) { i in
                        Circle().frame(width: small * 2 + 4, height: small * 2 + 4).scaleEffect(open ? 1 : 0.4)
                            .offset(x: open ? place(i).x : 0, y: open ? place(i).y : 0)
                            .animation(reduce ? Motion.calm : spring(i), value: open)
                            .frame(width: 440, height: 440).tag(i)
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

private struct GooSpray: View {
    var start: Date, count: Int
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: Date().timeIntervalSince(start) > 1.1)) { line in
            Canvas { c, s in
                let t = line.date.timeIntervalSince(start)
                guard t < 1 else { return }
                for i in 0..<count {
                    let h = noise(i, 1), a = -Double.pi * (0.02 + 0.96 * noise(i, 2)), v = 120 + 170 * h, drag = (1 - exp(-t * 4)) / 4
                    let p = CGPoint(x: s.width / 2 + cos(a) * v * drag * 3, y: s.height / 2 + sin(a) * v * drag * 3 + 90 * t * t)
                    let r = (1 - t) * (1.5 + 3 * noise(i, 3))
                    c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(Ink.mark.opacity(min(1, (1 - t) * 1.6))))
                }
            }
        }
        .frame(width: 340, height: 340).accessibilityHidden(true)
    }
}

func noise(_ i: Int, _ k: Int) -> Double { let v = sin(Double(i) * 12.9898 + Double(k) * 78.233) * 43758.5453; return v - v.rounded(.down) }

// MARK: Search field that dissolves

/// Clearing turns the letters into the grains they were drawn from. The field is empty and ready at once; only the picture lingers.
struct DissolveField: View {
    var prompt: String
    @Binding var text: String
    var icon = Icon.search
    var onSubmit: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var grains: [Grain] = []
    @State private var start = Date.distantPast
    @FocusState private var focused: Bool
    private struct Grain { var at: CGPoint, alpha: Double, seed: Int }

    var body: some View {
        HStack(spacing: 8) {
            IconView(icon, size: 18).foregroundStyle(Ink.faint)
            ZStack(alignment: .leading) {
                TextField("", text: $text, prompt: Text(prompt).foregroundStyle(Ink.faint)).font(Face.body).foregroundStyle(Ink.text)
                    .focused($focused).onSubmit(onSubmit).autocorrectionDisabled().submitLabel(.done).accessibilityLabel(prompt)
                if !grains.isEmpty { cloud }
            }
            if !text.isEmpty {
                IconButton(.close, "Clear", size: 16, sound: .menuClose, action: clear).transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .padding(.leading, 12).padding(.trailing, text.isEmpty ? 12 : 2).frame(height: 44)
        .background(Ink.well, in: Notched(cut: 7))
        .overlay(Notched(cut: 7).strokeBorder(focused ? Ink.markText : Ink.line, lineWidth: focused ? 1.5 : 1))
        .moves(Motion.quick, focused).moves(Motion.quick, text.isEmpty)
    }

    private var cloud: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { line in
            Canvas { c, _ in
                let t = line.date.timeIntervalSince(start)
                for g in grains {
                    // Grains at the end of the word leave first, so the text blows away from the button.
                    let own = max(0, t - noise(g.seed, 1) * 0.12) / 0.62
                    if own >= 1 { continue }
                    let e = 1 - pow(1 - own, 2.4), a = noise(g.seed, 2) * 2 * .pi, d = 8 + 34 * noise(g.seed, 3)
                    let p = CGPoint(x: g.at.x + (cos(a) * d + 14) * e, y: g.at.y + (sin(a) * d - 9) * e), r = 0.75 * (1 - own * 0.6)
                    c.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)), with: .color(Ink.text.opacity(g.alpha * (1 - own))))
                }
            }
        }
        .frame(height: 30).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func clear() {
        if !reduce { grains = Self.grains(text).enumerated().map { Grain(at: $1.0, alpha: $1.1, seed: $0) }; start = Date() }
        text = ""
        Task { try? await Task.sleep(for: .seconds(0.8)); if Date().timeIntervalSince(start) > 0.75 { grains = [] } }
    }

    /// Points inside the letters as the field drew them.
    private static func grains(_ text: String) -> [(CGPoint, Double)] {
        let font = UIFont.systemFont(ofSize: 14), size = CGSize(width: min(600, (text as NSString).size(withAttributes: [.font: font]).width + 2), height: 30)
        guard size.width > 2, let c = CGContext(data: nil, width: Int(size.width), height: 30, bitsPerComponent: 8, bytesPerRow: Int(size.width), space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return [] }
        c.translateBy(x: 0, y: 30); c.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(c)
        (text as NSString).draw(at: CGPoint(x: 0, y: (30 - font.lineHeight) / 2), withAttributes: [.font: font, .foregroundColor: UIColor.white])
        UIGraphicsPopContext()
        guard let d = c.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        var out: [(CGPoint, Double)] = []
        let w = Int(size.width)
        for y in 0..<30 { for x in 0..<w where d[y * c.bytesPerRow + x] > 70 { out.append((CGPoint(x: x, y: y), Double(d[y * c.bytesPerRow + x]) / 255)) } }
        // Long searches thin out instead of slowing down.
        let step = max(1, out.count / 1400)
        return stride(from: 0, to: out.count, by: step).map { out[$0] }
    }
}

// MARK: Logo and opening

/// Two limbs hinged at the top and held by a crossbar. `swing` turns the limbs, `bar` draws the crossbar, `joints` sizes the pivots.
struct Logo: View, Animatable {
    var swing = 1.0, bar = 1.0, joints = 1.0
    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(swing, .init(bar, joints)) }
        set { swing = newValue.first; bar = newValue.second.first; joints = newValue.second.second }
    }
    var body: some View {
        Canvas { c, s in
            let k = s.width / 100, top = CGPoint(x: 50 * k, y: 20 * k), length = 66 * k, open = 0.44
            func foot(_ side: Double) -> CGPoint { let a = side * (open + (1 - swing) * 2.1); return CGPoint(x: top.x + sin(a) * length, y: top.y + cos(a) * length) }
            func along(_ p: CGPoint, _ f: Double) -> CGPoint { CGPoint(x: top.x + (p.x - top.x) * f, y: top.y + (p.y - top.y) * f) }
            let l = foot(-1), r = foot(1), width = 8.5 * k
            for p in [l, r] {
                var limb = Path(); limb.move(to: along(p, 0.13)); limb.addLine(to: along(p, 0.87))
                c.stroke(limb, with: .foreground, style: StrokeStyle(lineWidth: width, lineCap: .round))
            }
            let a = along(l, 0.62), b = along(r, 0.62)
            if bar > 0.01 {
                var line = Path(); line.move(to: a); line.addLine(to: CGPoint(x: a.x + (b.x - a.x) * bar, y: a.y + (b.y - a.y) * bar))
                c.stroke(line, with: .color(Ink.mark), style: StrokeStyle(lineWidth: width * 0.62, lineCap: .round))
            }
            func joint(_ p: CGPoint, _ size: Double) {
                let q = size * k * joints
                guard q > 0.1 else { return }
                c.stroke(Path(ellipseIn: CGRect(x: p.x - q, y: p.y - q, width: q * 2, height: q * 2)), with: .foreground, lineWidth: 3.6 * k)
            }
            joint(top, 6.6); joint(l, 5); joint(r, 5)
        }
        .aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
    }
}

/// 1.9 seconds: the limbs drop into place on their hinge, the joints lock, the crossbar is drawn, sparks leave the joints, and the
/// whole mark travels to where the home screen keeps it. A tap skips it.
struct Opening: View {
    var space: Namespace.ID
    var done: () -> Void
    @ObservedObject var pointer: Pointer
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var swing = 0.0
    @State private var bar = 0.0
    @State private var joints = 0.0
    @State private var name = 0.0
    @State private var spark = Date.distantPast
    @State private var finished = false
    var body: some View {
        ZStack {
            GravityWell(pointer: pointer)
            VStack(spacing: 22) {
                // An overlay, so the sparks' larger frame does not stretch the logo.
                Logo(swing: swing, bar: bar, joints: joints).foregroundStyle(Ink.text).overlay { Sparks(start: spark) }
                .frame(width: 128, height: 128).matchedGeometryEffect(id: "logo", in: space)
                HStack(spacing: 0) {
                    ForEach(Array("Armature".enumerated()), id: \.offset) { i, ch in
                        Text(String(ch)).opacity(reveal(i)).offset(y: (1 - reveal(i)) * 12).blur(radius: (1 - reveal(i)) * 5)
                    }
                }
                .font(.system(size: 30, weight: .semibold).width(.expanded)).foregroundStyle(Ink.text)
            }
        }
        .contentShape(Rectangle()).onTapGesture(perform: finish)
        .accessibilityElement().accessibilityLabel("Armature is opening").accessibilityAddTraits(.isButton)
        .task { await run() }
    }
    private func reveal(_ i: Int) -> Double { min(1, max(0, name * 1.9 - Double(i) * 0.12)) }
    private func run() async {
        guard !reduce else { swing = 1; bar = 1; joints = 1; name = 1; try? await Task.sleep(for: .seconds(0.7)); return finish() }
        withAnimation(.spring(response: 0.62, dampingFraction: 0.5)) { swing = 1 }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.5).delay(0.36)) { joints = 1 }
        try? await Task.sleep(for: .seconds(0.4))
        spark = Date(); Sounds.shared.play(.success)
        withAnimation(.timingCurve(0.7, 0, 0.1, 1, duration: 0.4)) { bar = 1 }
        withAnimation(.easeOut(duration: 0.75).delay(0.1)) { name = 1 }
        try? await Task.sleep(for: .seconds(1.35))
        finish()
    }
    private func finish() { guard !finished else { return }; finished = true; done() }
}

private struct Sparks: View {
    var start: Date
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60)) { line in
            Canvas { c, s in
                let t = line.date.timeIntervalSince(start)
                guard t >= 0, t < 1.3 else { return }
                let k = s.width / 300, from = [CGPoint(x: 150, y: 120), CGPoint(x: 114, y: 197), CGPoint(x: 186, y: 197)]
                for i in 0..<42 {
                    let life = 0.5 + noise(i, 4) * 0.75, p = t / life
                    if p >= 1 { continue }
                    let o = from[i % 3], a = noise(i, 1) * 2 * .pi, v = 40 + 120 * noise(i, 2), d = v * (1 - exp(-t * 3)) / 1.6
                    let at = CGPoint(x: (o.x + cos(a) * d) * k, y: (o.y + sin(a) * d + 55 * t * t) * k), back = CGPoint(x: at.x - cos(a) * 9 * (1 - p) * k, y: at.y - sin(a) * 9 * (1 - p) * k)
                    var line = Path(); line.move(to: back); line.addLine(to: at)
                    c.stroke(line, with: .color((i % 4 == 0 ? Ink.text : Ink.mark).opacity(1 - p)), style: StrokeStyle(lineWidth: 1.7 * k * (1 - p * 0.6), lineCap: .round))
                }
            }
        }
        .frame(width: 300, height: 300).allowsHitTesting(false).accessibilityHidden(true)
    }
}
