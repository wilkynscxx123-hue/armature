import Foundation
import CoreGraphics

/// A file inside the project's own media folder.
struct MediaRef: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case video, image, audio }
    var id = UUID()
    var name: String
    var file: String
    var kind: Kind
    var duration = 0.0
    var width = 0.0
    var height = 0.0
    var hasAudio = false
}

struct RGBA: Codable, Hashable {
    var r, g, b: Double
    var a = 1.0
    static let white = RGBA(r: 1, g: 1, b: 1)
    static let black = RGBA(r: 0, g: 0, b: 0)
}

enum BlendMode: String, Codable, CaseIterable, Identifiable {
    case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight
    case difference, exclusion, hue, saturation, color, luminosity, add, linearBurn, divide, subtract, pinLight, vividLight, linearLight
    var id: String { rawValue }
    var filter: String {
        switch self {
        case .normal: return "CISourceOverCompositing"
        case .add: return "CIAdditionCompositing"
        default: return "CI" + rawValue.prefix(1).uppercased() + rawValue.dropFirst() + "BlendMode"
        }
    }
    var title: String {
        rawValue.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }.capitalizedFirst
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Canvas pixels from the centre of the parent, y down. Rotations are degrees; opacity and scale use 1 as neutral.
struct Transform: Codable, Hashable {
    var x = Animated(0), y = Animated(0), z = Animated(0)
    var scaleX = Animated(1), scaleY = Animated(1)
    var rotation = Animated(0), rotationX = Animated(0), rotationY = Animated(0)
    var anchorX = Animated(0), anchorY = Animated(0)
    var opacity = Animated(1)

    func is3D(at t: Double) -> Bool { z.at(t) != 0 || rotationX.at(t) != 0 || rotationY.at(t) != 0 }
}

/// Every property of a layer that can carry keyframes, so the UI, presets and assistant share one way to reach them.
enum Prop: Hashable, Codable {
    case x, y, z, scaleX, scaleY, rotation, rotationX, rotationY, anchorX, anchorY, opacity, volume, pan, speed
    case effect(UUID, String)
    case mask(UUID, MaskProp)
    case pin(UUID, PinProp)
    case textProgress

    static let transform: [Prop] = [.x, .y, .z, .scaleX, .scaleY, .rotation, .rotationX, .rotationY, .anchorX, .anchorY, .opacity]
}
enum MaskProp: String, Codable, CaseIterable { case x, y, width, height, rotation, feather, expansion, opacity }
enum PinProp: String, Codable, CaseIterable { case x, y, rotation }

struct Point: Codable, Hashable {
    var x, y: Double
    var cg: CGPoint { CGPoint(x: x, y: y) }
}
extension Point { init(_ p: CGPoint) { self.init(x: p.x, y: p.y) } }

/// A path point with Bezier handles, both relative to the point.
struct PathPoint: Codable, Hashable {
    var p: Point
    var handleIn = Point(x: 0, y: 0)
    var handleOut = Point(x: 0, y: 0)
}

struct Mask: Codable, Hashable, Identifiable {
    enum Shape: String, Codable, CaseIterable { case ellipse, rectangle, path }
    enum Mode: String, Codable, CaseIterable { case add, subtract, intersect }
    var id = UUID()
    var shape: Shape
    var mode = Mode.add
    var inverted = false
    /// In layer pixels from the mask centre; only used by `.path`.
    var points: [PathPoint] = []
    var x = Animated(0), y = Animated(0), width = Animated(400), height = Animated(400)
    var rotation = Animated(0), feather = Animated(0), expansion = Animated(0), opacity = Animated(1)

