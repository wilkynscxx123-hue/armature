import AVFoundation
import CryptoKit

/// Adds up every sound in a project. Preview and export use the same samples.
final class Mixer {
    let media: URL
    private let cache: URL
    private var loaded: [String: PCM] = [:]
    private let lock = NSLock()

    init(media: URL) {
        self.media = media
        cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sound", isDirectory: true)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    }

    private func cached(_ key: String, _ make: (URL) throws -> Void) throws -> PCM {
        lock.lock(); defer { lock.unlock() }
        if let p = loaded[key] { return p }
        let name = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let url = cache.appendingPathComponent(name + ".pcm")
        if !FileManager.default.fileExists(atPath: url.path) { try make(url) }
        let p = try PCM(url: url)
        if loaded.count > 40 { loaded.removeAll() }
        loaded[key] = p
        return p
    }

    func source(_ ref: MediaRef) throws -> PCM {
        let url = media.appendingPathComponent(ref.file)
        return try cached("raw \(ref.id) \(ref.file)") { try PCM.decode(url, to: $0) }
    }

    private func treated(_ ref: MediaRef, _ fx: AudioFX) throws -> PCM {
        let raw = try source(ref)
        if fx.isNeutral || fx == { var n = AudioFX(); n.pitch = fx.pitch; n.keepPitch = fx.keepPitch; return n }() { return raw }
        return try cached("fx \(ref.id) \(fx.eq) \(fx.reverb) \(fx.echo) \(fx.echoTime) \(fx.denoise) \(fx.voice)") {
            let (l, r) = raw.channels()
            let out = SoundFX.process(l, r, fx)
            try PCM.write(out.0, out.1, to: $0)
        }
    }

    /// The sound of a layer over its content time, and the content time where it begins.
    private func clip(_ l: Layer, _ ref: MediaRef) throws -> (PCM, (Int) -> Int?) {
        let base = try treated(ref, l.audio)
        let plain = !l.speed.isAnimated && l.speed.base == 1 && l.audio.pitch == 0
        if plain {
            let offset = Int(((l.sourceStart + l.inset) * PCM.rate).rounded())
            return (base, { let i = $0 + offset; return i >= 0 && i < base.count ? i : nil })
        }
        let count = Int((l.duration * PCM.rate).rounded())
        let keys = l.speed.keys.map { "\($0.time),\($0.value),\($0.ease),\($0.hold)" }.joined(separator: ";")
        let fx = l.audio
        let key = "clip \(ref.id) \(fx.eq) \(fx.reverb) \(fx.echo) \(fx.echoTime) \(fx.denoise) \(fx.voice) \(fx.pitch) \(fx.keepPitch) \(l.speed.base) \(keys) \(l.inset) \(l.sourceStart) \(count)"
        let done = try cached(key) { url in
            // Sampling the curve every 5 ms is exact enough and avoids integrating it for every sample.
            let step = 240, points = (0...(count / step + 2)).map { l.sourceTime(content: l.inset + Double($0 * step) / PCM.rate) * PCM.rate }
            func position(_ i: Int) -> Double { let k = i / step, f = Double(i % step) / Double(step); return points[k] * (1 - f) + points[k + 1] * f }
            let out: ([Float], [Float]) = base.withSamples { s in
                if fx.keepPitch || fx.pitch != 0 {
                    // Holding pitch at extreme speeds only makes noise, so silence stands in for a frozen picture.
                    let made = SoundFX.stretch(s, frames: base.count, count: count, pitch: pow(2, fx.pitch / 12), position: position)
                    return fadeFrozen(made, position)
                }
                var a = [Float](repeating: 0, count: count), b = a
                for i in 0..<count {
                    let p = position(i), n = Int(p.rounded(.down))
                    guard n >= 0, n + 1 < base.count else { continue }
                    let f = Float(p - Double(n))
                    a[i] = s[n * 2] * (1 - f) + s[n * 2 + 2] * f; b[i] = s[n * 2 + 1] * (1 - f) + s[n * 2 + 3] * f
                }
                return fadeFrozen((a, b), position)
            }
            try PCM.write(out.0, out.1, to: url)
        }
        return (done, { $0 >= 0 && $0 < done.count ? $0 : nil })
    }

    private func fadeFrozen(_ x: ([Float], [Float]), _ position: (Int) -> Double) -> ([Float], [Float]) {
        var (l, r) = x
        var gain: Float = 1
        for i in l.indices {
            if i % 240 == 0 {
                let v = abs(position(min(i + 240, l.count - 1)) - position(i)) / 240
                gain = Float(min(1, v / 0.08))
            }
            l[i] *= gain; r[i] *= gain
        }
        return (l, r)
    }

    private struct Voice { var layer: Layer; var ref: MediaRef; var offset: Double; var from: Double; var to: Double; var gain: Double }

    /// Every sounding layer, with nested compositions laid out on the main timeline.
    private func voices(_ p: Project, _ c: Composition, offset: Double, from: Double, to: Double, gain: Double, depth: Int) -> [Voice] {
        guard depth < 8 else { return [] }
        return c.layers.flatMap { l -> [Voice] in
            guard !l.muted else { return [] }
            let a = max(from, offset + l.start), b = min(to, offset + l.end)
            guard b > a else { return [] }
            if let id = l.compID, let inner = p.comp(id) {
                // shortcut: a nested composition's sound plays at normal speed, add a rendered clip when someone retimes one.
                return voices(p, inner, offset: offset + l.start - l.inset - l.sourceStart, from: a, to: b, gain: gain * l.volume.base, depth: depth + 1)
            }
            guard let id = l.mediaID, let ref = p.mediaRef(id), ref.hasAudio else { return [] }
            return [Voice(layer: l, ref: ref, offset: offset, from: a, to: b, gain: gain)]
        }
    }

    /// `count` stereo samples from sample `first` of the timeline.
    func render(_ p: Project, comp: UUID? = nil, first: Int, count: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: count), right = left
        guard let c = p.comp(comp ?? p.root) else { return (left, right) }
        let t0 = Double(first) / PCM.rate, t1 = Double(first + count) / PCM.rate
        for v in voices(p, c, offset: 0, from: 0, to: .infinity, gain: 1, depth: 0) where v.to > t0 && v.from < t1 {
            guard let (pcm, index) = try? clip(v.layer, v.ref) else { continue }
            let begin = Int((v.from * PCM.rate).rounded()), end = Int((v.to * PCM.rate).rounded())
            let zero = Int(((v.offset + v.layer.start) * PCM.rate).rounded())
            let fade = 96
            pcm.withSamples { s in
                var gl: Float = 0, gr: Float = 0
                for i in max(0, begin - first)..<min(count, max(0, end - first)) {
                    let at = first + i
                    if i % 64 == 0 || i == max(0, begin - first) {
                        let time = v.layer.contentTime(Double(at) / PCM.rate - v.offset)
                        let g = max(0, v.layer.volume.at(time)) * v.gain, pan = max(-1, min(1, v.layer.pan.at(time)))
                        gl = Float(g * min(1, 1 - pan)); gr = Float(g * min(1, 1 + pan))
                    }
                    guard let n = index(at - zero) else { continue }
                    // Two milliseconds at each cut stop it from clicking.
                    let edge = Float(min(fade, min(at - begin, end - 1 - at))) / Float(fade)
                    left[i] += s[n * 2] * gl * edge; right[i] += s[n * 2 + 1] * gr * edge
                }
            }
        }
        // Soft limiting instead of harsh clipping when many tracks add up.
        func limit(_ x: Float) -> Float { abs(x) <= 0.8 ? x : (x < 0 ? -1 : 1) * (0.8 + 0.2 * tanhf((abs(x) - 0.8) / 0.2)) }
        for i in 0..<count { left[i] = limit(left[i]); right[i] = limit(right[i]) }
        return (left, right)
    }

    func hasSound(_ p: Project) -> Bool { !voices(p, p.rootComp, offset: 0, from: 0, to: .infinity, gain: 1, depth: 0).isEmpty }
}
