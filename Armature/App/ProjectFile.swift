import Foundation
import UniformTypeIdentifiers

extension UTType { static let armature = UTType(exportedAs: "app.armature.project") }

/// One file that holds a whole project with its media, for backups and for sharing.
/// "ARMATURE", the header's length in four bytes, the header as JSON, then every media file one after another.
extension Library {
    private struct Header: Codable {
        struct File: Codable { var name: String; var size: Int }
        var project: Project, files: [File]
    }
    enum FileProblem: LocalizedError {
        case damaged
        var errorDescription: String? { "This is not an Armature project, or it is damaged." }
    }
    private static let mark = Data("ARMATURE".utf8)

    func pack(_ id: UUID) throws -> URL {
        tidy(id)
        let p = try load(id), folder = media(id), names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter(\.isPlainFile).sorted()
        let files = try names.map { Header.File(name: $0, size: try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($0).path)[.size] as? Int ?? 0) }
        let head = try JSONEncoder().encode(Header(project: p, files: files))
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(p.name.fileName + ".armature")
        FileManager.default.createFile(atPath: out.path, contents: nil)
        do {
            let to = try FileHandle(forWritingTo: out); defer { try? to.close() }
            var start = Self.mark
            withUnsafeBytes(of: UInt32(head.count).littleEndian) { start.append(contentsOf: $0) }
            try to.write(contentsOf: start); try to.write(contentsOf: head)
            for f in files { let from = try FileHandle(forReadingFrom: folder.appendingPathComponent(f.name)); defer { try? from.close() }; try Self.copy(f.size, from, to) }
        } catch { try? FileManager.default.removeItem(at: out); throw error }
        return out
    }

    /// Adds a project from a file as a new one. Nothing in the file can reach outside the new project's own folder.
    func unpack(_ url: URL) throws -> UUID {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        guard let all = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw FileProblem.damaged }
        let from = try FileHandle(forReadingFrom: url); defer { try? from.close() }
        guard let start = try from.read(upToCount: 12), start.count == 12, start.prefix(8) == Self.mark else { throw FileProblem.damaged }
        var size = 0
        for byte in start.suffix(4).reversed() { size = size << 8 | Int(byte) }
        guard size < 64 << 20, 12 + size <= all, let head = try from.read(upToCount: size), head.count == size, var h = try? JSONDecoder().decode(Header.self, from: head) else { throw FileProblem.damaged }
        var left = all - 12 - size
        for f in h.files { guard f.name.isPlainFile, f.size >= 0, f.size <= left else { throw FileProblem.damaged }; left -= f.size }
        guard left == 0, Set(h.files.map(\.name)).count == h.files.count else { throw FileProblem.damaged }
        do { try h.project.check() } catch { throw FileProblem.damaged }
        h.project.id = UUID(); h.project.modified = Date()
        let folder = media(h.project.id)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for f in h.files {
                let u = folder.appendingPathComponent(f.name)
                FileManager.default.createFile(atPath: u.path, contents: nil)
                let to = try FileHandle(forWritingTo: u); defer { try? to.close() }
                try Self.copy(f.size, from, to)
            }
            try save(h.project)
        } catch { try? FileManager.default.removeItem(at: self.folder(h.project.id)); throw error }
        return h.project.id
    }

    /// Reads a project file away from the main thread, then shows the new project.
    @MainActor func bring(_ u: URL, _ show: @escaping (UUID) -> Void) {
        guard working == nil else { return }
        working = "Opening"
        Task {
            let r = await Task.detached { Result { try self.unpack(u) } }.value
            working = nil
            // The system leaves its own copy of a file that was opened from another app.
            if u.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: u) }
            switch r { case .success(let id): reload(); show(id); case .failure(let e): problem = e.localizedDescription }
        }
    }

    private static func copy(_ size: Int, _ from: FileHandle, _ to: FileHandle) throws {
        var left = size
        while left > 0 {
            try autoreleasepool {
                guard let d = try from.read(upToCount: min(left, 1 << 20)), !d.isEmpty else { throw FileProblem.damaged }
                try to.write(contentsOf: d); left -= d.count
            }
        }
    }
}
