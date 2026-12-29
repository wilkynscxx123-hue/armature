import CoreImage
import CoreML
import SwiftUI
import Vision

/// Work that looks at the picture or sound. All of it runs on this device.
@MainActor
enum AITools {
    struct Problem: LocalizedError { var errorDescription: String?; init(_ s: String) { errorDescription = s } }

    /// The stretch of its source a clip uses.
    private static func used(_ l: Layer, _ ref: MediaRef) -> (Double, Double) {
        let a = l.sourceTime(content: l.inset), b = l.sourceTime(content: l.inset + l.duration)
        return (max(0, min(a, b)), min(ref.duration, max(a, b)))
    }
    private static func media(_ l: Layer, _ store: EditorStore, _ kinds: [MediaRef.Kind], _ problem: String) -> MediaRef? {
        guard let r = l.mediaID.flatMap({ store.project.mediaRef($0) }), kinds.contains(r.kind) else { store.fail(problem); return nil }
        return r
    }

    // MARK: Background

    @discardableResult
    static func cutOut(_ l: Layer, _ store: EditorStore, by author: EditorStore.Author = .you) async -> Bool {
        if l.cutout != nil { return store.editLayer(l.id, "Bring the background back", by: author) { $0.cutout = nil } }
        guard let ref = media(l, store, [.image, .video], "Only pictures and videos have a background to remove.") else { return false }
        let folder = store.media.folder, frames = store.media, fps = min(30, store.project.fps), (a, b) = used(l, ref)
        guard let made = await store.run("Removing the background", { progress, stop -> (String, Double) in
            if ref.kind == .image {
                guard let img = frames.image(ref, at: 0, scale: 1, mode: .nearest), let cg = GPU.cgImage(img), let m = Mattes.subject(cg) else { throw Problem("No clear subject was found in this picture. Try the colour key or draw a mask.") }
                let e = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
                guard let out = GPU.cgImage(Mattes.refine(m, guide: CIImage(cgImage: cg), to: e), e) else { throw Problem("The mask could not be made.") }
                return (try Library.writePNG(out, to: folder), 0)
            }
            return (try Mattes.video(ref, folder: folder, from: a, to: b, fps: fps, progress: progress, stop: stop), a)
        }) else { return false }
        return store.editLayer(l.id, "Remove background", by: author, sound: .effect) { $0.cutout = made.0; $0.cutoutStart = made.1 }
    }

    // MARK: Sound

    @discardableResult
    static func findBeats(_ l: Layer, _ store: EditorStore, by author: EditorStore.Author = .you) async -> Bool {
        guard let ref = l.mediaID.flatMap({ store.project.mediaRef($0) }), ref.hasAudio else { store.fail("Select a clip with sound to find its beats."); return false }
        let mixer = store.mixer
        guard let r = await store.run("Listening for the beat", { _, _ -> BeatFinder.Result in
            let (a, b) = try mixer.source(ref).channels()
            guard let r = BeatFinder.find(zip(a, b).map { ($0 + $1) / 2 }) else { throw Problem("No steady beat was found. The clip needs at least three seconds of rhythm.") }
            return r
        }) else { return false }
        let times = r.beats.compactMap { l.timelineTime(source: $0) }
        guard !times.isEmpty else { store.fail("The used part of this clip has no beat."); return false }
        return store.edit("Find beats (\(Int(r.bpm.rounded())) per minute)", by: author, sound: .success) { c in
            c.markers.removeAll { $0.isBeat }; c.markers += times.map { Marker(time: $0, isBeat: true) }
        }
    }

    /// Lowers every other sound while this clip speaks. The result is ordinary volume keyframes.
    @discardableResult
    static func duck(_ l: Layer, _ store: EditorStore, by author: EditorStore.Author = .you) async -> Bool {
        guard let ref = l.mediaID.flatMap({ store.project.mediaRef($0) }), ref.hasAudio else { store.fail("Select the clip with the voice."); return false }
        var others: Set<UUID> = []
        for o in store.layers where o.id != l.id && !o.muted && !o.locked && o.start < l.end && o.end > l.start {
            if let m = o.mediaID, store.project.mediaRef(m)?.hasAudio == true { others.insert(o.id) }
        }
        guard !others.isEmpty else { store.fail("There is no other sound under this clip."); return false }
        var solo = store.project; solo.edit(store.compID) { $0.layers = [l] }
        let only = solo, mixer = store.mixer, comp = store.compID, first = Int(l.start * PCM.rate), n = Int(Ducker.step * PCM.rate)
        guard let spans = await store.run("Listening for the voice", { progress, stop -> [ClosedRange<Double>] in
            var level: [Float] = []; let total = max(1, Int(l.duration / Ducker.step))
            while level.count < total {
                if stop.asked { throw CancellationError() }
                let x = mixer.render(only, comp: comp, first: first + level.count * n, count: n * 20)
                for k in 0..<20 {
                    var power: Float = 0
                    for i in (k * n)..<((k + 1) * n) { let v = (x.left[i] + x.right[i]) / 2; power += v * v }
                    level.append(sqrt(power / Float(n)))
                }
                progress(Double(level.count) / Double(total))
            }
            let s = Ducker.spans(Array(level.prefix(total)))
            guard !s.isEmpty else { throw Problem("No voice was heard in this clip.") }
            return s
        }) else { return false }
        return store.edit("Lower sounds under \(l.name)", by: author, sound: .success) { c in
            for i in c.layers.indices where others.contains(c.layers[i].id) {
                let shift = l.start - c.layers[i].start + c.layers[i].inset
                c.layers[i].volume = Ducker.lower(c.layers[i].volume, during: spans.map { ($0.lowerBound + shift)...($0.upperBound + shift) }, to: 0.25)
            }
        }
    }

