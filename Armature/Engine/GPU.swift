import CoreImage
import Metal

/// One device, queue and Core Image context for the whole app.
/// Colours are blended in plain sRGB values, which is what other editors do, so grades and blend modes look familiar.
enum GPU {
    static let device: MTLDevice = MTLCreateSystemDefaultDevice()!
    static let queue: MTLCommandQueue = device.makeCommandQueue()!
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    static let context = CIContext(mtlCommandQueue: queue, options: [
        .workingColorSpace: sRGB, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "Armature",
    ])
    static let library: MTLLibrary = device.makeDefaultLibrary()!

    static func cgImage(_ image: CIImage, _ rect: CGRect? = nil) -> CGImage? {
        context.createCGImage(image, from: rect ?? image.extent, format: .RGBA8, colorSpace: sRGB)
    }

    static func texture(_ width: Int, _ height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead, .shaderWrite]
        d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }
}

extension CIImage {
    /// Values used as they are, without colour matching. For masks and data.
    convenience init(plain cg: CGImage) { self.init(cgImage: cg, options: [.colorSpace: NSNull()]) }
}

extension GPU {
    /// Draws a picture so that it stands upright in a texture whose first row is the top, as screens expect.
    static func draw(_ image: CIImage, to texture: MTLTexture, commands: MTLCommandBuffer) {
        let r = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
        let d = CIRenderDestination(mtlTexture: texture, commandBuffer: commands)
        d.isFlipped = true
        d.colorSpace = sRGB
        _ = try? context.startTask(toRender: image.cropped(to: r), from: r, to: d, at: .zero)
    }
}
