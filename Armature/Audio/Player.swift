import AVFoundation

/// Plays the mix a little ahead of the picture. The sound card's clock drives the preview, so picture and sound cannot drift apart.
final class Player {
    private let engine = AVAudioEngine(), node = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: PCM.rate, channels: 2)!
    private let work = DispatchQueue(label: "sound", qos: .userInteractive)
    private var token = 0
    private var origin = 0.0, startedAt: CFTimeInterval = 0
    private(set) var isPlaying = false
    /// While a voice is recorded the recorder owns the sound session.
    static var isRecording = false, isSilent = false

    init() {
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }

    var time: Double {
        guard isPlaying else { return origin }
        if let n = node.lastRenderTime, n.isSampleTimeValid, let p = node.playerTime(forNodeTime: n) { return origin + max(0, Double(p.sampleTime) / p.sampleRate) }
        return origin + (engine.isRunning ? 0 : CACurrentMediaTime() - startedAt)
    }

    func play(_ project: Project, comp: UUID, from t: Double, mixer: Mixer) {
        stop()
        origin = t; startedAt = CACurrentMediaTime(); isPlaying = true
        token += 1
        let mine = token, chunk = 9600
        node.volume = Self.isSilent ? 0 : 1
        if !Self.isRecording { try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers) }
        try? AVAudioSession.sharedInstance().setActive(true)
        try? engine.start()
        guard engine.isRunning else { return }
        var next = Int((t * PCM.rate).rounded())
        func fill() {
            guard self.token == mine else { return }
            let s = mixer.render(project, comp: comp, first: next, count: chunk)
            next += chunk
            guard self.token == mine, let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)) else { return }
            b.frameLength = AVAudioFrameCount(chunk)
            s.left.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: chunk) }
            s.right.withUnsafeBufferPointer { b.floatChannelData![1].update(from: $0.baseAddress!, count: chunk) }
            node.scheduleBuffer(b) { [weak self] in self?.work.async { fill() } }
        }
        work.async { [self] in
            for _ in 0..<3 { fill() }
            if token == mine { node.play() }
        }
    }

    func stop() {
        origin = time; isPlaying = false; token += 1
        node.stop()
    }

    func seek(_ t: Double) { if !isPlaying { origin = t } }
}
