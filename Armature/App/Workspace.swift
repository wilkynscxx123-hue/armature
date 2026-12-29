import Foundation

enum Panel: String, Codable, CaseIterable, Identifiable {
    case preview, timeline, tools, properties, effects, media, graph, nodes, character, layers, audio, assistant, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .graph: return "Curves"
        case .audio: return "Sound"
        default: return rawValue.capitalizedFirst
        }
    }
}

/// How the panels share the screen: a panel group with tabs, or two parts with a movable divider.
indirect enum Dock: Codable, Hashable {
    case tabs([Panel], shown: Panel)
    /// `share` is the first part's portion of the space.
    case split(vertical: Bool, share: Double, Dock, Dock)

    static func one(_ p: Panel) -> Dock { .tabs([p], shown: p) }
    static func stack(_ share: Double, _ a: Dock, _ b: Dock) -> Dock { .split(vertical: true, share: share, a, b) }
    static func row(_ share: Double, _ a: Dock, _ b: Dock) -> Dock { .split(vertical: false, share: share, a, b) }
    static func tabs(_ p: Panel...) -> Dock { .tabs(p, shown: p[0]) }

    var panels: [Panel] {
        switch self {
        case .tabs(let p, _): return p
        case .split(_, _, let a, let b): return a.panels + b.panels
        }
    }

    func removing(_ p: Panel) -> Dock? {
        switch self {
        case .tabs(let all, let shown):
            let left = all.filter { $0 != p }
            return left.isEmpty ? nil : .tabs(left, shown: left.contains(shown) ? shown : left[0])
        case .split(let v, let s, let a, let b):
            switch (a.removing(p), b.removing(p)) {
            case (let x?, let y?): return .split(vertical: v, share: s, x, y)
            case (let x, let y): return x ?? y
            }
        }
    }

    enum Edge: String, CaseIterable { case centre, left, right, top, bottom }

    /// Puts a panel beside another one, or in the same tab group.
    func inserting(_ p: Panel, at target: Panel, _ edge: Edge) -> Dock {
        switch self {
        case .split(let v, let s, let a, let b):
            return .split(vertical: v, share: s, a.inserting(p, at: target, edge), b.inserting(p, at: target, edge))
        case .tabs(let all, _):
            guard all.contains(target) else { return self }
            switch edge {
            case .centre: return .tabs(all + [p], shown: p)
            case .left: return .row(0.4, .one(p), self)
            case .right: return .row(0.6, self, .one(p))
            case .top: return .stack(0.4, .one(p), self)
            case .bottom: return .stack(0.6, self, .one(p))
            }
        }
    }

    func moving(_ p: Panel, to target: Panel, _ edge: Edge) -> Dock {
        if p == target && (edge == .centre || panels.count == 1) { return self }
        if p == target, case .tabs(let g, _)? = group(with: p), g.count == 1 { return self }
        // Splitting a panel out of its own group needs a neighbour that stays behind.
        var anchor = target
        if p == target, case .tabs(let g, _)? = group(with: p) { anchor = g.first { $0 != p }! }
        guard let rest = removing(p) else { return self }
        return rest.inserting(p, at: anchor, edge)
    }

    func adding(_ p: Panel) -> Dock {
        if panels.contains(p) { return showing(p) }
        return inserting(p, at: panels.last { $0 != .preview && $0 != .timeline && $0 != .tools } ?? panels[0], panels.count > 2 ? .centre : .bottom)
    }

    func group(with p: Panel) -> Dock? {
        switch self {
        case .tabs(let all, _): return all.contains(p) ? self : nil
        case .split(_, _, let a, let b): return a.group(with: p) ?? b.group(with: p)
        }
    }

    func showing(_ p: Panel) -> Dock {
        switch self {
        case .tabs(let all, let shown): return .tabs(all, shown: all.contains(p) ? p : shown)
        case .split(let v, let s, let a, let b): return .split(vertical: v, share: s, a.showing(p), b.showing(p))
        }
    }

    /// `path` says which side to take at each divider on the way.
    func resizing(_ path: [Bool], to share: Double) -> Dock {
        guard case .split(let v, let s, let a, let b) = self else { return self }
        guard let first = path.first else { return .split(vertical: v, share: min(0.88, max(0.12, share)), a, b) }
        let rest = Array(path.dropFirst())
        return first ? .split(vertical: v, share: s, a, b.resizing(rest, to: share)) : .split(vertical: v, share: s, a.resizing(rest, to: share), b)
    }
}

/// Only the arrangement of the editor. It never touches a project.
struct Workspace: Codable, Hashable, Identifiable {
    enum Style: String, Codable { case layers, clips, effects, nodes, studio, character, pocket }
    var id: UUID
    var name: String
    var note: String
    var style: Style
    /// iPad and wide windows.
    var wide: Dock
    /// iPhone.
    var narrow: Dock
    /// Tool buttons in their order.
    var tools: [Tool]
    var trackHeight = 34.0

    private static func fixed(_ n: Int) -> UUID { UUID(uuidString: "A2000000-0000-0000-0000-00000000000\(n)")! }
    static func isPreset(_ id: UUID) -> Bool { presets.contains { $0.id == id } }

    static let standard = Workspace(
        id: fixed(1), name: "Motion", note: "Layers under a large preview, in the way Alight Motion users know", style: .layers,
        wide: .row(0.68, .stack(0.56, .one(.preview), .one(.timeline)), .stack(0.55, .tabs(.properties, .effects, .character), .tabs(.graph, .media, .audio, .assistant))),
        narrow: .stack(0.46, .one(.preview), .stack(0.5, .one(.timeline), .tabs(.tools, .properties, .effects, .graph))),
        tools: [.split, .duplicate, .delete, .keyframe, .effects, .mask, .parent, .curves, .blend, .speed, .group, .nest, .character, .null, .adjustment], trackHeight: 34)

