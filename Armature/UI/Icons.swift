import SwiftUI

/// Icons drawn for this app on a 24 grid. Joints are open circles and links are straight strokes, like the logo.
/// Commands: M x y, L x y, C (six numbers), O cx cy r (circle), D cx cy r (filled dot), R x y w h (box), Z.
enum Icon: String, CaseIterable {
    case split, duplicate, delete, rippleDelete, keyframe, curves, effects, presets, mask, parent, blend, speed, reverse, freeze, volume, transition
    case text, shape, captions, cutout, crop, group, nest, null, adjustment, camera, motionBlur, nodes, character, marker, beats
    case plus, close, play, pause, undo, redo, back, search, settings, workspace, export, media, assistant, eye, eyeOff, lock, unlock, star, folder, more, check, history, layers, properties, pin, bone, image, sound, down, sun, moon, brush, erase, tools, timeline, preview, audio, help

    init(_ t: Tool) { self = Icon(rawValue: t.rawValue)! }
    init(_ p: Panel) { self = p == .graph ? .curves : Icon(rawValue: p.rawValue)! }

    var drawing: String {
        switch self {
        case .split: return "M12 3 L12 21 M4 8 L9 8 L9 16 L4 16 M20 8 L15 8 L15 16 L20 16"
        case .duplicate: return "R4 8 12 12 M8 8 L8 4 L20 4 L20 16 L16 16"
        case .delete: return "M5 7 L19 7 M9 7 L10 4 L14 4 L15 7 M7 7 L8 20 L16 20 L17 7 M11 11 L11 16 M13 11 L13 16"
        case .rippleDelete: return "M4 7 L9 7 L9 17 L4 17 M20 12 L12 12 M15 9 L12 12 L15 15 M20 7 L20 17"
        case .keyframe: return "M12 4 L20 12 L12 20 L4 12 Z"
        case .curves: return "M4 20 C12 20 10 4 20 4 O4 20 1.6 O20 4 1.6"
        case .effects: return "M4 20 L14 10 M12 8 L16 12 M18 3 L18 7 M16 5 L20 5 M7 4 L7 6 M6 5 L8 5 M19 15 L19 17 M18 16 L20 16"
        case .presets: return "R4 4 7 7 R13 4 7 7 R4 13 7 7 M16.5 13 L16.5 20 M13 16.5 L20 16.5"
        case .mask: return "R3 5 18 14 O12 12 4"
        case .parent: return "O6 6 2.6 O18 18 2.6 M8 8 L16 16 M11 6 L18 6 L18 13"
        case .blend: return "O9 12 5.5 O15 12 5.5"
        case .speed: return "M4 17 C4 6 20 6 20 17 M12 16 L16 10 D12 16 1.4"
        case .reverse: return "M11 6 L4 12 L11 18 Z M20 6 L13 12 L20 18 Z"
        case .freeze: return "M12 3 L12 21 M4.2 7.5 L19.8 16.5 M19.8 7.5 L4.2 16.5 M9.5 4.5 L12 7 L14.5 4.5 M9.5 19.5 L12 17 L14.5 19.5"
        case .volume, .audio: return "M4 9.5 L8 9.5 L13 5 L13 19 L8 14.5 L4 14.5 Z M16.5 9 C18 11 18 13 16.5 15 M19 6.5 C22 10 22 14 19 17.5"
        case .transition: return "R3 6 10 12 M13 8 L21 8 L21 16 L13 16 M6 6 L13 14 M3 10 L10 18"
        case .text: return "M5 7 L5 5 L19 5 L19 7 M12 5 L12 19 M9 19 L15 19"
        case .shape: return "O9 9 5 R11 11 9 9"
        case .captions: return "R3 5 18 14 M6.5 12 L10 12 M12 12 L17.5 12 M6.5 15.5 L13 15.5 M15 15.5 L17.5 15.5"
        case .cutout: return "O12 8 3.5 M5 20 C5 13 19 13 19 20 M3 4 L3 7 M3 4 L6 4 M21 4 L21 7 M21 4 L18 4"
        case .crop: return "M7 3 L7 17 L21 17 M3 7 L17 7 L17 21"
        case .group: return "R7 7 10 10 O5 5 1.6 O19 5 1.6 O5 19 1.6 O19 19 1.6"
        case .nest: return "R3 3 18 18 R7 7 10 10 R10.5 10.5 3 3"
        case .null: return "R5 5 14 14 M9 12 L15 12 M12 9 L12 15"
        case .adjustment: return "O12 12 8 M12 4 L12 20 M14 7 L18 7 M14 10.5 L19.6 10.5 M14 14 L19.6 14 M14 17 L18 17"
        case .camera: return "R3 8 12 10 M15 12 L21 8.5 L21 17.5 L15 14 M6 5 L12 5"
        case .motionBlur: return "O15 12 5 M3 8 L9 8 M5 12 L8 12 M3 16 L9 16"
        case .nodes: return "R3 4 6 5 R3 15 6 5 R15 9.5 6 5 M9 6.5 C13 6.5 11 12 15 12 M9 17.5 C13 17.5 11 12 15 12"
        case .character: return "O12 5 2.4 M12 7.4 L12 14 M12 9.5 L6.5 12.5 M12 9.5 L17.5 12.5 M12 14 L8.5 20.5 M12 14 L15.5 20.5 D6.5 12.5 1.3 D17.5 12.5 1.3 D12 14 1.3"
        case .marker: return "M7 21 L7 4 L18 4 L15 8 L18 12 L7 12"
        case .beats: return "M3 12 L6 12 L8 6 L11 18 L14 9 L16 14 L18 12 L21 12"
        case .plus: return "M12 5 L12 19 M5 12 L19 12"
        case .close: return "M6 6 L18 18 M18 6 L6 18"
        case .play: return "M8 5 L19 12 L8 19 Z"
        case .pause: return "M8.5 5 L8.5 19 M15.5 5 L15.5 19"
        case .undo: return "M8 5 L4 9 L8 13 M4 9 L14 9 C22 9 22 19 14 19 L9 19"
        case .redo: return "M16 5 L20 9 L16 13 M20 9 L10 9 C2 9 2 19 10 19 L15 19"
        case .back: return "M15 5 L8 12 L15 19"
        case .search: return "O10.5 10.5 6 M15 15 L20 20"
        case .settings: return "M4 7 L13 7 M17 7 L20 7 O15 7 2 M4 17 L7 17 M11 17 L20 17 O9 17 2"
        case .workspace: return "R3 4 18 16 M14 4 L14 20 M3 13 L14 13"
        case .export: return "M12 15 L12 3 M8 7 L12 3 L16 7 M5 12 L5 20 L19 20 L19 12"
        case .media: return "R3 5 18 14 M3 9 L21 9 M7 5 L7 9 M12 5 L12 9 M17 5 L17 9 M10 12 L15 14.5 L10 17 Z"
        case .assistant: return "M4 5 L20 5 L20 16 L12 16 L7 20 L7 16 L4 16 Z M9 10.5 L11 12.5 L15.5 8.5"
        case .eye: return "M3 12 C7 5 17 5 21 12 C17 19 7 19 3 12 Z O12 12 2.8"
        case .eyeOff: return "M3 12 C7 5 17 5 21 12 C17 19 7 19 3 12 Z M5 20 L19 4"
        case .lock: return "R5 11 14 9 M8 11 L8 8 C8 3 16 3 16 8 L16 11"
        case .unlock: return "R5 11 14 9 M8 11 L8 8 C8 3 16 3 16 7"
        case .star: return "M12 4 L14.4 9.3 L20 9.9 L15.8 13.7 L17 19.4 L12 16.5 L7 19.4 L8.2 13.7 L4 9.9 L9.6 9.3 Z"
        case .folder: return "M3 6 L10 6 L12 8.5 L21 8.5 L21 19 L3 19 Z"
        case .more: return "D6 12 1.5 D12 12 1.5 D18 12 1.5"
        case .check: return "M5 12.5 L10 17.5 L19 7"
        case .history: return "O12 12 8 M12 7.5 L12 12 L15.5 14"
        case .layers: return "M12 4 L21 9 L12 14 L3 9 Z M3 13.5 L12 18.5 L21 13.5"
        case .properties: return "M4 6 L20 6 M4 12 L20 12 M4 18 L20 18 D9 6 2 D15 12 2 D7 18 2"
        case .pin: return "O12 8 4 M12 12 L12 21"
        case .bone: return "O6 18 2.6 O18 6 2.6 M8 16 L16 8"
        case .image: return "R3 5 18 14 M3 16 L9 10 L14 15 L17 12 L21 16 O15.5 9 1.4"
        case .sound: return "M4 10 L4 14 M8 7 L8 17 M12 4 L12 20 M16 8 L16 16 M20 10.5 L20 13.5"
        case .down: return "M6 9 L12 15 L18 9"
        case .sun: return "O12 12 4 M12 2.5 L12 5 M12 19 L12 21.5 M2.5 12 L5 12 M19 12 L21.5 12 M5.3 5.3 L7 7 M17 17 L18.7 18.7 M5.3 18.7 L7 17 M17 7 L18.7 5.3"
        case .moon: return "M19 14.5 C13 17 7.5 11 10 4.5 C1 8 4 20.5 13 20 C15.7 19.8 18 17.7 19 14.5 Z"
        case .brush: return "M20 4 L10 14 M10 14 C7 12.5 5 15 5 17 C5 19 3.5 19.5 3.5 19.5 C8 21.5 12 19 11.5 15.5"
        case .erase: return "M9 19 L4 14 L13 5 L20 12 L13 19 Z M8.5 9.5 L15.5 16.5 M13 19 L20 19"
        case .tools: return "R4 4 6 6 R14 4 6 6 R4 14 6 6 R14 14 6 6"
        case .timeline: return "R3 5 11 4 R8 10 13 4 R5 15 9 4"
        case .preview: return "R3 5 18 14 M10 9 L15 12 L10 15 Z"
        case .help: return "M9 9 C9 4.5 16 5 15.5 9 C15.2 11.5 12 11.5 12 14.5 D12 18 1.1"
        }
    }

