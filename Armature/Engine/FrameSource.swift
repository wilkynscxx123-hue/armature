import AVFoundation
import CoreImage
import ImageIO
import Vision

/// Where the renderer gets pictures. Tests use a made-up one.
protocol FrameSource: AnyObject {
    /// The picture shown at `time`, upright, origin at its bottom left. `scale` is 0...1 of the full size.
    func image(_ ref: MediaRef, at time: Double, scale: Double, mode: FrameMode) -> CIImage?
    /// A mask or other helper picture stored with the project.
    func file(_ name: String) -> CIImage?
    func look(_ name: String) -> ColorLook?
}
extension FrameSource { func look(_ name: String) -> ColorLook? { nil } }

/// Reads a project's media folder.
final class MediaStore: FrameSource {
    let folder: URL
    private var videos: [String: VideoReader] = [:]
    private var looks: [String: ColorLook] = [:]
    private let images = NSCache<NSString, CIImage>()
    private let lock = NSLock()

    init(folder: URL) {
        self.folder = folder
        images.totalCostLimit = 300 << 20
    }

    func url(_ ref: MediaRef) -> URL { folder.appendingPathComponent(ref.file) }

    func image(_ ref: MediaRef, at time: Double, scale: Double, mode: FrameMode) -> CIImage? {
        // Half and quarter sizes only, so zooming does not restart the decoder all the time.
        let step = scale > 0.5 ? 1.0 : scale > 0.25 ? 0.5 : 0.25
        switch ref.kind {
        case .audio: return nil
        case .image: return still(ref.file, step)
        case .video:
            lock.lock()
            let key = "\(ref.file) \(step)"
            let r = videos[key] ?? VideoReader(url: url(ref), scale: step)
            videos[key] = r
            lock.unlock()
            return r?.image(at: time, mode: mode)
        }
    }

    func file(_ name: String) -> CIImage? { still(name, 1) }
    func look(_ name: String) -> ColorLook? {
        lock.lock(); defer { lock.unlock() }
        if let l = looks[name] { return l }
        let l = try? ColorLook.read(folder.appendingPathComponent(name)); looks[name] = l
        return l
    }

    private func still(_ name: String, _ scale: Double) -> CIImage? {
        let key = "\(name) \(scale)" as NSString
        if let hit = images.object(forKey: key) { return hit }
        guard let src = CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double, let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        let full = min(max(w, h), 8192)
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: full * scale, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return nil }
        let img = CIImage(cgImage: cg)
        images.setObject(img, forKey: key, cost: cg.width * cg.height * 4)
        return img
    }

    /// Call after a stored picture changed, for example when a mask was corrected.
    func forget(_ name: String) {
        for s in [1.0, 0.5, 0.25] { images.removeObject(forKey: "\(name) \(s)" as NSString) }
    }

    func releaseMemory() {
        images.removeAllObjects()
        lock.lock(); videos.removeAll(); lock.unlock()
    }
}

/// Finds the frame for any moment. Moving forward keeps one decoder running; jumps and backwards play restart it a little earlier
/// and keep the frames in between.
final class VideoReader {
    private struct Frame { var time: Double; var buffer: CVPixelBuffer }
    private let asset: AVAsset, track: AVAssetTrack
    private let upright: CGAffineTransform
    private let size: CGSize, duration: Double, frameTime: Double
    private var reader: AVAssetReader?, output: AVAssetReaderTrackOutput?
    private var frames: [Frame] = []
    private var finished = false
    private let keep: Int
    private let lock = NSLock()
    private var flows: [Double: CIImage] = [:]

    init?(url: URL, scale: Double) {
        asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let t = asset.tracks(withMediaType: .video).first else { return nil }
        track = t
        let n = t.naturalSize
        size = CGSize(width: max(2, (n.width * scale / 2).rounded() * 2), height: max(2, (n.height * scale / 2).rounded() * 2))
        duration = t.timeRange.duration.seconds
        frameTime = 1 / Double(t.nominalFrameRate > 0 ? t.nominalFrameRate : 30)
        let raw = CGRect(origin: .zero, size: size)
        // The stored turn is for y down; Core Image counts upwards.
        let p = t.preferredTransform, flip = CGAffineTransform(a: p.a, b: -p.b, c: -p.c, d: p.d, tx: 0, ty: 0)
        let box = raw.applying(flip)
        upright = flip.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
        keep = max(4, min(48, Int(200e6 / (size.width * size.height * 4))))
    }

