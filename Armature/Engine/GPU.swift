import AVFoundation
import CoreImage
import Metal

/// One device, queue and Core Image context for the whole app.
/// Colours are blended in plain sRGB values, which is what other editors do, so grades and blend modes look familiar.
enum GPU {
    static let device: MTLDevice = MTLCreateSystemDefaultDevice()!
    static let queue: MTLCommandQueue = device.makeCommandQueue()!
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    /// How values are stored in video files. Must match the Rec. 709 label they are written with, or films come out too light.
    static let video = CVImageBufferCreateColorSpaceFromAttachments(rec709 as CFDictionary)?.takeRetainedValue() ?? CGColorSpace(name: CGColorSpace.itur_709)!
    private static let rec709: [CFString: CFString] = [kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
                                                       kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2]
    static let videoLabel = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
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