    private static var cache: [Icon: (stroke: Path, fill: Path)] = [:]
    var paths: (stroke: Path, fill: Path) {
        if let hit = Self.cache[self] { return hit }
        var s = Path(), f = Path(), op: Character = " ", n: [CGFloat] = []
        func run() {
            switch (op, n.count) {
            case ("M", 2): s.move(to: CGPoint(x: n[0], y: n[1]))
            case ("L", 2): s.addLine(to: CGPoint(x: n[0], y: n[1]))
            case ("C", 6): s.addCurve(to: CGPoint(x: n[4], y: n[5]), control1: CGPoint(x: n[0], y: n[1]), control2: CGPoint(x: n[2], y: n[3]))
            case ("O", 3): s.addEllipse(in: CGRect(x: n[0] - n[2], y: n[1] - n[2], width: n[2] * 2, height: n[2] * 2))
            case ("D", 3): f.addEllipse(in: CGRect(x: n[0] - n[2], y: n[1] - n[2], width: n[2] * 2, height: n[2] * 2))
            case ("R", 4): s.addRoundedRect(in: CGRect(x: n[0], y: n[1], width: n[2], height: n[3]), cornerSize: CGSize(width: 1, height: 1))
            case ("Z", 0): s.closeSubpath()
            default: return
            }
            n = []
        }
        for part in drawing.split(separator: " ") {
            if let c = part.first, c.isLetter {
                run(); op = c; n = []
                if part.count > 1, let v = Double(part.dropFirst()) { n.append(v) }
            } else if let v = Double(part) { n.append(v) }
        }
        run()
        Self.cache[self] = (s, f)
        return (s, f)
    }
}

