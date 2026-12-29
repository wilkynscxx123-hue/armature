import CoreImage

/// A colour table from a .cube file, the format grading programs exchange.
struct ColorLook {
    enum Problem: LocalizedError {
        case unreadable, oneDimensional, range
        var errorDescription: String? {
            switch self {
            case .unreadable: return "This is not a .cube colour look, or it is damaged."
            case .oneDimensional: return "This look only has separate curves for red, green and blue. Export it as a 3D .cube file."
            case .range: return "This look is made for footage outside the normal brightness range, which Armature does not edit."
            }
        }
    }
    let side: Int, table: Data

    static func read(_ url: URL) throws -> ColorLook {
        guard let n = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, n < 16 << 20 else { throw Problem.unreadable }
        return try parse(String(contentsOf: url, encoding: .utf8))
    }
    static func parse(_ text: String) throws -> ColorLook {
        var side = 0, v: [Float] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let p = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = p.first, !first.hasPrefix("#") else { continue }
            if let r = Float(first) {
                guard side > 0, p.count == 3, let g = Float(p[1]), let b = Float(p[2]), r.isFinite, g.isFinite, b.isFinite, v.count < side * side * side * 4 else { throw Problem.unreadable }
                v += [r, g, b].map { min(1, max(0, $0)) } + [1]
                continue
            }
            let numbers = p.dropFirst().compactMap { Float($0) }
            switch first {
            case "LUT_3D_SIZE":
                guard side == 0, p.count == 2, let n = Int(p[1]), (2...64).contains(n) else { throw Problem.unreadable }
                side = n; v.reserveCapacity(n * n * n * 4)
            case "LUT_1D_SIZE": throw Problem.oneDimensional
            case "DOMAIN_MIN": guard numbers == [0, 0, 0] else { throw Problem.range }
            case "DOMAIN_MAX": guard numbers == [1, 1, 1] else { throw Problem.range }
            default: continue
            }
        }
        guard side > 0, v.count == side * side * side * 4 else { throw Problem.unreadable }
        return ColorLook(side: side, table: v.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    func apply(to img: CIImage, _ amount: Double) -> CIImage {
        // Graded without transparency, then laid back into the picture's own outline.
        let graded = img.unpremultiplyingAlpha().settingAlphaOne(in: img.extent).applyingFilter("CIColorCube", parameters: ["inputCubeDimension": side, "inputCubeData": table])
        return EffectLibrary.opacity(graded, amount).applyingFilter("CISourceAtopCompositing", parameters: ["inputBackgroundImage": img]).cropped(to: img.extent)
    }
}