    subscript(_ p: MaskProp) -> Animated {
        get {
            switch p {
            case .x: return x
            case .y: return y
            case .width: return width
            case .height: return height
            case .rotation: return rotation
            case .feather: return feather
            case .expansion: return expansion
            case .opacity: return opacity
            }
        }
        set {
            switch p {
            case .x: x = newValue
            case .y: y = newValue
            case .width: width = newValue
            case .height: height = newValue
            case .rotation: rotation = newValue
            case .feather: feather = newValue
            case .expansion: expansion = newValue
            case .opacity: opacity = newValue
            }
        }
    }
}

struct EffectInstance: Codable, Hashable, Identifiable {
    var id = UUID()
    var effect: String
    var enabled = true
    var values: [String: Animated] = [:]
}

/// A puppet pin: where it was placed on the artwork, and where it is now. Layer pixels from the layer centre.
struct Pin: Codable, Hashable, Identifiable {
    var id = UUID()
    var name = "Pin"
    var rest: Point
    var x: Animated, y: Animated, rotation = Animated(0)
    init(at p: Point, name: String = "Pin") {
        self.name = name; rest = p; x = Animated(p.x); y = Animated(p.y)
    }
    subscript(_ p: PinProp) -> Animated {
        get { p == .x ? x : p == .y ? y : rotation }
        set { switch p { case .x: x = newValue; case .y: y = newValue; case .rotation: rotation = newValue } }
    }
}

struct Puppet: Codable, Hashable {
    var pins: [Pin] = []
    /// 0 leaves the artwork alone, 1 follows the pins fully.
    var strength = 1.0
    /// Higher keeps the influence of a pin closer to it.
    var stiffness = 2.0
}

struct TextSpec: Codable, Hashable {
    enum Align: String, Codable, CaseIterable { case left, center, right }
    enum Unit: String, Codable, CaseIterable { case whole, line, word, character }
    enum Move: String, Codable, CaseIterable { case none, fade, rise, drop, scale, spin, blurIn, slide, wave, typewriter, scatter, stretch }
    var text = "Text"
    var font = "HelveticaNeue-Bold"
    var size = 120.0
    var tracking = 0.0
    var lineSpacing = 1.0
    var align = Align.center
    var color = RGBA.white
    var gradientTo: RGBA?
    var gradientAngle = 90.0
    var strokeWidth = 0.0
    var strokeColor = RGBA.black
    var shadowOpacity = 0.0, shadowBlur = 12.0, shadowX = 0.0, shadowY = 8.0
    var extrude = 0.0, extrudeAngle = 45.0, extrudeColor = RGBA(r: 0.2, g: 0.18, b: 0.16)
    var move = Move.none
    var unit = Unit.character
    /// Seconds each unit takes, and the delay between neighbours.
    var moveDuration = 0.5, stagger = 0.04
    /// 0 is before the reveal, 1 fully shown. nil plays the reveal from the layer's start.
    var progress: Animated?
}

struct ShapeSpec: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable { case rectangle, ellipse, polygon, star, line, path }
    var kind = Kind.rectangle
    var width = 400.0, height = 400.0
    var corner = 0.0
    var sides = 5
    var innerRadius = 0.5
    var fill: RGBA? = RGBA(r: 0.93, g: 0.35, b: 0.2)
    var stroke: RGBA?
    var strokeWidth = 8.0
    var points: [PathPoint] = []
    var closed = true
}

enum LayerContent: Codable, Hashable {
    case media(UUID)
    case text(TextSpec)
    case shape(ShapeSpec)
    case solid(RGBA)
    case adjustment
    case null
    case comp(UUID)
    case camera(zoom: Double)
}

enum FrameMode: String, Codable, CaseIterable { case nearest, blend, flow }

struct KeySpec: Codable, Hashable {
    enum Kind: String, Codable, CaseIterable { case chroma, luma }
    var kind = Kind.chroma
    var color = RGBA(r: 0, g: 0.85, b: 0.2)
    var tolerance = 0.3, softness = 0.1, spill = 0.5
    var inverted = false
}

struct AudioFX: Codable, Hashable {
    /// Decibels for 60, 230, 910, 3600 and 14000 Hz.
    var eq = [0.0, 0.0, 0.0, 0.0, 0.0]
    var reverb = 0.0
    var echo = 0.0, echoTime = 0.3
    /// Semitones.
    var pitch = 0.0
    var denoise = 0.0
    var voice = 0.0
    var keepPitch = true
    var isNeutral: Bool { eq.allSatisfy { $0 == 0 } && reverb == 0 && echo == 0 && pitch == 0 && denoise == 0 && voice == 0 }
}

/// Which part of a character an image layer shows, so rigging and animation presets can find it.
struct PartTag: Codable, Hashable {
    var part: BodyPart
    /// File name of a mask that marks pixels the app invented behind other parts.
    var rebuiltMask: String?
    /// The picture it was cut from, and where in it this part's top left corner lies.
    var source: UUID?
    var x = 0.0, y = 0.0
    /// The same for all parts of one figure.
    var figure: UUID?
}

struct Look: Codable, Hashable { var file: String; var name: String; var amount = 1.0 }