    /// Cuts the selected clips, or every picture clip, on the beat markers.
    static func cutOnBeats(_ store: EditorStore, every n: Int = 2, by author: EditorStore.Author = .you) -> Bool {
        let beats = store.comp.markers.filter(\.isBeat).map(\.time).sorted().enumerated().filter { $0.offset % n == 0 }.map(\.element)
        guard !beats.isEmpty else { store.fail("Find the beats of a music clip first."); return false }
        let ids = store.selection.isEmpty ? store.layers.filter { l in l.mediaID.flatMap { store.project.mediaRef($0) }.map { $0.kind != .audio } ?? false }.map(\.id) : Array(store.selection)
        return store.edit("Cut on the beat", by: author, sound: .effect) { c in for id in ids { var now = id; for b in beats { if let t = c.split(now, at: b) { now = t } } } }
    }

    // MARK: Captions

    static func listen(_ l: Layer, _ store: EditorStore, language: Locale) async -> [Captions.Line]? {
        guard let ref = l.mediaID.flatMap({ store.project.mediaRef($0) }), ref.hasAudio else { store.fail("Select a clip with speech."); return nil }
        let mixer = store.mixer, (a, b) = used(l, ref)
        guard let pcm = await store.run("Reading the sound", { _, _ in try mixer.source(ref) }) else { return nil }
        do {
            let words = try await Captions.listen(pcm, from: a, to: b, locale: language)
            return Captions.lines(words).compactMap { line in l.timelineTime(source: line.start).map { Captions.Line(text: line.text, start: $0, end: l.timelineTime(source: line.end) ?? l.end) } }
        } catch { store.fail(error.localizedDescription); return nil }
    }

    // MARK: Following

    enum Follow { case mask, null }
    /// Follows what the layer's first mask surrounds, from the playhead to the end of the clip.
    @discardableResult
    static func track(_ l: Layer, _ store: EditorStore, _ how: Follow, by author: EditorStore.Author = .you) async -> Bool {
        guard let ref = media(l, store, [.video], "Only videos can be tracked.") else { return false }
        guard let mask = l.masks.first else { store.fail("Add a mask around what you want to follow, then track."); return false }
        let frames = store.media, fps = min(30, store.project.fps), c0 = min(max(l.inset, l.contentTime(store.time)), l.inset + l.duration), c1 = l.inset + l.duration, s = CGSize(width: ref.width, height: ref.height)
        let box = Mattes.box(mask, at: c0).offsetBy(dx: s.width / 2, dy: s.height / 2)
        guard let path = await store.run("Following the object", { progress, stop -> [(Double, CGPoint)] in
            var last = VNDetectedObjectObservation(boundingBox: CGRect(x: box.minX / s.width, y: 1 - box.maxY / s.height, width: box.width / s.width, height: box.height / s.height).intersection(CGRect(x: 0, y: 0, width: 1, height: 1)))
            let first = last.boundingBox, seq = VNSequenceRequestHandler(), n = max(1, Int((c1 - c0) * fps))
            var out: [(Double, CGPoint)] = []
            for i in 0...n {
                if stop.asked { throw CancellationError() }
                let t = c0 + Double(i) / fps
                let ok = autoreleasepool { () -> Bool in
                    guard let img = frames.image(ref, at: l.sourceTime(content: t), scale: 0.5, mode: .nearest), let cg = GPU.cgImage(img) else { return false }
                    let r = VNTrackObjectRequest(detectedObjectObservation: last); r.trackingLevel = .accurate
                    guard (try? seq.perform([r], on: cg)) != nil, let o = r.results?.first as? VNDetectedObjectObservation, o.confidence > 0.3 else { return false }
                    last = o; return true
                }
                // Stops where the object is lost instead of guessing on.
                if !ok { break }
                out.append((t, CGPoint(x: (last.boundingBox.midX - first.midX) * s.width, y: -(last.boundingBox.midY - first.midY) * s.height)))
                progress(Double(i) / Double(n))
            }
            guard out.count > 2 else { throw Problem("The object was lost right away. Try a mask that fits it closely, at a moment when it is sharp and fully visible.") }
            return out
        }) else { return false }
        let steps = Smooth.path(path), end = path[path.count - 1].0
        func curve(_ from: Double, _ axis: KeyPath<CGPoint, CGFloat>) -> Animated { Animated(from, keys: steps.map { Keyframe(time: $0.0, value: from + $0.1[keyPath: axis], ease: .linear) }) }
        if how == .mask {
            let x = curve(mask.x.at(c0), \.x), y = curve(mask.y.at(c0), \.y)
            store.editLayer(l.id, "Track mask", by: author, sound: .success) { q in if let i = q.masks.firstIndex(where: { $0.id == mask.id }) { q.masks[i].x = x; q.masks[i].y = y } }
        } else {
            var n = Layer(name: "Tracker", content: .null, start: l.start, duration: l.duration)
            n.inset = l.inset; n.parent = l.id; n.transform.x = curve(box.midX - s.width / 2, \.x); n.transform.y = curve(box.midY - s.height / 2, \.y)
            store.add(n, title: "Track object", by: author)
        }
        if end < c1 - 2 / fps { store.problem = .init(text: "The object was followed for \(String(format: "%.1f", end - c0)) seconds and then lost. Move the playhead there, adjust the mask and track again.") }
        return true
    }

