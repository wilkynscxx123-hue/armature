import CoreImage
import Metal
import simd

/// Bends a picture with pins. Uses rigid moving least squares (Schaefer, McPhail and Warren, 2006): each point follows the pins
/// near it and turns with them instead of stretching.
enum PuppetWarp {
    struct Handle { var from: SIMD2<Double>; var to: SIMD2<Double> }

    static func handles(_ puppet: Puppet, at c: Double) -> [Handle] {
        puppet.pins.flatMap { pin -> [Handle] in
            let from = SIMD2(pin.rest.x, pin.rest.y), to = SIMD2(pin.x.at(c), pin.y.at(c))
            var out = [Handle(from: from, to: to)]
            if pin.rotation.isAnimated || pin.rotation.base != 0 {
                // Two helpers beside the pin carry its turn.
                let a = pin.rotation.at(c) * .pi / 180, r = 24.0
                for d in [SIMD2(r, 0), SIMD2(0, r)] {
                    out.append(Handle(from: from + d, to: to + SIMD2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a))))
                }
            }
            return out
        }
    }

    static func map(_ v: SIMD2<Double>, _ h: [Handle], stiffness: Double) -> SIMD2<Double> {
        guard h.count > 1 else { return h.first.map { v + $0.to - $0.from } ?? v }
        var total = 0.0, p = SIMD2<Double>.zero, q = SIMD2<Double>.zero
        var w = [Double](repeating: 0, count: h.count)
        for i in h.indices {
            let d = simd_length_squared(h[i].from - v)
            if d < 1e-6 { return h[i].to }
            w[i] = 1 / pow(d, stiffness / 2)
            total += w[i]; p += w[i] * h[i].from; q += w[i] * h[i].to
        }
        p /= total; q /= total
        let d = v - p
        var f = SIMD2<Double>.zero
        for i in h.indices {
            let a = h[i].from - p, b = h[i].to - q
            // Complex numbers: the best turn is the sum of conj(a) * b, applied to d.
            f += w[i] * SIMD2(a.x * b.x + a.y * b.y, a.x * b.y - a.y * b.x)
        }
        let n = simd_length(f)
        guard n > 1e-12 else { return d + q }
        let r = f / n
        return SIMD2(d.x * r.x - d.y * r.y, d.x * r.y + d.y * r.x) + q
    }

    struct Vertex { var position: SIMD2<Float>; var uv: SIMD2<Float> }

    private static let pipeline: MTLRenderPipelineState = {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = GPU.library.makeFunction(name: "meshVertex")
        d.fragmentFunction = GPU.library.makeFunction(name: "meshFragment")
        let c = d.colorAttachments[0]!
        c.pixelFormat = .rgba16Float
        c.isBlendingEnabled = true
        c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
        c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try! GPU.device.makeRenderPipelineState(descriptor: d)
    }()

    /// `image` is in layer space scaled by `density`, centre origin, y up. Returns the same space.
    static func apply(_ puppet: Puppet, to image: CIImage, at c: Double, density k: Double) -> CIImage {
        let h = handles(puppet, at: c)
        let moved = h.contains { simd_distance($0.from, $0.to) > 1e-4 }
        let r = image.extent.integral
        guard moved, puppet.strength > 0, r.width >= 1, r.height >= 1, r.width < 8192, r.height < 8192 else { return image }
        let n = 28
        var grid: [SIMD2<Double>] = []
        var lo = SIMD2(Double(r.minX), Double(r.minY)), hi = SIMD2(Double(r.maxX), Double(r.maxY))
        for y in 0...n { for x in 0...n {
            let at = SIMD2(r.minX + r.width * Double(x) / Double(n), r.minY + r.height * Double(y) / Double(n))
            let layer = SIMD2(at.x / k, -at.y / k)
            let m = map(layer, h, stiffness: max(0.5, puppet.stiffness * 2))
            let mixed = layer + (m - layer) * puppet.strength
            let out = SIMD2(mixed.x * k, -mixed.y * k)
            grid.append(out); lo = simd_min(lo, out); hi = simd_max(hi, out)
        } }
        let box = CGRect(x: lo.x.rounded(.down), y: lo.y.rounded(.down), width: min(8192, (hi.x - lo.x).rounded(.up) + 1), height: min(8192, (hi.y - lo.y).rounded(.up) + 1))
        guard let source = GPU.texture(Int(r.width), Int(r.height)), let target = GPU.texture(Int(box.width), Int(box.height)),
              let commands = GPU.queue.makeCommandBuffer() else { return image }
        GPU.context.render(image, to: source, commandBuffer: commands, bounds: r, colorSpace: GPU.sRGB)

        // Row 0 of a texture is y = 0 of the image, so rows count upwards here.
        func vertex(_ x: Int, _ y: Int) -> Vertex {
            let p = grid[y * (n + 1) + x]
            return Vertex(position: SIMD2(Float((p.x - box.minX) / box.width * 2 - 1), Float(1 - (p.y - box.minY) / box.height * 2)),
                          uv: SIMD2(Float(x) / Float(n), Float(y) / Float(n)))
        }
        var mesh: [Vertex] = []
        mesh.reserveCapacity(n * n * 6)
        for y in 0..<n { for x in 0..<n {
            let a = vertex(x, y), b = vertex(x + 1, y), c = vertex(x, y + 1), d = vertex(x + 1, y + 1)
            mesh += [a, b, c, b, d, c]
        } }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let buffer = GPU.device.makeBuffer(bytes: mesh, length: MemoryLayout<Vertex>.stride * mesh.count),
              let e = commands.makeRenderCommandEncoder(descriptor: pass) else { return image }
        e.setRenderPipelineState(pipeline)
        e.setVertexBuffer(buffer, offset: 0, index: 0)
        e.setFragmentTexture(source, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: mesh.count)
        e.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        guard commands.status == .completed, let out = CIImage(mtlTexture: target, options: [.colorSpace: GPU.sRGB]) else { return image }
        return out.transformed(by: CGAffineTransform(translationX: box.minX, y: box.minY))
    }
}
