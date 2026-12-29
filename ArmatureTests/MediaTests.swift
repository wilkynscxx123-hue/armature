import AVFoundation
import CoreImage
import XCTest
@testable import Armature

final class MediaTests: XCTestCase {
    static let folder: URL = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("media-tests", isDirectory: true)
        try? FileManager.default.removeItem(at: u)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    var folder: URL { Self.folder }

    static func tone(_ f: Double, _ seconds: Double) -> [Float] { (0..<Int(seconds * PCM.rate)).map { Float(sin(2 * .pi * f * Double($0) / PCM.rate) * 0.4) } }
    static func pitch(_ x: ArraySlice<Float>) -> Double {
        var n = 0
        for (a, b) in zip(x, x.dropFirst()) where a <= 0 && b > 0 { n += 1 }
        return Double(n) / (Double(x.count) / PCM.rate)
    }

    /// 60 frames at 30 per second. Frame n has a grey level of n * 4, and a 440 Hz tone runs under it.
    static let clip: MediaRef = {
        var p = Project(name: "source", width: 160, height: 120)
        let wav = MediaRef(name: "tone", file: "tone.wav", kind: .audio, duration: 2, hasAudio: true)
        writeWav(tone(440, 2), folder.appendingPathComponent("tone.wav"))
        p.media = [wav]
        var steps = Layer(name: "grey", content: .solid(.white), duration: 2)
        steps.effects = [EffectLibrary.byID["primary"]!.instance()]
        p.edit(p.root) { c in
            c.layers = [Layer(name: "tone", content: .media(wav.id), duration: 2)] + (0..<60).map { n in
                let g = Double(n * 4) / 255
                return Layer(name: "\(n)", content: .solid(RGBA(r: g, g: g, b: g)), start: Double(n) / 30, duration: 1.0 / 30)
            }
        }
        let e = Exporter(renderer: Renderer(frames: MediaStore(folder: folder)), mixer: Mixer(media: folder))
        try! e.export(p, ExportSettings(format: .mp4, shortSide: 120, fps: 30, quality: 1), to: folder.appendingPathComponent("clip.mp4")) { _ in }
        return MediaRef(name: "clip", file: "clip.mp4", kind: .video, duration: 2, width: 160, height: 120, hasAudio: true)
    }()