    // MARK: Picture quality

    /// Sets a colour adjustment from the picture's own brightness, contrast and tint. It stays an ordinary effect with sliders.
    @discardableResult
    static func enhance(_ l: Layer, _ store: EditorStore, by author: EditorStore.Author = .you) -> Bool {
        guard let ref = media(l, store, [.image, .video], "Select a picture or video to improve.") else { return false }
        guard let img = store.media.image(ref, at: l.sourceTime(content: l.contentTime(min(max(store.time, l.start), l.end - store.frame))), scale: 0.25, mode: .nearest) else { store.fail("The picture could not be read."); return false }
        let v = Mattes.balance(img)
        return store.editLayer(l.id, "Improve picture", by: author, sound: .effect) { l in
            l.effects.removeAll { $0.effect == "primary" }
            l.effects.insert(EffectLibrary.byID["primary"]!.instance(v), at: 0)
        }
    }

    @discardableResult
    static func upscale(_ l: Layer, _ store: EditorStore, by author: EditorStore.Author = .you) async -> Bool {
        guard let ref = media(l, store, [.image], "Upscaling works on pictures. A video would take minutes for each second on a phone.") else { return false }
        guard ref.width * ref.height <= 4_200_000 else { store.fail("This picture already has more than 4 million pixels, so making it larger would not show."); return false }
        let folder = store.media.folder, frames = store.media
        guard let made = await store.run("Making the picture larger", { progress, stop -> MediaRef in
            guard let img = frames.image(ref, at: 0, scale: 1, mode: .nearest), let cg = GPU.cgImage(img) else { throw Problem("The picture could not be read.") }
            let big = try Enlarger.run(cg, progress: progress, stop: stop)
            return MediaRef(name: ref.name + " large", file: try Library.writePNG(big, to: folder), kind: .image, width: Double(big.width), height: Double(big.height))
        }) else { return false }
        let k = made.width / ref.width
        return store.perform("Upscale \(ref.name)", by: author, sound: .success) { p in
            p.media.append(made)
            p.edit(store.compID) { c in
                guard let i = c.index(l.id) else { return }
                c.layers[i].content = .media(made.id)
                for q in [Prop.scaleX, .scaleY] { c.layers[i][q]?.multiply(by: 1 / k) }
                for q in [Prop.anchorX, .anchorY] { c.layers[i][q]?.multiply(by: k) }
                for m in c.layers[i].masks.indices { for q in [MaskProp.x, .y, .width, .height, .feather, .expansion] { c.layers[i].masks[m][q].multiply(by: k) } }
            }
        }
    }

    /// Fills what the layer's masks surround and takes the masks away.
    @discardableResult
    static func remove(_ l: Layer, _ store: EditorStore, by author: EditorStore.Author = .you) async -> Bool {
        guard let ref = media(l, store, [.image, .video], "Select a picture or video.") else { return false }
        guard !l.masks.isEmpty else { store.fail("Draw a mask around what should go, then remove it."); return false }
        let folder = store.media.folder, frames = store.media, fps = min(30, store.project.fps), (a, b) = used(l, ref), at = l.contentTime(store.time)
        guard let made = await store.run("Removing the object", { progress, stop -> MediaRef in
            guard ref.kind == .image else { return try Fill.video(ref, of: l, folder: folder, from: a, to: b, fps: fps, progress: progress, stop: stop) }
            guard let img = frames.image(ref, at: 0, scale: 1, mode: .nearest) else { throw Problem("The picture could not be read.") }
            let r = CGRect(x: 0, y: 0, width: ref.width, height: ref.height)
            guard let cg = GPU.cgImage(Fill.picture(img, hole: Fill.hole(l.masks, at, r, 1), progress: progress), r) else { throw Problem("The picture could not be written.") }
            return MediaRef(name: ref.name, file: try Library.writePNG(cg, to: folder), kind: .image, width: r.width, height: r.height)
        }) else { return false }
        return store.perform("Remove object", by: author, sound: .success) { p in
            p.media.append(made)
            p.edit(store.compID) { c in
                guard let i = c.index(l.id) else { return }
                c.layers[i].masks = []
                if ref.kind == .image { c.layers[i].content = .media(made.id); return }
                // The filled clip lies over the original, so its sound and speed stay as they were.
                var n = c.layers[i]; n.id = UUID(); n.name = l.name + " without object"; n.content = .media(made.id); n.sourceStart -= a; n.muted = true
                c.layers.insert(n, at: i)
            }
        }
    }

    // MARK: Framing

