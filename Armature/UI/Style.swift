import SwiftUI
import UIKit

/// Neutral greys, because a coloured interface makes people misjudge colours in their picture. Yellow is the grease pencil: it marks
/// what is selected and nothing else. Red belongs to the playhead and to errors.
enum Ink {
    private static func pair(_ dark: UInt32, _ light: UInt32) -> Color {
        func c(_ v: UInt32) -> UIColor { UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? c(dark) : c(light) })
    }
    /// Behind the panels.
    static let desk = pair(0x121314, 0xC9CDCF)
    static let panel = pair(0x1C1D1F, 0xEEF0F1)
    /// Controls and rows on a panel.
    static let raised = pair(0x292B2D, 0xFFFFFF)
    static let pressed = pair(0x37393C, 0xDADEE0)
    /// Sunk areas: timeline lanes, fields, curve plots.
    static let well = pair(0x151617, 0xDFE3E5)
    static let line = pair(0x35373A, 0xBFC5C8)
    static let text = pair(0xF0F1F1, 0x17191A)
    static let soft = pair(0xA3A8AB, 0x50575B)
    static let faint = pair(0x7D8387, 0x697176)
    static let mark = pair(0xF4C63A, 0xF2BE22)
    /// The mark colour where it has to be read as text or a thin line.
    static let markText = pair(0xF4C63A, 0x7A5600)
    static let onMark = Color(red: 0.09, green: 0.08, blue: 0.03)
    static let playhead = pair(0xFF4B3E, 0xD42A1E)

    /// Layer colours, after the coloured tape editors put on reels. Light mode uses deeper tape so white text still reads.
    private static let tapes: [(UInt32, UInt32)] = [(0x3F7F8C, 0x2C6C7A), (0x8C6A3F, 0x86602F), (0x5E8250, 0x4A7040), (0x9A5650, 0x964840), (0x6C6F8F, 0x575B80), (0x87707F, 0x775A6C)]
    static func tape(_ i: Int) -> Color { let t = tapes[abs(i) % tapes.count]; return pair(t.0, t.1) }
}

enum Face {
    static let title = Font.system(size: 22, weight: .semibold).width(.expanded)
    static let heading = Font.system(size: 13, weight: .semibold).width(.expanded)
    static let body = Font.system(size: 14)
    static let label = Font.system(size: 12, weight: .medium)
    static let small = Font.system(size: 11, weight: .medium)
    static let number = Font.system(size: 13, weight: .medium).monospacedDigit()
    static func clock(_ size: CGFloat) -> Font { .system(size: size, weight: .medium).width(.compressed).monospacedDigit() }
}

/// Every movement in the app comes from this list, so the parts feel like one machine.
enum Motion {
    /// Buttons, selection, small changes.
    static let quick = Animation.spring(response: 0.24, dampingFraction: 0.82)
    /// Panels and sheets.
    static let panel = Animation.spring(response: 0.42, dampingFraction: 0.84)
    /// Things that land: clips, keyframes, joints.
    static let land = Animation.spring(response: 0.34, dampingFraction: 0.6)
    /// Whole rearrangements, such as switching workspace.
    static let stage = Animation.spring(response: 0.58, dampingFraction: 0.86)
    static let calm = Animation.easeInOut(duration: 0.2)
}

extension View {
    /// The given animation, or a plain short fade for people who asked for less motion.
    func moves<V: Equatable>(_ a: Animation, _ value: V) -> some View { modifier(Moves(animation: a, value: value)) }
}
private struct Moves<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    var animation: Animation, value: V
    func body(content: Content) -> some View { content.animation(reduce ? Motion.calm : animation, value: value) }
}

@MainActor func animate(_ a: Animation, _ body: () -> Void) {
    withAnimation(UIAccessibility.isReduceMotionEnabled ? Motion.calm : a, body)
}

/// A press that gives way a little, like a key with travel.
struct PressStyle: ButtonStyle {
    var sound: UISound? = .tap
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .moves(Motion.quick, configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in if down, let sound { Sounds.shared.play(sound) } }
    }
}

struct FilledStyle: ButtonStyle {
    var strong = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(strong ? Ink.onMark : Ink.text)
            .padding(.horizontal, 16).frame(minHeight: 44)
            .background(strong ? Ink.mark : Ink.raised, in: Notched(cut: 7))
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .moves(Motion.quick, configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, down in if down { Sounds.shared.play(.tap) } }
    }
}

/// The app's own outline: a rectangle with one clipped corner, like a film frame marked for cutting.
struct Notched: InsettableShape {
    var cut: CGFloat = 8, inset: CGFloat = 0
    func path(in r: CGRect) -> Path {
        let r = r.insetBy(dx: inset, dy: inset), c = min(cut, min(r.width, r.height) / 2), k: CGFloat = 2.5
        return Path { p in
            p.move(to: CGPoint(x: r.minX + k, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX - c, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + c))
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: k)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: k)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: k)
            p.closeSubpath()
        }
    }
    func inset(by a: CGFloat) -> Notched { var n = self; n.inset += a; return n }
}

/// Seconds as minutes:seconds:frames.
func clock(_ t: Double, fps: Double) -> String {
    let f = Int((max(0, t) * fps).rounded()), r = max(1, Int(fps.rounded()))
    return String(format: "%02d:%02d:%02d", f / r / 60, f / r % 60, f % r)
}
