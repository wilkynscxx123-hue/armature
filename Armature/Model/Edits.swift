import Foundation
import simd

/// Editing operations. They only touch value types, so undo is a stored copy and every one is easy to test.
extension Composition {
    static let shortest = 1.0 / 60

    /// Cuts a layer in two. Keyframes and speed curves stay intact because only `inset` changes.
    @discardableResult
    mutating func split(_ id: UUID, at t: Double) -> UUID? {
        guard let i = index(id), !layers[i].locked, t > layers[i].start + Self.shortest, t < layers[i].end - Self.shortest else { return nil }
        var tail = layers[i]
        tail.id = UUID()
        tail.inset = tail.contentTime(t)
        tail.duration = tail.end - t
        tail.start = t
        layers[i].duration = t - layers[i].start
        layers.insert(tail, at: i)
        return tail.id
    }

    mutating func trimStart(_ id: UUID, to t: Double) {
        guard let i = index(id), !layers[i].locked else { return }
        let new = min(max(0, t), layers[i].end - Self.shortest)
        layers[i].inset += new - layers[i].start
        layers[i].duration -= new - layers[i].start
        layers[i].start = new
    }

    mutating func trimEnd(_ id: UUID, to t: Double) {
        guard let i = index(id), !layers[i].locked else { return }
        layers[i].duration = max(Self.shortest, t - layers[i].start)
    }

    mutating func move(_ id: UUID, to start: Double) {
        guard let i = index(id), !layers[i].locked else { return }
        layers[i].start = max(0, start)
    }

    @discardableResult
    mutating func duplicate(_ id: UUID) -> UUID? {
        guard let i = index(id) else { return nil }
        var copy = layers[i]
        copy.id = UUID()
        copy.name += " copy"
        layers.insert(copy, at: i)
        return copy.id
    }

    /// Removes a layer. Children keep their place on screen.
    mutating func delete(_ id: UUID, at t: Double, ripple: Bool = false) {
        guard let i = index(id), !layers[i].locked else { return }
        let gone = layers[i]
        for child in layers where child.parent == id { setParent(child.id, to: gone.parent, at: t) }
        layers.removeAll { $0.id == id }
        if ripple { shift(from: gone.end, by: -gone.duration) }
    }

    /// Moves everything that starts at or after `t`, and the markers with it.
    mutating func shift(from t: Double, by d: Double) {
        for i in layers.indices where layers[i].start >= t - 1e-6 && !layers[i].locked { layers[i].start = max(0, layers[i].start + d) }
        for i in markers.indices where markers[i].time >= t - 1e-6 { markers[i].time = max(0, markers[i].time + d) }
    }

    /// Links a layer to a parent without moving it on screen at time `t`. Refuses loops.
    @discardableResult
    mutating func setParent(_ id: UUID, to parent: UUID?, at t: Double) -> Bool {
        guard let i = index(id), parent != id, parent.map({ !isAncestor(id, of: $0) && layer($0) != nil }) ?? true else { return false }
        let old = layers[i], c = old.contentTime(t), before = world(old, at: t)
        layers[i].parent = parent
        var target = before
        if let parent, let p = layer(parent) { target = world(p, at: t).inverse * before }
        let was = old.transform.matrix(at: c)
        func turn(_ m: Mat) -> Double { atan2(m.columns.0.y, m.columns.0.x) * 180 / .pi }
        func size(_ v: SIMD4<Double>) -> Double { simd_length(SIMD3(v.x, v.y, v.z)) }
        let ax = old.transform.anchorX.at(c), ay = old.transform.anchorY.at(c)
        let a = target.apply(ax, ay), b = was.apply(ax, ay)
        layers[i].transform.x.offset(by: a.x - b.x)
        layers[i].transform.y.offset(by: a.y - b.y)
        layers[i].transform.z.offset(by: a.z - b.z)
        layers[i].transform.rotation.offset(by: turn(target) - turn(was))
        layers[i].transform.scaleX.multiply(by: size(target.columns.0) / max(1e-9, size(was.columns.0)))
        layers[i].transform.scaleY.multiply(by: size(target.columns.1) / max(1e-9, size(was.columns.1)))
        return true
    }

    /// Moves the anchor without moving the picture.
    mutating func setAnchor(_ id: UUID, x: Double, y: Double, at t: Double) {
        guard let i = index(id) else { return }
        let l = layers[i], c = l.contentTime(t), p = l.transform.matrix(at: c).apply(x, y)
        layers[i].transform.anchorX.offset(by: x - l.transform.anchorX.at(c))
        layers[i].transform.anchorY.offset(by: y - l.transform.anchorY.at(c))
        layers[i].transform.x.offset(by: p.x - l.transform.x.at(c))
        layers[i].transform.y.offset(by: p.y - l.transform.y.at(c))
        layers[i].transform.z.offset(by: p.z - l.transform.z.at(c))
    }