    static let presets: [Workspace] = [
        standard,
        Workspace(id: fixed(2), name: "Clips", note: "Big buttons and one main track, in the way CapCut users know", style: .clips,
                  wide: .stack(0.62, .row(0.34, .tabs(.media, .effects, .audio, .assistant), .row(0.68, .one(.preview), .one(.properties))), .one(.timeline)),
                  narrow: .stack(0.52, .one(.preview), .stack(0.6, .one(.timeline), .tabs(.tools, .media, .effects, .audio))),
                  tools: [.split, .speed, .volume, .delete, .effects, .transition, .text, .captions, .cutout, .reverse, .freeze, .duplicate, .crop], trackHeight: 54),
        Workspace(id: fixed(3), name: "Effects", note: "The effect library stays open, in the way Blurrr users know", style: .effects,
                  wide: .row(0.3, .tabs(.effects, .media), .row(0.66, .stack(0.6, .one(.preview), .one(.timeline)), .stack(0.6, .one(.properties), .tabs(.graph, .layers, .assistant)))),
                  narrow: .stack(0.4, .one(.preview), .stack(0.42, .one(.timeline), .tabs(.effects, .properties, .tools, .graph))),
                  tools: [.effects, .presets, .keyframe, .curves, .blend, .duplicate, .split, .delete, .mask, .adjustment], trackHeight: 30),
        Workspace(id: fixed(4), name: "Nodes", note: "Effects as a connected graph, in the way Node Video users know", style: .nodes,
                  wide: .row(0.52, .stack(0.58, .one(.preview), .one(.timeline)), .stack(0.62, .one(.nodes), .tabs(.properties, .effects, .graph, .assistant))),
                  narrow: .stack(0.36, .one(.preview), .stack(0.62, .tabs(.nodes, .properties, .effects), .tabs(.timeline, .tools))),
                  tools: [.nodes, .effects, .keyframe, .curves, .blend, .parent, .mask, .split, .duplicate, .delete], trackHeight: 28),
        Workspace(id: fixed(5), name: "Studio", note: "Layer list, curves and compositions, in the way After Effects users know", style: .studio,
                  wide: .stack(0.56, .row(0.24, .tabs(.effects, .media, .history), .row(0.7, .one(.preview), .tabs(.properties, .character, .assistant))), .row(0.62, .one(.timeline), .tabs(.graph, .layers, .audio))),
                  narrow: .stack(0.36, .one(.preview), .stack(0.55, .one(.timeline), .tabs(.graph, .properties, .layers, .effects, .tools))),
                  tools: [.parent, .null, .adjustment, .camera, .nest, .keyframe, .curves, .motionBlur, .mask, .blend, .split, .duplicate, .delete], trackHeight: 26),
        Workspace(id: fixed(6), name: "Character", note: "Separate, rig and animate a figure", style: .character,
                  wide: .row(0.62, .stack(0.64, .one(.preview), .one(.timeline)), .stack(0.58, .one(.character), .tabs(.layers, .properties, .graph))),
                  narrow: .stack(0.48, .one(.preview), .stack(0.55, .tabs(.character, .layers, .graph), .one(.timeline))),
                  tools: [.character, .keyframe, .curves, .parent, .effects, .duplicate, .split, .delete], trackHeight: 28),
        Workspace(id: fixed(7), name: "Pocket", note: "For one thumb: a tall preview, few large buttons, everything else one tab away", style: .pocket,
                  wide: .stack(0.7, .one(.preview), .row(0.6, .one(.timeline), .tabs(.tools, .properties, .effects))),
                  narrow: .stack(0.6, .one(.preview), .tabs(.timeline, .tools, .effects, .properties, .assistant)),
                  tools: [.split, .delete, .effects, .text, .speed, .keyframe], trackHeight: 48),
    ]

    func copy(named: String) -> Workspace { var w = self; w.id = UUID(); w.name = named; w.note = "Your own layout"; return w }
}

/// Commands with a letter on a hardware keyboard. All are pressed together with Command.
enum Shortcut: String, CaseIterable, Identifiable {
    case undo, split, duplicate, group, keyframe, cutout, marker, layout, export
    var id: String { rawValue }
    var title: String { self == .cutout ? "Remove background" : self == .marker ? "Add marker" : self == .keyframe ? "Keyframe position" : self == .layout ? "Editor layout" : rawValue.capitalizedFirst }
    var standard: String { switch self { case .undo: return "z"; case .split: return "b"; case .duplicate: return "d"; case .group: return "g"; case .keyframe: return "k"; case .cutout: return "r"; case .marker: return "m"; case .layout: return "l"; case .export: return "e" } }
}

enum Tool: String, Codable, CaseIterable, Identifiable {
    case split, duplicate, delete, rippleDelete, keyframe, curves, effects, presets, mask, parent, blend, speed, reverse, freeze, volume, transition
    case text, shape, captions, cutout, crop, group, nest, null, adjustment, camera, motionBlur, nodes, character, marker, beats
    var id: String { rawValue }
    var title: String {
        switch self {
        case .rippleDelete: return "Ripple delete"
        case .motionBlur: return "Motion blur"
        case .nest: return "Nest"
        case .null: return "Null"
        case .adjustment: return "Adjustment"
        case .cutout: return "Cut out"
        case .beats: return "Find beats"
        default: return rawValue.capitalizedFirst
        }
    }
}
