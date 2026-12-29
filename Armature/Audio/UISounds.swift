import AVFoundation

enum UISound: String, CaseIterable, Identifiable {
    case tap, menuOpen, menuClose, success, error, addLayer, effect, keyframe, save, exportDone, panel, workspace, assistantDone
    var id: String { rawValue }
    var title: String { rawValue.reduce(into: "") { $0 += $1.isUppercase ? " " + $1.lowercased() : String($1) }.capitalizedFirst }
}

/// Interface sounds, made from scratch when first needed: struck wood, a film splicer, small metal joints. All are short and soft.
final class Sounds {
    static let shared = Sounds()
    var volume = 0.5
    private let engine = AVAudioEngine()
    private let nodes = (0..<4).map { _ in AVAudioPlayerNode() }
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    private var ready: [UISound: AVAudioPCMBuffer] = [:]
    private var next = 0, last: (UISound, CFTimeInterval)?
    private let work = DispatchQueue(label: "ui sound", qos: .userInteractive)

    private init() {
        for n in nodes { engine.attach(n); engine.connect(n, to: engine.mainMixerNode, format: format) }
    }

    func play(_ s: UISound) {
        let v = volume, now = CACurrentMediaTime()
        guard v > 0 else { return }
        // The same sound twice within 60 ms would only be heard as a click.
        if let l = last, l.0 == s, now - l.1 < 0.06 { return }
        last = (s, now)
        work.async { [self] in
            if !engine.isRunning {
                // Ambient keeps the user's music playing and obeys the silent switch.
                if AVAudioSession.sharedInstance().category != .playback { try? AVAudioSession.sharedInstance().setCategory(.ambient, options: .mixWithOthers) }
                try? engine.start()
            }
            guard engine.isRunning else { return }
            let b = ready[s] ?? buffer(Self.samples(s))
            ready[s] = b
            let n = nodes[next]; next = (next + 1) % nodes.count
            n.volume = Float(v * v)
            n.scheduleBuffer(b, at: nil, options: .interrupts)
            n.play()
        }
    }

    private func buffer(_ x: [Float]) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(x.count))!
        b.frameLength = AVAudioFrameCount(x.count)
        x.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: x.count) }
        return b
    }

    static func samples(_ s: UISound) -> [Float] {
        var out = [Float](repeating: 0, count: 44100)
        var seed: UInt64 = 99
        func noise() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 23) - 1 }
        /// Struck bar: a few overtones that are not in tune with each other, each dying faster than the one below.
        func strike(_ at: Double, _ f: Double, _ decay: Double, _ level: Double, _ over: [Double] = [1, 2.76, 5.4]) {
            for i in Int(at * 44100)..<out.count {
                let t = Double(i) / 44100 - at
                if t > decay * 7 { break }
                for (k, o) in over.enumerated() where f * o < 16000 { out[i] += Float(level / pow(2.2, Double(k)) * sin(2 * .pi * f * o * t) * exp(-t / (decay / Double(k * 2 + 1))) * min(1, t * 2500)) }
            }
        }
        func click(_ at: Double, _ decay: Double, _ level: Double, _ soft: Double) {
            var low = 0.0
            for i in Int(at * 44100)..<out.count { let t = Double(i) / 44100 - at; if t > decay * 7 { break }; low += (noise() - low) * soft; out[i] += Float(low * level * exp(-t / decay)) }
        }
        /// Air moving past: noise whose brightness rises or falls.
        func air(_ at: Double, _ length: Double, _ level: Double, _ from: Double, _ to: Double) {
            var low = 0.0, low2 = 0.0
            for i in Int(at * 44100)..<min(out.count, Int((at + length) * 44100)) {
                let p = (Double(i) / 44100 - at) / length, k = from + (to - from) * p
                low += (noise() - low) * k; low2 += (low - low2) * k
                out[i] += Float(low2 * level * pow(sin(.pi * p), 1.5))
            }
        }
        switch s {
        case .tap: click(0, 0.0025, 0.35, 0.6); strike(0, 1150, 0.012, 0.16)
        case .menuOpen: air(0, 0.16, 0.5, 0.04, 0.3); strike(0.05, 520, 0.05, 0.12); strike(0.1, 780, 0.06, 0.1)
        case .menuClose: air(0, 0.12, 0.4, 0.28, 0.04); strike(0.03, 430, 0.04, 0.12)
        case .success: strike(0, 587, 0.13, 0.16); strike(0.085, 880, 0.2, 0.15)
        case .error: strike(0, 208, 0.06, 0.24, [1, 1.5]); strike(0.09, 185, 0.08, 0.22, [1, 1.5])
        case .addLayer: click(0, 0.006, 0.3, 0.25); strike(0.004, 330, 0.05, 0.22)
        case .effect: air(0, 0.2, 0.45, 0.05, 0.45); strike(0.12, 1320, 0.14, 0.07); strike(0.15, 1760, 0.16, 0.05)
        case .keyframe: strike(0, 1980, 0.03, 0.13); click(0, 0.0015, 0.2, 0.8)
        case .save: click(0, 0.004, 0.3, 0.35); click(0.07, 0.005, 0.38, 0.22); strike(0.07, 260, 0.04, 0.16)
        case .exportDone: strike(0, 392, 0.22, 0.13); strike(0.1, 587, 0.24, 0.13); strike(0.2, 784, 0.34, 0.14); strike(0.2, 1175, 0.3, 0.05)
        case .panel: air(0, 0.11, 0.35, 0.05, 0.16); click(0.075, 0.004, 0.16, 0.3)
        case .workspace: air(0, 0.24, 0.45, 0.03, 0.2); strike(0.15, 294, 0.07, 0.14); strike(0.2, 440, 0.08, 0.11)
        case .assistantDone: strike(0, 659, 0.12, 0.11); strike(0.07, 988, 0.14, 0.09); strike(0.14, 1319, 0.2, 0.07)
        }
        let peak = out.map(abs).max() ?? 0
        if peak > 0.7 { for i in out.indices { out[i] *= 0.7 / peak } }
        let end = (out.lastIndex { abs($0) > 0.0004 } ?? 0) + 1
        // Fades out over the last 20 ms, so none ends in a click.
        var x = Array(out[0..<max(441, end)]); let tail = min(882, x.count / 2)
        for i in 0..<tail { x[x.count - 1 - i] *= Float(i) / Float(tail) }
        return x
    }
}