struct IconView: View {
    var icon: Icon, size: CGFloat = 22, filled = false
    init(_ i: Icon, size: CGFloat = 22, filled: Bool = false) { icon = i; self.size = size; self.filled = filled }
    var body: some View {
        Canvas { c, s in
            let k = s.width / 24, p = icon.paths
            c.scaleBy(x: k, y: k)
            if filled { c.fill(p.stroke, with: .foreground) }
            c.stroke(p.stroke, with: .foreground, style: StrokeStyle(lineWidth: size < 18 ? 2 : 1.6, lineCap: .round, lineJoin: .round))
            c.fill(p.fill, with: .foreground)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// An icon button that always has a name for VoiceOver and a 44 point target.
struct IconButton: View {
    var icon: Icon, label: String, on = false, size: CGFloat = 22, sound: UISound? = .tap, action: () -> Void
    init(_ icon: Icon, _ label: String, on: Bool = false, size: CGFloat = 22, sound: UISound? = .tap, action: @escaping () -> Void) {
        self.icon = icon; self.label = label; self.on = on; self.size = size; self.sound = sound; self.action = action
    }
    var body: some View {
        Button(action: action) {
            IconView(icon, size: size, filled: on && (icon == .star || icon == .keyframe))
                .foregroundStyle(on ? Ink.markText : Ink.text)
                .frame(minWidth: 40, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(sound: sound))
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .hoverEffect(.highlight)
    }
}