    /// Gives the composition a new shape and keeps people, or whatever draws the eye, inside it.
    @discardableResult
    static func reframe(_ store: EditorStore, width: Double, height: Double, by author: EditorStore.Author = .you) async -> Bool {
        let frames = store.media, project = store.project
        // Only what covers the canvas is refitted around its subject. Logos, cut-out figures and other overlays keep their place and proportion.
        let canvas = store.comp, layers = store.layers.filter { l in
            guard l.parent == nil, l.cutout == nil, let ref = l.mediaID.flatMap({ project.mediaRef($0) }), ref.kind != .audio else { return false }
            let k = l.inset + l.duration / 2
            return abs(ref.width * l.transform.scaleX.at(k)) > canvas.width * 0.85 && abs(ref.height * l.transform.scaleY.at(k)) > canvas.height * 0.85
        }
        guard let paths = await store.run("Finding the subject", { progress, stop -> [UUID: [(Double, CGPoint)]] in
            var out: [UUID: [(Double, CGPoint)]] = [:]
            for (n, l) in layers.enumerated() {
                let ref = project.mediaRef(l.mediaID!)!, steps = ref.kind == .image ? 0 : max(1, Int(l.duration / 0.25))
                var path: [(Double, CGPoint)] = []
                for i in 0...steps {
                    if stop.asked { throw CancellationError() }
                    let t = l.inset + (steps == 0 ? 0 : l.duration * Double(i) / Double(steps))
                    autoreleasepool { if let img = frames.image(ref, at: l.sourceTime(content: t), scale: 0.25, mode: .nearest), let cg = GPU.cgImage(img), let p = Mattes.interest(cg) { path.append((t, p)) } }
                    progress((Double(n) + Double(i) / Double(max(1, steps))) / Double(layers.count))
                }
                out[l.id] = Smooth.path(path, radius: 4)
            }
            return out
        }) else { return false }
        return store.edit("Reframe to \(Int(width)) by \(Int(height))", by: author, sound: .workspace) { c in
            let kx = width / c.width, ky = height / c.height, k = min(kx, ky)
            c.width = width; c.height = height
            for i in c.layers.indices where c.layers[i].parent == nil {
                let l = c.layers[i]
                if let path = paths[l.id], let ref = project.mediaRef(l.mediaID!) {
                    let fill = max(width / ref.width, height / ref.height), roomX = (ref.width * fill - width) / 2, roomY = (ref.height * fill - height) / 2
                    // Never shows an edge of the picture.
                    let at = path.map { (time: $0.0, x: min(roomX, max(-roomX, (0.5 - $0.1.x) * ref.width * fill)), y: min(roomY, max(-roomY, (0.5 - $0.1.y) * ref.height * fill))) }
                    var t = Transform(); t.opacity = l.transform.opacity; t.scaleX = Animated(fill); t.scaleY = Animated(fill)
                    if !at.isEmpty {
                        let mid = at[at.count / 2], still = at.allSatisfy { abs($0.x - mid.x) < width * 0.06 && abs($0.y - mid.y) < height * 0.06 }
                        t.x = Animated(mid.x, keys: still ? [] : at.map { Keyframe(time: $0.time, value: $0.x) }); t.y = Animated(mid.y, keys: still ? [] : at.map { Keyframe(time: $0.time, value: $0.y) })
                    }
                    c.layers[i].transform = t
                } else if l.content != .adjustment {
                    c.layers[i].transform.x.multiply(by: kx); c.layers[i].transform.y.multiply(by: ky); c.layers[i].transform.scaleX.multiply(by: k); c.layers[i].transform.scaleY.multiply(by: k)
                }
            }
        }
    }
}

/// Removes jitter from measured paths.
enum Smooth {
    static func path(_ p: [(Double, CGPoint)], radius: Int = 2) -> [(Double, CGPoint)] {
        p.indices.map { i in
            var x = 0.0, y = 0.0, w = 0.0
            for k in max(0, i - radius)...min(p.count - 1, i + radius) { let g = exp(-pow(Double(k - i) / Double(radius), 2) * 1.5); x += p[k].1.x * g; y += p[k].1.y * g; w += g }
            return (p[i].0, CGPoint(x: x / w, y: y / w))
        }
    }
}