struct Layer: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var content: LayerContent
    /// Where the layer sits in its composition.
    var start = 0.0
    var duration = 5.0
    /// Content time at `start`. Trimming or splitting changes this and never touches keyframes.
    var inset = 0.0
    /// Source time shown at content time 0.
    var sourceStart = 0.0
    /// Playback rate over content time. Negative plays backwards, 0 freezes.
    var speed = Animated(1)
    var frameMode = FrameMode.nearest
    var transform = Transform()
    var parent: UUID?
    var blend = BlendMode.normal
    var masks: [Mask] = []
    /// Uses the layer directly above as a matte.
    var matte: Matte?
    var key: KeySpec?
    var effects: [EffectInstance] = []
    /// When set, this graph replaces `effects`.
    var graph: NodeGraph?
    var puppet: Puppet?
    var part: PartTag?
    /// File name of a person or subject mask made by background removal: a picture, or a video that begins at source time `cutoutStart`.
    var cutout: String?
    var cutoutStart = 0.0
    var motionBlur = false
    var look: Look?
    var volume = Animated(1), pan = Animated(0)
    var audio = AudioFX()
    var hidden = false, locked = false, muted = false
    var color = 0
    var group: UUID?

    enum Matte: String, Codable, CaseIterable { case alpha, alphaInverted, luma, lumaInverted }

    var end: Double { start + duration }
    func contentTime(_ t: Double) -> Double { t - start + inset }
    func isActive(at t: Double) -> Bool { t >= start - 1e-6 && t < end - 1e-6 }
    func sourceTime(content c: Double) -> Double { sourceStart + speed.integral(to: c) }
    var mediaID: UUID? { if case .media(let id) = content { return id } else { return nil } }
    var compID: UUID? { if case .comp(let id) = content { return id } else { return nil } }

    subscript(_ p: Prop) -> Animated? {
        get {
            switch p {
            case .x: return transform.x
            case .y: return transform.y
            case .z: return transform.z
            case .scaleX: return transform.scaleX
            case .scaleY: return transform.scaleY
            case .rotation: return transform.rotation
            case .rotationX: return transform.rotationX
            case .rotationY: return transform.rotationY
            case .anchorX: return transform.anchorX
            case .anchorY: return transform.anchorY
            case .opacity: return transform.opacity
            case .volume: return volume
            case .pan: return pan
            case .speed: return speed
            case .effect(let id, let key):
                guard let e = effects.first(where: { $0.id == id }) ?? graph?.effect(id) else { return nil }
                return e.values[key] ?? EffectLibrary.byID[e.effect]?.param(key).map { Animated($0.initial) }
            case .mask(let id, let m): return masks.first { $0.id == id }?[m]
            case .pin(let id, let m): return puppet?.pins.first { $0.id == id }?[m]
            case .textProgress:
                if case .text(let s) = content { return s.progress ?? Animated(1) }
                return nil
            }
        }
        set {
            guard let v = newValue else { return }
            switch p {
            case .x: transform.x = v
            case .y: transform.y = v
            case .z: transform.z = v
            case .scaleX: transform.scaleX = v
            case .scaleY: transform.scaleY = v
            case .rotation: transform.rotation = v
            case .rotationX: transform.rotationX = v
            case .rotationY: transform.rotationY = v
            case .anchorX: transform.anchorX = v
            case .anchorY: transform.anchorY = v
            case .opacity: transform.opacity = v
            case .volume: volume = v
            case .pan: pan = v
            case .speed: speed = v
            case .effect(let id, let key):
                if let i = effects.firstIndex(where: { $0.id == id }) { effects[i].values[key] = v }
                graph?.setEffect(id) { $0.values[key] = v }
            case .mask(let id, let m):
                if let i = masks.firstIndex(where: { $0.id == id }) { masks[i][m] = v }
            case .pin(let id, let m):
                if let i = puppet?.pins.firstIndex(where: { $0.id == id }) { puppet?.pins[i][m] = v }
            case .textProgress:
                if case .text(var s) = content { s.progress = v; content = .text(s) }
            }
        }
    }

    /// Properties that hold keyframes now.
    var animatedProps: [Prop] {
        var all = Prop.transform + [.volume, .pan, .speed, .textProgress]
        for e in effects { all += e.values.keys.sorted().map { .effect(e.id, $0) } }
        for e in graph?.effects ?? [] { all += e.values.keys.sorted().map { .effect(e.id, $0) } }
        for m in masks { all += MaskProp.allCases.map { .mask(m.id, $0) } }
        for p in puppet?.pins ?? [] { all += PinProp.allCases.map { .pin(p.id, $0) } }
        return all.filter { self[$0]?.isAnimated == true }
    }
}

