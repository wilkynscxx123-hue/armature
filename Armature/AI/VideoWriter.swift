import AVFoundation
import CoreImage
import VideoToolbox

/// Writes pictures one after another into a video without sound. For masks, separated parts and cleaned clips.
final class VideoWriter {
    let url: URL
    private let writer: AVAssetWriter, input: AVAssetWriterInput, pixels: AVAssetWriterInputPixelBufferAdaptor, size: CGSize, fps: Double
    private var count = 0

    init(url: URL, size: CGSize, fps: Double, alpha: Bool = false) throws {
        self.url = url; self.fps = fps
        self.size = CGSize(width: max(2, (size.width / 2).rounded() * 2), height: max(2, (size.height / 2).rounded() * 2))
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let base: [String: Any] = [AVVideoWidthKey: Int(self.size.width), AVVideoHeightKey: Int(self.size.height), AVVideoColorPropertiesKey: GPU.videoLabel]
        var hevc = base; hevc[AVVideoCodecKey] = alpha ? AVVideoCodecType.hevcWithAlpha : .hevc
        hevc[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: Int(self.size.width * self.size.height * fps * 0.2), AVVideoMaxKeyFrameIntervalDurationKey: 1]
        // Not every device can encode HEVC with transparency. ProRes 4444 is larger but always keeps it.
        var other = base; other[AVVideoCodecKey] = alpha ? AVVideoCodecType.proRes4444 : .h264
        let maker = writer
        guard let settings = [hevc, other].first(where: { ($0[AVVideoCodecKey] as! AVVideoCodecType).works && maker.canApply(outputSettings: $0, forMediaType: .video) }) else { throw Exporter.Failure.writer("This device cannot encode video of this size.") }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings); input.expectsMediaDataInRealTime = false
        pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferWidthKey as String: Int(self.size.width), kCVPixelBufferHeightKey as String: Int(self.size.height),
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Exporter.Failure.writer("") }
        writer.startSession(atSourceTime: .zero)
    }

    /// The picture is stretched to the video's size.
    func add(_ image: CIImage) throws {
        while !input.isReadyForMoreMediaData { if writer.status != .writing { throw writer.error ?? Exporter.Failure.writer("") }; Thread.sleep(forTimeInterval: 0.002) }
        try autoreleasepool {
            var b: CVPixelBuffer?
            guard let pool = pixels.pixelBufferPool else { throw writer.error ?? Exporter.Failure.writer("") }
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &b)
            guard let b else { throw Exporter.Failure.writer("Not enough memory.") }
            let e = image.extent, r = CGRect(origin: .zero, size: size)
            let fit = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).transformed(by: CGAffineTransform(scaleX: size.width / e.width, y: size.height / e.height))
            GPU.context.render(fit.composited(over: CIImage(color: .clear).cropped(to: r)), to: b, bounds: r, colorSpace: GPU.video)
            guard pixels.append(b, withPresentationTime: CMTime(value: CMTimeValue((Double(count) * 60000 / fps).rounded()), timescale: 60000)) else { throw writer.error ?? Exporter.Failure.writer("") }
        }
        count += 1
    }

    /// Returns the length in seconds.
    @discardableResult func finish() throws -> Double {
        input.markAsFinished()
        let length = Double(count) / fps, done = DispatchSemaphore(value: 0)
        writer.endSession(atSourceTime: CMTime(seconds: length, preferredTimescale: 60000))
        writer.finishWriting { done.signal() }; done.wait()
        guard writer.status == .completed else { throw writer.error ?? Exporter.Failure.writer("") }
        return length
    }
    func cancel() { writer.cancelWriting(); try? FileManager.default.removeItem(at: url) }
}

extension AVVideoCodecType {
    private static var known: [String: Bool] = [:]
    private static let lock = NSLock()
    /// Whether this device really has an encoder. An asset writer says yes to ProRes everywhere and only fails once it writes.
    var works: Bool {
        Self.lock.lock(); defer { Self.lock.unlock() }
        if let k = Self.known[rawValue] { return k }
        var s: VTCompressionSession?
        let code = rawValue.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let ok = VTCompressionSessionCreate(allocator: nil, width: 1280, height: 720, codecType: code, encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s) == noErr
        if let s { VTCompressionSessionInvalidate(s) }
        Self.known[rawValue] = ok
        return ok
    }
}