enum Mattes {
    /// How much of each pixel belongs to the main subject: red channel, any size.
    static func subject(_ cg: CGImage) -> CIImage? {
        let h = VNImageRequestHandler(cgImage: cg), r = VNGenerateForegroundInstanceMaskRequest()
        if (try? h.perform([r])) != nil, let o = r.results?.first, !o.allInstances.isEmpty, let b = try? o.generateScaledMaskForImage(forInstances: o.allInstances, from: h) { return CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]) }
        return person(cg, VNGeneratePersonSegmentationRequest())
    }
    static func person(_ cg: CGImage, _ r: VNGeneratePersonSegmentationRequest) -> CIImage? {
        r.qualityLevel = .accurate; r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        guard (try? VNImageRequestHandler(cgImage: cg).perform([r])) != nil, let b = r.results?.first?.pixelBuffer else { return nil }
        let m = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()])
        return mean(m) > 0.004 ? m : nil
    }
    /// Lines a small mask up with the edges of the full picture.
    static func refine(_ m: CIImage, guide: CIImage, to r: CGRect) -> CIImage {
        let grow = r.width / m.extent.width
        let up = m.transformed(by: CGAffineTransform(translationX: -m.extent.minX, y: -m.extent.minY)).clampedToExtent().transformed(by: CGAffineTransform(scaleX: grow, y: r.height / m.extent.height)).cropped(to: r)
        guard grow > 1.2 else { return up }
        return up.applyingFilter("CIGuidedFilter", parameters: ["inputGuideImage": guide, "inputRadius": max(1, grow * 1.5), "inputEpsilon": 0.0004]).applyingFilter("CIColorClamp").cropped(to: r)
    }

    /// A black and white video of the subject. Neighbouring frames are mixed a little, which stops the edge from flickering.
    static func video(_ ref: MediaRef, folder: URL, from a: Double, to b: Double, fps: Double, progress: (Double) -> Void, stop: EditorStore.Stop) throws -> String {
        let k = min(1, 960 / max(ref.width, ref.height))
        guard let reader = VideoReader(url: folder.appendingPathComponent(ref.file), scale: k) else { throw AITools.Problem("The video could not be read.") }
        let name = UUID().uuidString + ".mov", size = CGSize(width: ref.width * k, height: ref.height * k), n = max(1, Int(((b - a) * fps).rounded(.up)))
        let w = try VideoWriter(url: folder.appendingPathComponent(name), size: size, fps: fps), people = VNGeneratePersonSegmentationRequest(), r = CGRect(origin: .zero, size: size).integral
        var last: CIImage?, found = 0, usePeople: Bool?
        do {
            for i in 0..<n {
                if stop.asked { throw CancellationError() }
                try autoreleasepool {
                    guard let img = reader.image(at: a + Double(i) / fps, mode: .nearest), let cg = GPU.cgImage(img) else { return }
                    let p = usePeople == false ? nil : person(cg, people)
                    if usePeople == nil { usePeople = p != nil }
                    let m = p ?? subject(cg)
                    if m != nil { found += 1 }
                    var now = m.map { refine($0, guide: CIImage(cgImage: cg), to: r) } ?? CIImage(color: .black).cropped(to: r)
                    if let last { now = last.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": now, "inputTime": 0.72]).cropped(to: r) }
                    // Without a real picture the chain of filters would grow with every frame.
                    if let c = GPU.cgImage(now, r) { last = CIImage(plain: c); try w.add(CIImage(cgImage: c)) }
                }
                progress(Double(i + 1) / Double(n))
            }
            guard found > n / 10 else { throw AITools.Problem("No clear subject was found in this video. Try the colour key or draw a mask.") }
            try w.finish()
        } catch { w.cancel(); throw error }
        return name
    }

    /// The rectangle around a mask, in layer pixels from the centre, y down.
    static func box(_ m: Mask, at t: Double) -> CGRect {
        let x = m.x.at(t), y = m.y.at(t)
        if m.shape == .path, let a = m.points.map(\.p.x).min(), let b = m.points.map(\.p.x).max(), let c = m.points.map(\.p.y).min(), let d = m.points.map(\.p.y).max() { return CGRect(x: x + a, y: y + c, width: b - a, height: d - c) }
        let w = m.width.at(t), h = m.height.at(t); return CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
    }

    /// Where the eye goes, 0...1 with y down: faces, then people, then whatever stands out.
    static func interest(_ cg: CGImage) -> CGPoint? {
        let h = VNImageRequestHandler(cgImage: cg), f = VNDetectFaceRectanglesRequest(), p = VNDetectHumanRectanglesRequest(), s = VNGenerateAttentionBasedSaliencyImageRequest()
        for r in [f, p, s] as [VNRequest] { try? h.perform([r]) }
        var boxes = (f.results ?? []).map(\.boundingBox)
        if boxes.isEmpty { boxes = (p.results ?? []).map(\.boundingBox) }
        if boxes.isEmpty { boxes = (s.results?.first?.salientObjects ?? []).map(\.boundingBox) }
        // Larger ones count more.
        var x = 0.0, y = 0.0, sum = 0.0
        for b in boxes { let a = b.width * b.height; x += b.midX * a; y += b.midY * a; sum += a }
        return sum > 0 ? CGPoint(x: x / sum, y: 1 - y / sum) : nil
    }

    private static func mean(_ i: CIImage) -> Float {
        var v = [Float](repeating: 0, count: 4)
        GPU.context.render(i.applyingFilter("CIAreaAverage", parameters: ["inputExtent": CIVector(cgRect: i.extent)]), toBitmap: &v, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return v[0]
    }

    /// A small copy as numbers, top row first, stretched to `w` by `h`.
    static func pixels(_ i: CIImage, _ w: Int, _ h: Int, matched: Bool = true) -> [Float] {
        var d = [Float](repeating: 0, count: w * h * 4)
        let small = i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY)).clampedToExtent().transformed(by: CGAffineTransform(scaleX: Double(w) / i.extent.width, y: Double(h) / i.extent.height))
        GPU.context.render(small, toBitmap: &d, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: matched ? GPU.sRGB : nil)
        return d
    }

    /// Slider values that bring a picture to a normal range of tones and a neutral average.
    static func balance(_ i: CIImage) -> [String: Double] {
        let d = pixels(i, 96, max(1, Int(96 * i.extent.height / i.extent.width)))
        var luma: [Double] = [], cast = 0.0, colour = 0.0
        for p in stride(from: 0, to: d.count, by: 4) where d[p + 3] > 0.5 {
            let r = Double(d[p]), g = Double(d[p + 1]), b = Double(d[p + 2])
            luma.append(r * 0.2126 + g * 0.7152 + b * 0.0722); cast += b - r; colour += max(r, g, b) - min(r, g, b)
        }
        guard !luma.isEmpty else { return [:] }
        luma.sort()
        let n = Double(luma.count), mid = luma[luma.count / 2], low = luma[luma.count / 50], high = luma[luma.count - 1 - luma.count / 50]
        func lim(_ v: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, v)) }
        return ["exposure": lim(log2(0.46 / max(0.04, mid)) * 0.55, -1, 1.3), "contrast": lim((0.9 - high + low) * 0.5, -0.1, 0.4), "saturation": lim((0.24 - colour / n) * 0.8, 0, 0.25), "vibrance": 0.1,
                // Only part of the measured cast, because a sunset is meant to be warm.
                "temperature": lim(cast / n * 0.9, -0.3, 0.3), "shadows": lim((0.12 - low) * 0.5, 0, 0.2), "highlights": lim((0.9 - high) * 0.3, -0.2, 0.1), "tint": 0]
    }
}

