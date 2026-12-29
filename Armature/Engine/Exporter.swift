import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct ExportSettings: Codable, Hashable {
    enum Format: String, Codable, CaseIterable, Identifiable {
        case mp4, hevc, mov, gif, png, m4a, wav
        var id: String { rawValue }
        var title: String {
            switch self {
            case .mp4: return "MP4 (H.264)"
            case .hevc: return "MP4 (HEVC)"
            case .mov: return AVVideoCodecType.proRes422.works ? "MOV (ProRes)" : "MOV (HEVC)"
            case .gif: return "GIF"
            case .png: return "PNG frames"
            case .m4a: return "M4A sound"
            case .wav: return "WAV sound"
            }
        }
        var hasPicture: Bool { self != .m4a && self != .wav }
        var fileExtension: String { self == .hevc ? "mp4" : self == .png ? "" : rawValue }
    }
    var format = Format.mp4
    /// The shorter side in pixels: 720, 1080, 1440 or 2160.
    var shortSide = 1080.0
    var fps = 30.0
    /// 0...1
    var quality = 0.7
    /// PNG and MOV keep an empty background see-through.
    var transparent = false
}

final class Exporter {
    enum Failure: LocalizedError {
        case empty, cancelled, noSound, writer(String)
        var errorDescription: String? {
            switch self {
            case .empty: return "There is nothing on the timeline to export."
            case .cancelled: return "Export cancelled."
            case .noSound: return "This project has no sound to export."
            case .writer(let s): return "The file could not be written. \(s)"
            }
        }
    }

    private let renderer: Renderer, mixer: Mixer
    private var stopped = false
    init(renderer: Renderer, mixer: Mixer) { self.renderer = renderer; self.mixer = mixer }
    func cancel() { stopped = true }

    static func size(_ p: Project, _ s: ExportSettings) -> CGSize {
        let c = p.rootComp, k = s.shortSide / min(c.width, c.height)
        return CGSize(width: (c.width * k / 2).rounded() * 2, height: (c.height * k / 2).rounded() * 2)
    }

