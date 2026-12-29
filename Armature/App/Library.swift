import AVFoundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Projects on disk. Each has its own folder: project.json, the last good copy, a poster and a media folder.
final class Library: ObservableObject {
    struct Entry: Identifiable, Hashable { var id: UUID; var name: String; var modified: Date; var duration: Double; var size: CGSize }
    @Published private(set) var entries: [Entry] = []
    @Published var problem: String?
    @Published var working: String?
    let root: URL
    private let work = DispatchQueue(label: "library", qos: .utility)

    init(root: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Projects", isDirectory: true)) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        reload()
    }

    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func media(_ id: UUID) -> URL { folder(id).appendingPathComponent("media", isDirectory: true) }
    func poster(_ id: UUID) -> URL { folder(id).appendingPathComponent("poster.jpg") }

    func reload() {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?.compactMap(UUID.init) ?? []
        entries = ids.compactMap { id in (try? load(id)).map { Entry(id: id, name: $0.name, modified: $0.modified, duration: $0.rootComp.duration, size: $0.rootComp.size) } }.sorted { $0.modified > $1.modified }
    }

    /// Falls back to the previous save when the newest one is damaged.
    func load(_ id: UUID) throws -> Project {
        let d = JSONDecoder(), f = folder(id)
        func read(_ n: String) throws -> Project { var p = try d.decode(Project.self, from: Data(contentsOf: f.appendingPathComponent(n))); try p.check(); p.id = id; return p }
        do { return try read("project.json") } catch {
            guard let p = try? read("previous.json") else { throw error }
            return p
        }
    }

    func save(_ p: Project) throws {
        let f = folder(p.id), main = f.appendingPathComponent("project.json"), old = f.appendingPathComponent("previous.json")
        try FileManager.default.createDirectory(at: media(p.id), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(p)
        // Only a copy that can be read may replace the fallback.
        if let now = try? Data(contentsOf: main), (try? JSONDecoder().decode(Project.self, from: now)) != nil { try? now.write(to: old, options: .atomic) }
        try data.write(to: main, options: .atomic)
    }

    func saveLater(_ p: Project) {
        work.async { [weak self] in
            do { try self?.save(p) } catch { DispatchQueue.main.async { self?.problem = "Your last change could not be saved. \(error.localizedDescription)" } }
        }
    }
    func waitForSaves() { work.sync {} }

    /// Deletes media that neither saved copy of the project mentions, such as masks of undone separations. Only for a project that is not open,
    /// because an open one can still undo back to them.
    func tidy(_ id: UUID) {
        let f = folder(id), saved = ["project.json", "previous.json"].compactMap { try? String(contentsOf: f.appendingPathComponent($0), encoding: .utf8) }
        guard !saved.isEmpty else { return }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: media(id).path)) ?? [] where !saved.contains(where: { $0.contains(name) }) { try? FileManager.default.removeItem(at: media(id).appendingPathComponent(name)) }
    }

    /// The picture the home screen shows for a project.
    func drawPoster(_ p: Project, at time: Double = 0, with renderer: Renderer? = nil) {
        let c = p.rootComp, r = renderer ?? Renderer(frames: MediaStore(folder: media(p.id)))
        guard !c.layers.isEmpty else { return }
        let img = r.image(p, at: min(max(0, c.duration - 1 / p.fps), max(time, c.duration * 0.3)), options: .init(scale: 480 / max(c.width, c.height)))
        if let g = GPU.cgImage(img) { try? UIImage(cgImage: g).jpegData(compressionQuality: 0.8)?.write(to: poster(p.id), options: .atomic) }
    }

    func create(_ p: Project) throws { try save(p); reload() }

    func rename(_ id: UUID, _ name: String) { change(id) { $0.name = name } }
    private func change(_ id: UUID, _ f: (inout Project) -> Void) {
        do { var p = try load(id); f(&p); p.modified = Date(); try save(p); reload() } catch { problem = error.localizedDescription }
    }

    func duplicate(_ id: UUID) {
        do {
            var p = try load(id); p.id = UUID(); p.name += " copy"; p.modified = Date()
            try FileManager.default.copyItem(at: folder(id), to: folder(p.id))
            try save(p); reload()
        } catch { problem = error.localizedDescription }
    }

    func delete(_ id: UUID) {
        do { try FileManager.default.removeItem(at: folder(id)); reload() } catch { problem = error.localizedDescription }
    }

    // MARK: Import

    enum ImportError: LocalizedError {
        case unreadable(String), tooLarge(String)
        var errorDescription: String? {
            switch self {
            case .unreadable(let n): return "\(n) is not a picture, video or sound Armature can open."
            case .tooLarge(let n): return "\(n) has more than 250 million pixels, which is more than this device can hold."
            }
        }
    }

    /// Copies a file into the project and reads what it is.
    static func importFile(_ url: URL, into folder: URL, name: String? = nil) throws -> MediaRef {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let title = name ?? url.deletingPathExtension().lastPathComponent, ext = url.pathExtension.lowercased()
        let file = UUID().uuidString + (ext.isEmpty ? "" : "." + ext), target = folder.appendingPathComponent(file)
        try FileManager.default.copyItem(at: url, to: target)
        var good = false
        defer { if !good { try? FileManager.default.removeItem(at: target) } }
        if let src = CGImageSourceCreateWithURL(target as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = p[kCGImagePropertyPixelWidth] as? Double, let h = p[kCGImagePropertyPixelHeight] as? Double {
            guard w > 0, h > 0 else { throw ImportError.unreadable(url.lastPathComponent) }
            guard w * h <= 250e6 else { throw ImportError.tooLarge(url.lastPathComponent) }
            good = true
            // Orientations 5 to 8 are stored on their side.
            let turned = (p[kCGImagePropertyOrientation] as? Int ?? 1) > 4
            let k = min(1, 8192 / max(w, h))
            return MediaRef(name: title, file: file, kind: .image, width: ((turned ? h : w) * k).rounded(), height: ((turned ? w : h) * k).rounded())
        }
        let asset = AVURLAsset(url: target, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let sound = !asset.tracks(withMediaType: .audio).isEmpty
        if let v = asset.tracks(withMediaType: .video).first {
            let r = CGRect(origin: .zero, size: v.naturalSize).applying(v.preferredTransform)
            guard r.width != 0, r.height != 0, r.width.isFinite, r.height.isFinite else { throw ImportError.unreadable(url.lastPathComponent) }
            good = true
            return MediaRef(name: title, file: file, kind: .video, duration: v.timeRange.duration.seconds, width: abs(r.width), height: abs(r.height), hasAudio: sound)
        }
        if sound { good = true; return MediaRef(name: title, file: file, kind: .audio, duration: asset.duration.seconds, hasAudio: true) }
        throw ImportError.unreadable(url.lastPathComponent)
    }

    static func writePNG(_ image: CGImage, to folder: URL) throws -> String {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = UUID().uuidString + ".png"
        guard let d = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(d, image, nil)
        guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteOutOfSpace) }
        return name
    }
}