extension CGImage {
    /// From red, green, blue and alpha bytes, top row first.
    static func from(_ px: [UInt8], _ w: Int, _ h: Int, _ alpha: CGImageAlphaInfo = .noneSkipLast) -> CGImage? {
        CGDataProvider(data: Data(px) as CFData).flatMap { CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: GPU.sRGB, bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
}

/// Real-ESRGAN in tiles that overlap, so no seams show.
// Not called Upscaler: Xcode makes a class of that name from the model file.
enum Enlarger {
    static let side = 256, pad = 16
    private static let model: MLModel? = CharacterReader.load("Upscaler")

    static func run(_ cg: CGImage, progress: (Double) -> Void, stop: EditorStore.Stop) throws -> CGImage {
        guard let model else { throw AITools.Problem("The upscaling model is missing from this build.") }
        // The model makes four times the size. The result is limited to 8192 pixels, the most the editor works with.
        let w = cg.width, h = cg.height, step = side - pad * 2, final = min(4, 8192 / Double(max(w, h)))
        let source = CIImage(cgImage: cg).composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))).clampedToExtent()
        guard let canvas = CGContext(data: nil, width: Int(Double(w) * final), height: Int(Double(h) * final), bitsPerComponent: 8, bytesPerRow: 0, space: GPU.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw AITools.Problem("Not enough memory for a picture of this size.") }
        canvas.interpolationQuality = .high
        let nx = Int((Double(w) / Double(step)).rounded(.up)), ny = Int((Double(h) / Double(step)).rounded(.up))
        for y in 0..<ny { for x in 0..<nx {
            if stop.asked { throw CancellationError() }
            try autoreleasepool {
                let r = CGRect(x: x * step - pad, y: y * step - pad, width: side, height: side)
                guard let tile = GPU.cgImage(source.cropped(to: r), r) else { throw AITools.Problem("The picture could not be read.") }
                let input = try MLFeatureValue(cgImage: tile, pixelsWide: side, pixelsHigh: side, pixelFormatType: kCVPixelFormatType_32BGRA)
                guard let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": input])).featureValue(for: "large")?.multiArrayValue else { throw AITools.Problem("The upscaling model gave no result.") }
                let v = MLShapedArray<Float>(converting: out).scalars, s = side * 4, n = s * s
                var px = [UInt8](repeating: 255, count: n * 4)
                for i in 0..<n { for c in 0..<3 { px[i * 4 + c] = UInt8(max(0, min(255, v[c * n + i] * 255 + 0.5))) } }
                guard let core = CGImage.from(px, s, s)?.cropping(to: CGRect(x: pad * 4, y: pad * 4, width: step * 4, height: step * 4)) else { throw AITools.Problem("Not enough memory.") }
                canvas.draw(core, in: CGRect(x: Double(x * step) * final, y: Double(y * step) * final, width: Double(step) * final, height: Double(step) * final))
            }
            progress(Double(y * nx + x + 1) / Double(nx * ny))
        } }
        guard let sharp = canvas.makeImage() else { throw AITools.Problem("The picture could not be made.") }
        // The model knows no transparency, so the original's is enlarged the usual way.
        let r = CGRect(x: 0, y: 0, width: sharp.width, height: sharp.height), alpha = CIImage(cgImage: cg).transformed(by: CGAffineTransform(scaleX: r.width / Double(w), y: r.height / Double(h)))
        return GPU.cgImage(CIImage(cgImage: sharp).applyingFilter("CIBlendWithAlphaMask", parameters: ["inputBackgroundImage": CIImage(color: .clear).cropped(to: r), "inputMaskImage": alpha]), r) ?? sharp
    }
}

/// Paints over things that should not be there.
enum Fill {
    /// White where the masks are, in a picture with its corner at zero. `k` is picture pixels per layer pixel.
    static func hole(_ m: [Mask], _ t: Double, _ r: CGRect, _ k: Double) -> CIImage {
        Drawing.masks(m, at: t, extent: CGRect(x: -r.width / 2, y: -r.height / 2, width: r.width, height: r.height), density: k).transformed(by: CGAffineTransform(translationX: r.width / 2, y: r.height / 2)).cropped(to: r)
    }