/// An effect network for one layer. Evaluation starts at `output` and pulls its inputs.
struct NodeGraph: Codable, Hashable {
    enum Kind: Codable, Hashable {
        case source
        /// The picture of another layer in the same composition.
        case layer(UUID)
        case effect(EffectInstance)
        case merge(BlendMode, amount: Double)
        /// Keeps input 0 where input 1 is bright.
        case matte
        case output
        var inputs: Int {
            switch self {
            case .source, .layer: return 0
            case .effect, .output: return 1
            case .merge, .matte: return 2
            }
        }
    }
    struct Node: Codable, Hashable, Identifiable {
        var id = UUID()
        var kind: Kind
        var x = 0.0, y = 0.0
    }
    struct Wire: Codable, Hashable { var from: UUID; var to: UUID; var input: Int }
    var nodes: [Node] = []
    var wires: [Wire] = []

    init(nodes: [Node] = [], wires: [Wire] = []) { self.nodes = nodes; self.wires = wires }

    /// The same look as a plain effect stack.
    init(stack: [EffectInstance]) {
        nodes = [Node(kind: .source, x: 40, y: 120)]
        for (i, e) in stack.enumerated() { nodes.append(Node(kind: .effect(e), x: 40 + Double(i + 1) * 180, y: 120)) }
        nodes.append(Node(kind: .output, x: 40 + Double(stack.count + 1) * 180, y: 120))
        for i in 1..<nodes.count { wires.append(Wire(from: nodes[i - 1].id, to: nodes[i].id, input: 0)) }
    }

    var effects: [EffectInstance] { nodes.compactMap { if case .effect(let e) = $0.kind { return e } else { return nil } } }
    func effect(_ id: UUID) -> EffectInstance? { effects.first { $0.id == id } }
    mutating func setEffect(_ id: UUID, _ change: (inout EffectInstance) -> Void) {
        for i in nodes.indices { if case .effect(var e) = nodes[i].kind, e.id == id { change(&e); nodes[i].kind = .effect(e) } }
    }

    func reaches(_ target: UUID, from start: UUID) -> Bool {
        var seen = Set<UUID>(), queue = [start]
        while let n = queue.popLast() {
            if n == target { return true }
            if seen.insert(n).inserted { queue += wires.filter { $0.from == n }.map(\.to) }
        }
        return false
    }

    /// Connects two nodes, replacing whatever fed that input. Refuses loops.
    @discardableResult
    mutating func connect(_ from: UUID, to: UUID, input: Int = 0) -> Bool {
        guard let a = nodes.first(where: { $0.id == from }), let b = nodes.first(where: { $0.id == to }),
              a.kind != .output, input >= 0, input < b.kind.inputs, !reaches(from, from: to) else { return false }
        wires.removeAll { $0.to == to && $0.input == input }
        wires.append(Wire(from: from, to: to, input: input))
        return true
    }

    /// Removes a node and joins its first input to whatever it fed.
    mutating func remove(_ id: UUID) {
        guard let n = nodes.first(where: { $0.id == id }), n.kind != .output, n.kind != .source else { return }
        let feed = wires.first { $0.to == id && $0.input == 0 }?.from
        for w in wires where w.from == id {
            if let feed { wires.append(Wire(from: feed, to: w.to, input: w.input)) }
        }
        wires.removeAll { $0.from == id || $0.to == id }
        nodes.removeAll { $0.id == id }
    }
}

struct Marker: Codable, Hashable, Identifiable {
    var id = UUID()
    var time: Double
    var name = ""
    var color = 0
    var isBeat = false
}

struct Composition: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var width: Double, height: Double
    /// Front layer first, as the timeline lists them.
    var layers: [Layer] = []
    var markers: [Marker] = []
    var background: RGBA? = .black

    var size: CGSize { CGSize(width: width, height: height) }
    var duration: Double { layers.map(\.end).max() ?? 0 }
    func layer(_ id: UUID) -> Layer? { layers.first { $0.id == id } }
    func index(_ id: UUID) -> Int? { layers.firstIndex { $0.id == id } }
}

struct Project: Codable, Hashable, Identifiable {
    var version = 1
    var id = UUID()
    var name: String
    var fps = 30.0
    var created = Date()
    var modified = Date()
    var media: [MediaRef] = []
    var comps: [Composition]
    var root: UUID

    init(name: String, width: Double = 1080, height: Double = 1920, fps: Double = 30) {
        self.name = name
        self.fps = fps
        let c = Composition(name: "Main", width: width, height: height)
        comps = [c]
        root = c.id
    }

    func comp(_ id: UUID) -> Composition? { comps.first { $0.id == id } }
    func mediaRef(_ id: UUID) -> MediaRef? { media.first { $0.id == id } }
    var rootComp: Composition { comp(root) ?? comps[0] }
}