    /// Runs on the calling thread. `progress` gets 0...1.
    func export(_ project: Project, _ s: ExportSettings, to url: URL, progress: @escaping (Double) -> Void) throws {
        let length = project.rootComp.duration
        guard length > 0 else { throw Failure.empty }
        try? FileManager.default.removeItem(at: url)
        do {
            switch s.format {
            case .gif: try gif(project, s, length, url, progress)
            case .png: try png(project, s, length, url, progress)
            default: try movie(project, s, length, url, progress)
            }
        } catch {
            // Half a file would look like a finished one.
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        progress(1)
    }

    private func frame(_ p: Project, _ s: ExportSettings, _ i: Int, _ size: CGSize) -> CIImage {
        var p = p
        if s.transparent, let r = p.comps.firstIndex(where: { $0.id == p.root }) { p.comps[r].background = nil }
        let img = renderer.image(p, at: Double(i) / s.fps, options: .init(scale: size.width / p.rootComp.width, final: true))
        return img.cropped(to: CGRect(origin: .zero, size: size)).composited(over: CIImage(color: s.transparent ? .clear : .black).cropped(to: CGRect(origin: .zero, size: size)))
    }

    private func movie(_ p: Project, _ s: ExportSettings, _ length: Double, _ url: URL, _ progress: @escaping (Double) -> Void) throws {
        let sound = mixer.hasSound(p)
        if !s.format.hasPicture && !sound { throw Failure.noSound }
        let writer = try AVAssetWriter(outputURL: url, fileType: s.format == .mov ? .mov : s.format == .m4a ? .m4a : s.format == .wav ? .wav : .mp4)
        let size = Self.size(p, s), total = max(1, Int((length * s.fps).rounded()))
        var video: AVAssetWriterInput?, pixels: AVAssetWriterInputPixelBufferAdaptor?, audio: AVAssetWriterInput?
        if s.format.hasPicture {
            var settings: [String: Any] = [AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)]
            settings[AVVideoColorPropertiesKey] = GPU.videoLabel
            // Some devices have no ProRes encoder. HEVC keeps transparency too.
            let codec: AVVideoCodecType
            switch s.format {
            case .hevc: codec = .hevc
            case .mp4: codec = .h264
            default:
                let best = s.transparent ? AVVideoCodecType.proRes4444 : .proRes422
                codec = best.works ? best : s.transparent ? .hevcWithAlpha : .hevc
            }
            settings[AVVideoCodecKey] = codec
            if ![.proRes4444, .proRes422].contains(codec) {
                let h264 = codec == .h264, perPixel = s.format == .mov ? 0.35 : (h264 ? 0.08 : 0.05) + s.quality * (h264 ? 0.2 : 0.12)
                settings[AVVideoCompressionPropertiesKey] = [
                    AVVideoAverageBitRateKey: Int(size.width * size.height * s.fps * perPixel),
                    AVVideoExpectedSourceFrameRateKey: Int(s.fps.rounded()), AVVideoMaxKeyFrameIntervalDurationKey: 2,
                ]
            }
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw Failure.writer("This device cannot encode \(s.format.title) at \(Int(size.width)) by \(Int(size.height)).") }
            let v = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            v.expectsMediaDataInRealTime = false
            pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
            ])
            writer.add(v); video = v
        }
        if sound {
            var settings: [String: Any] = [AVSampleRateKey: PCM.rate, AVNumberOfChannelsKey: 2]
            if s.format == .wav || s.format == .mov {
                settings.merge([AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]) { $1 }
            } else {
                settings.merge([AVFormatIDKey: kAudioFormatMPEG4AAC, AVEncoderBitRateKey: 256000]) { $1 }
            }
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            a.expectsMediaDataInRealTime = false
            writer.add(a); audio = a
        }
        guard writer.startWriting() else { throw writer.error ?? Failure.writer("") }
        writer.startSession(atSourceTime: .zero)
        let samples = Int((length * PCM.rate).rounded()), chunk = 24000
        var frameAt = 0, sampleAt = 0
        while (video != nil && frameAt < total) || (audio != nil && sampleAt < samples) {
            if stopped { writer.cancelWriting(); throw Failure.cancelled }
            if writer.status == .failed { throw writer.error ?? Failure.writer("") }
            var did = false
            if let v = video, frameAt < total, v.isReadyForMoreMediaData {
                try autoreleasepool {
                    guard let pool = pixels?.pixelBufferPool else { throw writer.error ?? Failure.writer("") }
                    var b: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
                    guard let b else { throw Failure.writer("Not enough memory for this size.") }
                    GPU.context.render(frame(p, s, frameAt, size), to: b, bounds: CGRect(origin: .zero, size: size), colorSpace: GPU.video)
                    let time = CMTime(value: CMTimeValue((Double(frameAt) * 60000 / s.fps).rounded()), timescale: 60000)
                    guard pixels!.append(b, withPresentationTime: time) else { throw writer.error ?? Failure.writer("") }
                }
                frameAt += 1; did = true
                if frameAt == total { v.markAsFinished() }
                progress(Double(frameAt) / Double(total) * 0.98)
            }
            if let a = audio, sampleAt < samples, a.isReadyForMoreMediaData {
                let n = min(chunk, samples - sampleAt), mix = mixer.render(p, first: sampleAt, count: n)
                guard let b = Self.buffer(mix.left, mix.right, at: sampleAt), a.append(b) else { throw writer.error ?? Failure.writer("") }
                sampleAt += n; did = true
                if sampleAt >= samples { a.markAsFinished() }
                if video == nil { progress(Double(sampleAt) / Double(samples) * 0.98) }
            }
            if !did { Thread.sleep(forTimeInterval: 0.002) }
        }
        writer.endSession(atSourceTime: CMTime(seconds: length, preferredTimescale: 60000))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else { throw writer.error ?? Failure.writer("") }
    }

    static func buffer(_ l: [Float], _ r: [Float], at first: Int) -> CMSampleBuffer? {
        var out = [Float](repeating: 0, count: l.count * 2)
        for i in l.indices { out[i * 2] = l[i]; out[i * 2 + 1] = r[i] }
        var d = AudioStreamBasicDescription(mSampleRate: PCM.rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?, block: CMBlockBuffer?, sample: CMSampleBuffer?
        let bytes = out.count * 4
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format) == noErr,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              CMBlockBufferReplaceDataBytes(with: out, blockBuffer: block!, offsetIntoDestination: 0, dataLength: bytes) == noErr,
              CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: l.count, presentationTimeStamp: CMTime(value: CMTimeValue(first), timescale: 48000), packetDescriptions: nil, sampleBufferOut: &sample) == noErr else { return nil }
        return sample
    }

    private func gif(_ p: Project, _ s: ExportSettings, _ length: Double, _ url: URL, _ progress: @escaping (Double) -> Void) throws {
        // GIF times are whole hundredths of a second, so 25 and 50 frames a second are the fastest that play evenly.
        var s = s
        s.fps = min(s.fps, 25)
        let size = Self.size(p, s), total = max(1, Int((length * s.fps).rounded()))
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, total, nil) else { throw Failure.writer("") }
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<total {
            if stopped { throw Failure.cancelled }
            try autoreleasepool {
                guard let cg = GPU.cgImage(frame(p, s, i, size), CGRect(origin: .zero, size: size)) else { throw Failure.writer("") }
                CGImageDestinationAddImage(d, cg, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 1 / s.fps, kCGImagePropertyGIFDelayTime: 1 / s.fps]] as CFDictionary)
            }
            progress(Double(i + 1) / Double(total) * 0.95)
        }
        guard CGImageDestinationFinalize(d) else { throw Failure.writer("") }
    }

    private func png(_ p: Project, _ s: ExportSettings, _ length: Double, _ url: URL, _ progress: @escaping (Double) -> Void) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let size = Self.size(p, s), total = max(1, Int((length * s.fps).rounded()))
        for i in 0..<total {
            if stopped { throw Failure.cancelled }
            try autoreleasepool {
                let file = url.appendingPathComponent(String(format: "frame_%05d.png", i + 1))
                guard let cg = GPU.cgImage(frame(p, s, i, size), CGRect(origin: .zero, size: size)),
                      let d = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw Failure.writer("") }
                CGImageDestinationAddImage(d, cg, nil)
                guard CGImageDestinationFinalize(d) else { throw Failure.writer("The device may be out of space.") }
            }
            progress(Double(i + 1) / Double(total))
        }
    }
}