    func image(at time: Double, mode: FrameMode) -> CIImage? {
        lock.lock(); defer { lock.unlock() }
        let t = min(max(0, time), max(0, duration - frameTime * 0.5))
        guard let i = index(for: t, needNext: mode != .nearest) else { return nil }
        let a = picture(frames[i])
        guard mode != .nearest, i + 1 < frames.count else { return a.transformed(by: upright) }
        let span = frames[i + 1].time - frames[i].time, k = span > 0 ? (t - frames[i].time) / span : 0
        if k < 0.02 { return a.transformed(by: upright) }
        let b = picture(frames[i + 1])
        var from = a, to = b
        if mode == .flow, let forward = flow(i) {
            // One flow field, used forwards from the first frame and backwards from the second.
            let r = a.extent, warp = Kernels.general("flowWarp")
            from = warp.apply(extent: r, roiCallback: { _, _ in r }, arguments: [a.clampedToExtent(), forward, Float(-k)])?.cropped(to: r) ?? a
            to = warp.apply(extent: r, roiCallback: { _, _ in r }, arguments: [b.clampedToExtent(), forward, Float(1 - k)])?.cropped(to: r) ?? b
        }
        return from.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": to, "inputTime": k]).cropped(to: a.extent).transformed(by: upright)
    }

    private func picture(_ f: Frame) -> CIImage { CIImage(cvPixelBuffer: f.buffer) }

    private func flow(_ i: Int) -> CIImage? {
        let key = frames[i].time
        if let hit = flows[key] { return hit }
        let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: frames[i + 1].buffer, options: [:])
        request.computationAccuracy = .medium
        request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
        try? VNImageRequestHandler(cvPixelBuffer: frames[i].buffer, options: [:]).perform([request])
        guard let out = request.results?.first?.pixelBuffer else { return nil }
        let img = CIImage(cvPixelBuffer: out, options: [.colorSpace: NSNull()])
        if flows.count > 6 { flows.removeAll() }
        flows[key] = img
        return img
    }

    private func find(_ t: Double) -> Int? {
        guard let i = frames.lastIndex(where: { $0.time <= t + 1e-4 }) else { return nil }
        // Only right when the frame after it is known, or nothing comes after it.
        return i + 1 < frames.count || finished ? i : nil
    }

    private func index(for t: Double, needNext: Bool) -> Int? {
        if let i = find(t) { return i }
        let last = frames.last?.time ?? -.infinity
        if reader == nil || t < last || t - last > 1 {
            // Going backwards: decode a run that ends here, so the next requests are ready.
            let back = t < last ? min(0.6, frameTime * Double(keep - 3)) : 0
            start(at: max(0, t - back - frameTime * 1.5))
        }
        advance(past: t)
        if frames.isEmpty { start(at: max(0, t - 1)); advance(past: t) }
        return find(t) ?? (frames.isEmpty ? nil : frames.first!.time > t ? 0 : frames.count - 1)
    }

    private func start(at t: Double) {
        reader?.cancelReading()
        frames = []; finished = false; flows = [:]
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ]
        guard let r = try? AVAssetReader(asset: asset) else { reader = nil; return }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        o.alwaysCopiesSampleData = false
        guard r.canAdd(o) else { reader = nil; return }
        r.add(o)
        r.timeRange = CMTimeRange(start: CMTime(seconds: t, preferredTimescale: 90000), end: .positiveInfinity)
        guard r.startReading() else { reader = nil; return }
        reader = r; output = o
    }

    private func advance(past t: Double) {
        while !finished, (frames.last?.time ?? -.infinity) <= t + 1e-4 {
            guard let s = output?.copyNextSampleBuffer() else { finished = true; reader = nil; output = nil; return }
            guard let b = CMSampleBufferGetImageBuffer(s) else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(s).seconds
            if let l = frames.last, time <= l.time { continue }
            frames.append(Frame(time: time, buffer: b))
            if frames.count > keep { frames.removeFirst() }
        }
    }
}