    /// Copies matching patches from the rest of the picture into the hole, from coarse to fine (the idea of PatchMatch).
    static func picture(_ img: CIImage, hole: CIImage, progress: (Double) -> Void) -> CIImage {
        let r = CGRect(x: 0, y: 0, width: img.extent.width, height: img.extent.height), k = min(1, 420 / max(r.width, r.height)), w = max(8, Int(r.width * k)), h = max(8, Int(r.height * k))
        let color = Mattes.pixels(img, w, h), mask = Mattes.pixels(hole, w, h, matched: false)
        var c = Grid(w, h, SIMD3<Float>.zero), was = Grid<Bool>(w, h, true)
        for i in c.v.indices { c.v[i] = SIMD3(color[i * 4], color[i * 4 + 1], color[i * 4 + 2]); was.v[i] = mask[i * 4] < 0.02 }
        // One more ring, because the object's edge has mixed into its neighbours.
        var known = was
        for y in 0..<h { for x in 0..<w where !was[x, y] { for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] where x + dx >= 0 && y + dy >= 0 && x + dx < w && y + dy < h { known[x + dx, y + dy] = false } } }
        guard known.v.contains(false), known.v.contains(true), let cg = GPU.cgImage(img, r), let src = cg.dataProvider?.data as Data? else { return img }
        let from = synthesise(c, known, progress).1
        // The large picture takes its pixels from the same places, so texture stays sharp.
        let W = cg.width, H = cg.height, row = cg.bytesPerRow, sx = Double(w) / Double(W), sy = Double(h) / Double(H)
        var out = [UInt8](repeating: 0, count: W * H * 4)
        src.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for y in 0..<H { for x in 0..<W {
                let gx = min(w - 1, Int(Double(x) * sx)), gy = min(h - 1, Int(Double(y) * sy)), f = from[gx, gy]
                let ox = min(W - 1, max(0, x + Int(Double(Int(f.x) - gx) / sx))), oy = min(H - 1, max(0, y + Int(Double(Int(f.y) - gy) / sy)))
                for q in 0..<4 { out[(y * W + x) * 4 + q] = p[oy * row + ox * 4 + q] }
            } }
        }
        guard let done = CGImage.from(out, W, H, .premultipliedLast) else { return img }
        let soft = hole.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": 1.5 / k]).applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 0.8 / k]).cropped(to: r)
        return CIImage(cgImage: done).applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": img, "inputMaskImage": soft]).cropped(to: r)
    }

    /// Returns the filled picture and, for each pixel, where its colour comes from.
    static func synthesise(_ c: Grid<SIMD3<Float>>, _ known: Grid<Bool>, _ progress: (Double) -> Void) -> (Grid<SIMD3<Float>>, Grid<SIMD2<Int32>>) {
        typealias Place = SIMD2<Int32>
        var levels = [(c, known)]
        while min(levels.last!.0.w, levels.last!.0.h) > 40 {
            let (a, k) = levels.last!, w = a.w / 2, h = a.h / 2
            var b = Grid(w, h, SIMD3<Float>.zero), q = Grid<Bool>(w, h, false)
            for y in 0..<h { for x in 0..<w {
                var n: Float = 0, s = SIMD3<Float>.zero
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] where k[x * 2 + dx, y * 2 + dy] { s += a[x * 2 + dx, y * 2 + dy]; n += 1 }
                if n > 0 { b[x, y] = s / n }; q[x, y] = n == 4
            } }
            if !q.v.contains(true) { break }
            levels.append((b, q))
        }
        var from = Grid(1, 1, Place.zero), img = levels.last!.0, seed: UInt64 = 7
        func random(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(max(1, n))) }
        let R = 3
        for n in levels.indices.reversed() {
            let (a, k) = levels[n], w = a.w, h = a.h
            // Only patches that are fully known may be copied.
            var good = Grid<Bool>(w, h, false), places: [Place] = []
            if w > R * 2, h > R * 2 { for y in R..<(h - R) { for x in R..<(w - R) {
                var ok = true
                for dy in -R...R where ok { for dx in -R...R where !k[x + dx, y + dy] { ok = false; break } }
                if ok { good[x, y] = true; places.append(Place(Int32(x), Int32(y))) }
            } } }
            if places.isEmpty { for y in 0..<h { for x in 0..<w where k[x, y] { good[x, y] = true; places.append(Place(Int32(x), Int32(y))) } } }
            guard !places.isEmpty else { continue }
            var next = Grid(w, h, Place.zero), now = n == levels.count - 1 ? Separation.fill(a, known: k) : a, holes: [(Int, Int)] = []
            for y in 0..<h { for x in 0..<w {
                next[x, y] = Place(Int32(x), Int32(y))
                guard !k[x, y] else { continue }
                holes.append((x, y)); next[x, y] = places[random(places.count)]
                if n < levels.count - 1 {
                    let px = min(from.w - 1, x / 2), py = min(from.h - 1, y / 2), f = from[px, py], g = Place(min(Int32(w - 1), f.x * 2 + Int32(x % 2)), min(Int32(h - 1), f.y * 2 + Int32(y % 2)))
                    if good[Int(g.x), Int(g.y)] { next[x, y] = g }
                    now[x, y] = img[min(img.w - 1, px), min(img.h - 1, py)]
                }
            } }
            func cost(_ x: Int, _ y: Int, _ s: Place, _ limit: Float) -> Float {
                var sum: Float = 0, m: Float = 0
                for dy in -R...R {
                    for dx in -R...R {
                        let ax = x + dx, ay = y + dy, bx = Int(s.x) + dx, by = Int(s.y) + dy
                        guard ax >= 0, ay >= 0, ax < w, ay < h, bx >= 0, by >= 0, bx < w, by < h else { continue }
                        // What is really there counts more than what was guessed.
                        let weight: Float = k[ax, ay] ? 2 : 1, d = now[ax, ay] - a[bx, by]
                        sum += (d * d).sum() * weight; m += weight
                    }
                    if sum / 98 > limit { return .infinity }
                }
                return m > 0 ? sum / m : .infinity
            }
            for round in 0..<(n == 0 ? 3 : 6) {
                let d = round % 2 == 0 ? -1 : 1
                for (x, y) in round % 2 == 0 ? holes : holes.reversed() {
                    var best = next[x, y], least = cost(x, y, best, .infinity)
                    func trial(_ s: Place) {
                        guard s.x >= 0, s.y >= 0, Int(s.x) < w, Int(s.y) < h, good[Int(s.x), Int(s.y)] else { return }
                        let q = cost(x, y, s, least); if q < least { least = q; best = s }
                    }
                    if x + d >= 0, x + d < w, !k[x + d, y] { trial(next[x + d, y] &- Place(Int32(d), 0)) }
                    if y + d >= 0, y + d < h, !k[x, y + d] { trial(next[x, y + d] &- Place(0, Int32(d))) }
                    var reach = max(w, h)
                    while reach >= 1 { trial(best &+ Place(Int32(random(reach * 2 + 1) - reach), Int32(random(reach * 2 + 1) - reach))); reach /= 2 }
                    next[x, y] = best
                }
                for (x, y) in holes { now[x, y] = a[Int(next[x, y].x), Int(next[x, y].y)] }
            }
            from = next; img = now; progress(1 - Double(n) / Double(levels.count))
        }
        return (img, from)
    }

    /// Looks for moments when the background behind the object is visible. That only works while the camera stands still, so a moving one is refused.
    static func video(_ ref: MediaRef, of l: Layer, folder: URL, from a: Double, to b: Double, fps: Double, progress: (Double) -> Void, stop: EditorStore.Stop) throws -> MediaRef {
        guard let reader = VideoReader(url: folder.appendingPathComponent(ref.file), scale: min(1, 1920 / max(ref.width, ref.height))) else { throw AITools.Problem("The video could not be read.") }
        func content(_ s: Double) -> Double { l.contentTime(l.timelineTime(source: s) ?? l.start) }
        let samples = 25; var shots: [CGImage] = []
        for i in 0..<samples {
            if stop.asked { throw CancellationError() }
            autoreleasepool { if let f = reader.image(at: a + (b - a) * (Double(i) + 0.5) / Double(samples), mode: .nearest), let c = GPU.cgImage(f) { shots.append(c) } }
            progress(Double(i) / Double(samples) * 0.3)
        }
        guard let one = shots.first, shots.count > 4 else { throw AITools.Problem("This clip is too short.") }
        var most = 0.0
        for s in shots.dropFirst() { let r = VNTranslationalImageRegistrationRequest(targetedCGImage: s); if (try? VNImageRequestHandler(cgImage: one).perform([r])) != nil, let o = r.results?.first { most = max(most, hypot(o.alignmentTransform.tx, o.alignmentTransform.ty)) } }
        guard most < Double(one.width) * 0.012 else { throw AITools.Problem("The camera moves in this clip. Removing an object from video only works when the camera stands still. You can cover the object with a tracked layer instead.") }
        let W = one.width, H = one.height, row = one.bytesPerRow, k = Double(W) / ref.width, r = CGRect(x: 0, y: 0, width: W, height: H)
        let bytes = shots.compactMap { ($0.dataProvider?.data as Data?).map { [UInt8]($0) } }
        guard bytes.count == shots.count else { throw AITools.Problem("The video could not be read.") }
        var area = CGRect.null
        for i in 0...50 { let t = content(a + (b - a) * Double(i) / 50); for m in l.masks { area = area.union(Mattes.box(m, at: t).insetBy(dx: -40 - m.feather.at(t) - m.expansion.at(t), dy: -40 - m.feather.at(t) - m.expansion.at(t))) } }
        area = CGRect(x: (area.minX + ref.width / 2) * k, y: (area.minY + ref.height / 2) * k, width: area.width * k, height: area.height * k).intersection(r).integral
        guard !area.isNull, area.width > 1 else { throw AITools.Problem("The mask lies outside the picture.") }
        // The middle value over time is the background wherever the object covers it for less than half of the clip.
        var plate = [UInt8](repeating: 255, count: W * H * 4), v = [UInt8](repeating: 0, count: bytes.count)
        for y in Int(area.minY)..<min(H, Int(area.maxY)) { for x in Int(area.minX)..<min(W, Int(area.maxX)) { for q in 0..<3 {
            for i in bytes.indices { v[i] = bytes[i][y * row + x * 4 + q] }
            v.sort(); plate[(y * W + x) * 4 + q] = v[v.count / 2]
        } } }
        guard let cg = CGImage.from(plate, W, H) else { throw AITools.Problem("Not enough memory.") }
        let clean = CIImage(cgImage: cg), name = UUID().uuidString + ".mov", w = try VideoWriter(url: folder.appendingPathComponent(name), size: r.size, fps: fps), n = max(1, Int(((b - a) * fps).rounded(.up)))
        do {
            for i in 0..<n {
                if stop.asked { throw CancellationError() }
                let t = a + Double(i) / fps
                try autoreleasepool {
                    guard let f = reader.image(at: t, mode: .nearest) else { return }
                    let soft = hole(l.masks, content(t), r, k).clampedToExtent().applyingFilter("CIGaussianBlur", parameters: ["inputRadius": 3 * k]).cropped(to: r)
                    try w.add(clean.applyingFilter("CIBlendWithMask", parameters: ["inputBackgroundImage": f, "inputMaskImage": soft]).cropped(to: r))
                }
                progress(0.3 + 0.7 * Double(i + 1) / Double(n))
            }
            let length = try w.finish()
            return MediaRef(name: ref.name + " cleaned", file: name, kind: .video, duration: length, width: ref.width, height: ref.height)
        } catch { w.cancel(); throw error }
    }
}