    static func writeWav(_ x: [Float], _ url: URL) {
        let f = AVAudioFormat(standardFormatWithSampleRate: PCM.rate, channels: 2)!, b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(x.count))!
        b.frameLength = AVAudioFrameCount(x.count)
        for c in 0..<2 { x.withUnsafeBufferPointer { b.floatChannelData![c].update(from: $0.baseAddress!, count: x.count) } }
        let file = try! AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: PCM.rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16])
        try! file.write(from: b)
    }

    private func grey(_ s: MediaStore, _ t: Double, mode: FrameMode = .nearest) throws -> Int {
        let img = try XCTUnwrap(s.image(Self.clip, at: t, scale: 1, mode: mode), "no frame at \(t)")
        return Pixels(img, CGRect(x: 60, y: 50, width: 4, height: 4))[1, 1][0]
    }

    func testRightFrameForwardsBackwardsAndJumping() throws {
        _ = Self.clip
        let s = MediaStore(folder: folder)
        for n in Array(0..<60) + Array((0..<60).reversed()) + [31, 3, 55, 12, 59, 0] {
            XCTAssertEqual(try grey(s, Double(n) / 30 + 0.01), n * 4, accuracy: 5, "frame \(n)")
        }
        XCTAssertEqual(try grey(s, 99), 59 * 4, accuracy: 5, "after the end the last frame stays")
        XCTAssertEqual(try grey(s, -1), 0, accuracy: 5)
        XCTAssertEqual(try grey(s, 20.5 / 30, mode: .blend), 82, accuracy: 4, "half way between two frames")
    }

    func testExportedMovieHasTheRightShape() throws {
        _ = Self.clip
        let a = AVURLAsset(url: folder.appendingPathComponent("clip.mp4"))
        XCTAssertEqual(a.duration.seconds, 2, accuracy: 0.05)
        let v = try XCTUnwrap(a.tracks(withMediaType: .video).first)
        XCTAssertEqual(v.naturalSize, CGSize(width: 160, height: 120)); XCTAssertEqual(v.nominalFrameRate, 30, accuracy: 0.1)
        XCTAssertEqual(a.tracks(withMediaType: .audio).count, 1)
    }

    private func soundProject(_ change: (inout Layer) -> Void) -> Project {
        var p = Project(name: "s", width: 160, height: 120); p.media = [Self.clip]
        var l = Layer(name: "clip", content: .media(Self.clip.id), duration: 2); change(&l)
        p.edit(p.root) { $0.layers = [l] }
        return p
    }

    func testSpeedKeepsOrChangesPitch() {
        let m = Mixer(media: folder)
        func heard(_ change: (inout Layer) -> Void) -> Double { Self.pitch(m.render(soundProject(change), first: 9600, count: 24000).left[...]) }
        XCTAssertEqual(heard { _ in }, 440, accuracy: 4)
        XCTAssertEqual(heard { $0.speed = Animated(2); $0.duration = 1 }, 440, accuracy: 12)
        XCTAssertEqual(heard { $0.speed = Animated(0.5); $0.duration = 4 }, 440, accuracy: 12)
        XCTAssertEqual(heard { $0.speed = Animated(2); $0.duration = 1; $0.audio.keepPitch = false }, 880, accuracy: 8)
        XCTAssertEqual(heard { $0.audio.pitch = 12 }, 880, accuracy: 20)
        XCTAssertEqual(heard { $0.audio.pitch = -5 }, 440 * pow(2, -5.0 / 12), accuracy: 12)
    }

    func testVolumePanMuteAndTrim() {
        let m = Mixer(media: folder)
        func level(_ x: [Float]) -> Double { sqrt(x.reduce(0) { $0 + Double($1 * $1) } / Double(x.count)) }
        func mix(_ change: (inout Layer) -> Void) -> (left: [Float], right: [Float]) { m.render(soundProject(change), first: 24000, count: 12000) }
        let full = level(mix { _ in }.left)
        XCTAssertEqual(full, 0.283, accuracy: 0.02)
        XCTAssertEqual(level(mix { $0.volume = Animated(0.5) }.left), full / 2, accuracy: 0.01)
        XCTAssertEqual(level(mix { $0.muted = true }.left), 0)
        let right = mix { $0.pan = Animated(1) }
        XCTAssertEqual(level(right.left), 0, accuracy: 1e-6); XCTAssertEqual(level(right.right), full, accuracy: 0.01)
        XCTAssertEqual(level(mix { $0.duration = 0.4 }.left), 0, "nothing after the clip ends")
        let ramp = m.render(soundProject { $0.volume = Animated(0, keys: [Keyframe(time: 0, value: 0, ease: .linear), Keyframe(time: 2, value: 1)]) }, first: 0, count: 96000).left
        XCTAssertLessThan(level(Array(ramp[4800..<9600])) * 5, level(Array(ramp[86400..<91200])))
    }

    func testSoundTools() {
        func level(_ x: [Float], _ f: Double) -> Double {
            var c = 0.0, s = 0.0
            for (i, v) in x.enumerated() { let a = 2 * .pi * f * Double(i) / PCM.rate; c += Double(v) * cos(a); s += Double(v) * sin(a) }
            return 2 * sqrt(c * c + s * s) / Double(x.count)
        }
        let tone = Self.tone(910, 1)
        var fx = AudioFX(); fx.eq[2] = -12
        XCTAssertEqual(level(SoundFX.process(tone, tone, fx).0, 910) / level(tone, 910), pow(10, -12.0 / 20), accuracy: 0.03)
        var click = [Float](repeating: 0, count: 48000); click[0] = 0.8
        fx = AudioFX(); fx.echo = 1; fx.echoTime = 0.25
        XCTAssertEqual(SoundFX.process(click, click, fx).0[12000], 0.8 * 0.7, accuracy: 0.01)
        fx = AudioFX(); fx.reverb = 0.6
        XCTAssertGreaterThan(SoundFX.process(click, click, fx).0[4000..<20000].map(abs).max()!, 0.001)
        var seed: UInt64 = 7
        func noise() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return (Float(seed >> 40) / Float(1 << 24) - 0.5) * 0.12 }
        let hiss = (0..<96000).map { _ in noise() }, voice = (0..<96000).map { i in i > 36000 && i < 72000 ? tone[i % 48000] : 0 }
        let clean = SoundFX.denoise(zip(hiss, voice).map(+), zip(hiss, voice).map(+), 1).0
        func rms(_ x: ArraySlice<Float>) -> Float { sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(x.count)) }
        XCTAssertLessThan(rms(clean[12000..<30000]), rms(hiss[12000..<30000]) * 0.35, "hiss drops")
        XCTAssertEqual(level(Array(clean[42000..<66000]), 910), 0.4, accuracy: 0.06, "the voice stays")
    }

    func testBeatsAtSeveralTempos() throws {
        for bpm in [92.0, 120, 128, 150] {
            var x = [Float](repeating: 0, count: Int(PCM.rate * 14))
            var t = 0.3, n = 0
            while t < 13.7 {
                let at = Int(t * PCM.rate)
                for i in 0..<5000 { let e = exp(-Float(i) / 900); x[at + i] += e * 0.7 * sin(2 * .pi * (n % 2 == 0 ? 60 : 190) * Float(i) / 48000) }
                t += 60 / bpm; n += 1
            }
            let r = try XCTUnwrap(BeatFinder.find(x), "\(bpm)")
            XCTAssertEqual(r.bpm, bpm, accuracy: 2)
            let off = r.beats.map { b in let k = ((b - 0.3) * bpm / 60).rounded(); return abs(b - 0.3 - k * 60 / bpm) }.sorted()
            XCTAssertLessThan(off[off.count / 2], 0.035, "beats sit on the hits at \(bpm)")
        }
        XCTAssertNil(BeatFinder.find([Float](repeating: 0, count: 480000)), "silence has no beat")
    }

    func testEveryExportFormat() throws {
        var p = Project(name: "x", width: 160, height: 90); p.media = [Self.clip]
        p.edit(p.root) { $0.layers = [Layer(name: "t", content: .text(TextSpec(size: 40)), duration: 0.5), Layer(name: "clip", content: .media(Self.clip.id), duration: 0.5)] }
        let e = Exporter(renderer: Renderer(frames: MediaStore(folder: folder)), mixer: Mixer(media: folder))
        for f in ExportSettings.Format.allCases {
            let url = folder.appendingPathComponent("out-\(f.rawValue)" + (f.fileExtension.isEmpty ? "" : ".\(f.fileExtension)"))
            var last = 0.0
            do { try e.export(p, ExportSettings(format: f, shortSide: 90, fps: 20), to: url) { XCTAssertGreaterThanOrEqual($0, last - 1e-9); last = $0 } } catch { XCTFail("\(f.rawValue): \(error)"); continue }
            XCTAssertEqual(last, 1)
            switch f {
            case .png: XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: url.path).count, 10)
            case .gif: XCTAssertEqual(CGImageSourceGetCount(try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))), 10)
            default:
                let a = AVURLAsset(url: url)
                XCTAssertEqual(a.duration.seconds, 0.5, accuracy: 0.06, f.rawValue)
                XCTAssertEqual(a.tracks(withMediaType: .video).count, f.hasPicture ? 1 : 0, f.rawValue); XCTAssertEqual(a.tracks(withMediaType: .audio).count, 1, f.rawValue)
            }
        }
        var clear = Project(name: "clear", width: 160, height: 90)
        clear.edit(clear.root) { $0.layers = [Layer(name: "t", content: .text(TextSpec(size: 40)), duration: 0.2)] }
        let see = folder.appendingPathComponent("clear.mov")
        try e.export(clear, ExportSettings(format: .mov, shortSide: 90, fps: 20, transparent: true), to: see) { _ in }
        let film = try XCTUnwrap(MediaStore(folder: folder).image(MediaRef(name: "c", file: "clear.mov", kind: .video, duration: 0.2, width: 160, height: 90), at: 0, scale: 1, mode: .nearest))
        XCTAssertLessThan(Pixels(film, CGRect(x: 0, y: 0, width: 160, height: 90))[2, 2][3], 8, "an empty corner stays see-through")
        XCTAssertThrowsError(try e.export(Project(name: "empty"), ExportSettings(), to: folder.appendingPathComponent("no.mp4")) { _ in })
        e.cancel()
        let stopped = folder.appendingPathComponent("stopped.mp4")
        XCTAssertThrowsError(try e.export(p, ExportSettings(), to: stopped) { _ in })
        XCTAssertFalse(FileManager.default.fileExists(atPath: stopped.path), "a cancelled export leaves no file")
    }

    func testFourKExport() throws {
        var p = Project(name: "4k", width: 1080, height: 1920); p.media = [Self.clip]
        p.edit(p.root) { $0.layers = [Layer(name: "t", content: .text(TextSpec()), duration: 0.2), Layer(name: "clip", content: .media(Self.clip.id), duration: 0.2)] }
        let url = folder.appendingPathComponent("4k.mp4"), start = Date()
        try Exporter(renderer: Renderer(frames: MediaStore(folder: folder)), mixer: Mixer(media: folder)).export(p, ExportSettings(format: .hevc, shortSide: 2160, fps: 30), to: url) { _ in }
        print("MEASURE 4K seconds per frame: \(Date().timeIntervalSince(start) / 6)")
        XCTAssertEqual(try XCTUnwrap(AVURLAsset(url: url).tracks(withMediaType: .video).first).naturalSize, CGSize(width: 2160, height: 3840))
    }
}
