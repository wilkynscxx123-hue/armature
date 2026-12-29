import AVFoundation
import Accelerate

/// Stereo sound at 48 kHz, kept in a file that the system pages in as needed, so an hour of music does not fill memory.
final class PCM {
    static let rate = 48000.0
    private let data: Data
    /// Samples per channel.
    let count: Int
    let peaks: [Float]
    static let peakStep = 480

    /// Left and right values take turns in the file.
    init(url: URL) throws {
        data = try Data(contentsOf: url, options: .alwaysMapped)
        let total = data.count / 8
        count = total
        var p: [Float] = []
        p.reserveCapacity(total / Self.peakStep + 1)
        data.withUnsafeBytes { raw in
            let f = raw.bindMemory(to: Float.self)
            var i = 0
            while i < total {
                let n = min(Self.peakStep, total - i)
                var m: Float = 0
                vDSP_maxmgv(f.baseAddress! + i * 2, 1, &m, vDSP_Length(n * 2))
                p.append(m); i += n
            }
        }
        peaks = p
    }

    var duration: Double { Double(count) / Self.rate }

    func withSamples<R>(_ body: (UnsafeBufferPointer<Float>) -> R) -> R {
        data.withUnsafeBytes { body($0.bindMemory(to: Float.self)) }
    }

    func channels() -> (left: [Float], right: [Float]) {
        withSamples { f in
            var l = [Float](repeating: 0, count: count), r = l
            for i in 0..<count { l[i] = f[i * 2]; r[i] = f[i * 2 + 1] }
            return (l, r)
        }
    }

    static func write(_ l: [Float], _ r: [Float], to url: URL) throws {
        var out = [Float](repeating: 0, count: l.count * 2)
        for i in l.indices { out[i * 2] = l[i]; out[i * 2 + 1] = r[i] }
        try out.withUnsafeBytes { try Data($0).write(to: url, options: .atomic) }
    }

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { "This file has no sound Armature can read." }
    }

    /// Decodes the sound of an audio or video file.
    static func decode(_ source: URL, to target: URL) throws {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = asset.tracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Failure.unreadable }
        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? Failure.unreadable }
        let part = target.appendingPathExtension("part")
        FileManager.default.createFile(atPath: part.path, contents: nil)
        let file = try FileHandle(forWritingTo: part)
        defer { try? file.close(); try? FileManager.default.removeItem(at: part) }
        var first = true
        while let s = out.copyNextSampleBuffer() {
            if first {
                // A track may begin later than the picture. Silence keeps them together.
                let gap = CMSampleBufferGetPresentationTimeStamp(s).seconds
                // Written second by second: a damaged file may claim hours.
                if gap > 0.001, gap < 14400 { for at in stride(from: 0, to: Int(gap * rate), by: 48000) { try file.write(contentsOf: Data(count: min(48000, Int(gap * rate) - at) * 8)) } }
                first = false
            }
            guard let b = CMSampleBufferGetDataBuffer(s) else { continue }
            let n = CMBlockBufferGetDataLength(b)
            var d = Data(count: n)
            d.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n, destination: $0.baseAddress!) }
            try file.write(contentsOf: d)
        }
        try file.close()
        guard reader.status == .completed else { throw reader.error ?? Failure.unreadable }
        _ = try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: part, to: target)
    }
}