    /// Holds the frame at `t` for `length` seconds and pushes the rest of the clip along.
    mutating func freeze(_ id: UUID, at t: Double, length: Double) -> UUID? {
        guard let tail = split(id, at: t), let i = index(tail) else { return nil }
        var still = layers[i]
        still.id = UUID()
        still.name += " freeze"
        still.sourceStart = still.sourceTime(content: still.inset)
        still.speed = Animated(0)
        still.duration = length
        still.muted = true
        layers[i].start += length
        layers.insert(still, at: i)
        return still.id
    }

    /// Plays the visible part of a clip backwards.
    mutating func reverse(_ id: UUID) {
        guard let i = index(id) else { return }
        let l = layers[i], a = l.inset, b = l.inset + l.duration
        let last = l.sourceTime(content: b)
        if l.speed.isAnimated {
            let keys = l.speed.keys.map { Keyframe(time: a + b - $0.time, value: -$0.value) }
            // Easing runs the other way, so each segment takes its mirror image from the key before it.
            var out = keys.sorted { $0.time < $1.time }
            let old = l.speed.keys
            for k in 0..<max(0, out.count - 1) {
                let e = old[old.count - 2 - k]
                out[k].ease = Ease(x1: 1 - e.ease.x2, y1: 1 - e.ease.y2, x2: 1 - e.ease.x1, y2: 1 - e.ease.y1)
            }
            layers[i].speed = Animated(-l.speed.base, keys: out)
        } else {
            layers[i].speed = Animated(-l.speed.base)
        }
        layers[i].sourceStart = last - layers[i].speed.integral(to: a)
    }

    /// Times that dragging should stick to.
    func snapTimes(excluding ids: Set<UUID>, playhead: Double) -> [Double] {
        var out = [0, playhead] + markers.map(\.time)
        for l in layers where !ids.contains(l.id) { out += [l.start, l.end] }
        return out
    }

    static func snap(_ edges: [Double], to times: [Double], within limit: Double) -> (offset: Double, time: Double)? {
        var best: (offset: Double, time: Double)?
        for e in edges { for t in times where abs(t - e) <= limit && abs(t - e) < abs(best?.offset ?? .infinity) { best = (t - e, t) } }
        return best
    }
}

extension Animated {
    mutating func offset(by d: Double) { map { $0 + d } }
    mutating func multiply(by m: Double) { map { $0 * m } }
    private mutating func map(_ f: (Double) -> Double) {
        self = Animated(f(base), keys: keys.map { var k = $0; k.value = f(k.value); return k })
    }
}

extension Project {
    mutating func edit(_ compID: UUID, _ change: (inout Composition) -> Void) {
        guard let i = comps.firstIndex(where: { $0.id == compID }) else { return }
        change(&comps[i])
    }

    /// True when `inner` is used somewhere inside `outer`, which would make nesting endless.
    func contains(_ inner: UUID, in outer: UUID) -> Bool {
        var seen = Set<UUID>(), queue = [outer]
        while let c = queue.popLast() {
            if c == inner { return true }
            if seen.insert(c).inserted { queue += comp(c)?.layers.compactMap(\.compID) ?? [] }
        }
        return false
    }

    /// Moves layers into a new composition and leaves one layer in their place.
    @discardableResult
    mutating func precompose(_ ids: Set<UUID>, in compID: UUID, name: String) -> UUID? {
        guard let c = comp(compID) else { return nil }
        let moving = c.layers.filter { ids.contains($0.id) }
        guard let first = c.layers.firstIndex(where: { ids.contains($0.id) }), let t0 = moving.map(\.start).min(), let t1 = moving.map(\.end).max() else { return nil }
        var inner = Composition(name: name, width: c.width, height: c.height)
        inner.background = nil
        inner.layers = moving.map { l in
            var l = l
            l.start -= t0
            // A parent left outside cannot carry the layer any more.
            if let p = l.parent, !ids.contains(p) { l.parent = nil }
            return l
        }
        let holder = Layer(name: name, content: .comp(inner.id), start: t0, duration: t1 - t0)
        comps.append(inner)
        edit(compID) { c in
            c.layers.removeAll { ids.contains($0.id) }
            for i in c.layers.indices where c.layers[i].parent.map(ids.contains) == true { c.layers[i].parent = nil }
            c.layers.insert(holder, at: min(first, c.layers.count))
        }
        return holder.id
    }
}
