import Foundation

// Files can be damaged, or made to do harm. Everything read from one passes through here before the editor uses it.

extension String {
    /// Safe as a file name: no folders, no hidden files, not too long.
    var fileName: String {
        let s = components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines)).joined(separator: "-")
        let t = String(s.drop { $0 == "." || $0 == " " }.prefix(60)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "Armature" : t
    }
    /// Names one file directly inside a project's media folder.
    var isPlainFile: Bool { !isEmpty && count < 200 && !hasPrefix(".") && !contains("/") && !contains("\\") && !contains("\0") }
}

extension Double {
    func within(_ r: ClosedRange<Double>) -> Double { isFinite ? Swift.min(r.upperBound, Swift.max(r.lowerBound, self)) : Swift.max(r.lowerBound, Swift.min(r.upperBound, 0)) }
}

extension Animated {
    private enum Parts: String, CodingKey { case base, keys }
    /// Puts keyframes in order, drops two at the same moment and keeps numbers in a range that arithmetic can stand.
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: Parts.self), most = -1e6...1e6
        var keys: [Keyframe] = []
        for var k in (try c.decodeIfPresent([Keyframe].self, forKey: .keys) ?? []).sorted(by: { $0.time < $1.time }) {
            k.time = k.time.within(most); k.value = k.value.within(most)
            k.ease = Ease(x1: k.ease.x1.within(0...1), y1: k.ease.y1.within(-10...10), x2: k.ease.x2.within(0...1), y2: k.ease.y2.within(-10...10))
            if keys.last?.time != k.time { keys.append(k) }
        }
        self.init(try c.decode(Double.self, forKey: .base).within(most), keys: keys)
    }
    func within(_ r: ClosedRange<Double>) -> Animated { Animated(base.within(r), keys: keys.map { var k = $0; k.value = k.value.within(r); return k }) }
}

extension EffectInstance {
    /// Only effects and settings this version has, inside the ranges of their sliders.
    var checked: EffectInstance? {
        guard let d = EffectLibrary.byID[effect] else { return nil }
        var e = self
        e.values = values.reduce(into: [:]) { out, v in if let p = d.param(v.key) { out[v.key] = v.value.within(p.range) } }
        return e
    }
}

extension UserPreset {
    enum Problem: LocalizedError {
        case tooLarge, nothing
        var errorDescription: String? { self == .tooLarge ? "This file is too large to be a preset." : "This preset uses no effects that Armature knows." }
    }
    /// Reads a preset someone shared.
    static func read(_ data: Data) throws -> UserPreset {
        guard data.count < 4 << 20 else { throw Problem.tooLarge }
        var p = try JSONDecoder().decode(UserPreset.self, from: data)
        p.id = UUID(); p.name = String(p.name.prefix(60)); p.collection = String(p.collection.prefix(60)); p.length = p.length.within(0...36000)
        p.effects = Array(p.effects.compactMap(\.checked).prefix(40))
        guard !p.effects.isEmpty || p.transform != nil else { throw Problem.nothing }
        return p
    }
}

extension Project {
    /// Throws when there is nothing to open; repairs everything else.
    mutating func check() throws {
        guard !comps.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if comp(root) == nil { root = comps[0].id }
        fps = fps.within(1...240)
        media.removeAll { !$0.file.isPlainFile }
        for i in media.indices { media[i].width = media[i].width.within(1...16384); media[i].height = media[i].height.within(1...16384); media[i].duration = media[i].duration.within(0...360000) }
        for i in comps.indices {
            comps[i].width = comps[i].width.within(16...8192); comps[i].height = comps[i].height.within(16...8192)
            comps[i].markers = comps[i].markers.filter { $0.time.isFinite && abs($0.time) < 1e6 }
            for k in comps[i].layers.indices { comps[i].layers[k].check() }
        }
    }
}

extension Layer {
    fileprivate mutating func check() {
        start = start.within(-360000...360000); duration = duration.within(0.001...360000); inset = inset.within(-360000...360000)
        sourceStart = sourceStart.within(-1e6...1e6); cutoutStart = cutoutStart.within(-1e6...1e6); speed = speed.within(-100...100)
        if cutout?.isPlainFile == false { cutout = nil }
        if part?.rebuiltMask?.isPlainFile == false { part?.rebuiltMask = nil }
        if look?.file.isPlainFile == false { look = nil }
        effects.removeAll { EffectLibrary.byID[$0.effect] == nil }
        switch content {
        case .text(var s): s.size = s.size.within(1...4000); s.strokeWidth = s.strokeWidth.within(0...1000); s.shadowBlur = s.shadowBlur.within(0...1000); s.extrude = s.extrude.within(0...1000); content = .text(s)
        case .shape(var s): s.width = s.width.within(1...16384); s.height = s.height.within(1...16384); s.strokeWidth = s.strokeWidth.within(0...4000); s.sides = min(100, max(3, s.sides)); content = .shape(s)
        default: break
        }
    }
}
