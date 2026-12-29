import Foundation
import CoreGraphics
import simd

typealias Mat = simd_double4x4

extension Mat {
    static func move(_ x: Double, _ y: Double, _ z: Double = 0) -> Mat {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(x, y, z, 1)
        return m
    }
    static func scale(_ x: Double, _ y: Double) -> Mat { Mat(diagonal: SIMD4(x, y, 1, 1)) }
    static func rotate(_ degrees: Double, _ axis: SIMD3<Double>) -> Mat {
        degrees == 0 ? matrix_identity_double4x4 : Mat(simd_quatd(angle: degrees * .pi / 180, axis: axis))
    }
    func apply(_ x: Double, _ y: Double, _ z: Double = 0) -> SIMD3<Double> {
        let v = self * SIMD4(x, y, z, 1)
        return SIMD3(v.x, v.y, v.z)
    }
}

extension Transform {
    /// Layer pixels (centre origin, y down) to parent pixels.
    func matrix(at c: Double) -> Mat {
        // A zero scale would make the matrix impossible to invert.
        func safe(_ v: Double) -> Double { abs(v) < 1e-4 ? (v < 0 ? -1e-4 : 1e-4) : v }
        return Mat.move(x.at(c), y.at(c), z.at(c))
            * Mat.rotate(rotationY.at(c), SIMD3(0, 1, 0)) * Mat.rotate(rotationX.at(c), SIMD3(1, 0, 0))
            * Mat.rotate(rotation.at(c), SIMD3(0, 0, 1))
            * Mat.scale(safe(scaleX.at(c)), safe(scaleY.at(c)))
            * Mat.move(-anchorX.at(c), -anchorY.at(c))
    }
}

extension Composition {
    /// Layer pixels to composition pixels through every parent. A loop of parents stops where it repeats.
    func world(_ layer: Layer, at t: Double) -> Mat {
        var m = layer.transform.matrix(at: layer.contentTime(t))
        var seen: Set<UUID> = [layer.id], next = layer.parent
        while let id = next, seen.insert(id).inserted, let p = self.layer(id) {
            m = p.transform.matrix(at: p.contentTime(t)) * m
            next = p.parent
        }
        return m
    }

    func isAncestor(_ id: UUID, of child: UUID) -> Bool {
        var seen = Set<UUID>(), next = layer(child)?.parent
        while let n = next, seen.insert(n).inserted {
            if n == id { return true }
            next = layer(n)?.parent
        }
        return false
    }

    func isThreeD(_ layer: Layer, at t: Double) -> Bool {
        var seen = Set<UUID>(), next: Layer? = layer
        while let l = next, seen.insert(l.id).inserted {
            if l.transform.is3D(at: l.contentTime(t)) { return true }
            next = l.parent.flatMap { self.layer($0) }
        }
        return false
    }

    func camera(at t: Double) -> Camera {
        for l in layers where !l.hidden && l.isActive(at: t) {
            if case .camera(let zoom) = l.content {
                return Camera(zoom: max(1, zoom), view: (world(l, at: t) * Mat.move(0, 0, -max(1, zoom))).inverse, isDefault: false)
            }
        }
        let zoom = max(width, height) * 1.2
        return Camera(zoom: zoom, view: Mat.move(0, 0, zoom), isDefault: true)
    }
}

struct Camera {
    /// Distance in pixels at which a layer shows at its own size.
    var zoom: Double
    var view: Mat
    var isDefault: Bool
    /// nil when the point is behind the camera.
    func project(_ p: SIMD3<Double>) -> CGPoint? {
        let v = view.apply(p.x, p.y, p.z)
        guard v.z > 1 else { return nil }
        return CGPoint(x: v.x * zoom / v.z, y: v.y * zoom / v.z)
    }
}
