import SwiftUI

/// Everything one open project needs. Views read it; every change to the project goes through `perform` or `live`.
@MainActor
final class EditorStore: ObservableObject {
    enum Author: String, Codable { case you, assistant }
    struct Step: Identifiable { let id = UUID(); var title: String; var author: Author; var before: Project; var after: Project; var date = Date() }

    @Published private(set) var project: Project
    @Published private(set) var compID: UUID
    /// Compositions opened on the way to this one.
    @Published private(set) var path: [UUID] = []
    @Published var selection: Set<UUID> = [] { didSet { if selection != oldValue { focus = nil; keySelection = [] } } }
    /// The property shown in the graph editor.
    @Published var focus: Prop?
    @Published var keySelection: Set<UUID> = []
    @Published var time = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var past: [Step] = []
    @Published private(set) var future: [Step] = []
    @Published var problem: Problem?
    /// Grows each time something fails, which makes the related control shake.
    @Published private(set) var failures = 0
    /// Layer that an effect or preset has just landed on.
    @Published private(set) var landed: (layer: UUID, count: Int)?

    /// Long work in progress. The whole editor waits for it, so nothing can change under it.
    @Published private(set) var work: (text: String, progress: Double)?
    final class Stop: @unchecked Sendable { var asked = false }
    private var stopper = Stop()

    /// Runs a job off the main thread, shows how far it is, and reports a failure as a message. nil when it failed or was stopped.
    func run<T>(_ text: String, _ job: @escaping (_ progress: @escaping (Double) -> Void, _ stop: Stop) throws -> T) async -> T? {
        guard work == nil else { return nil }
        pause(); finishGesture()
        let s = Stop(); stopper = s; work = (text, 0)
        defer { work = nil }
        do {
            return try await Task.detached(priority: .userInitiated) {
                var last = -1.0
                return try job({ p in guard p - last > 0.005 else { return }; last = p; Task { @MainActor [weak self] in if self?.work != nil { self?.work?.progress = p } } }, s)
            }.value
        } catch is CancellationError { return nil } catch { fail(error.localizedDescription); return nil }
    }
    func stopWork() { stopper.asked = true }

    struct Problem: Identifiable { let id = UUID(); var text: String }

    let library: Library?
    let media: MediaStore, mixer: Mixer, renderer: Renderer
    private let player = Player()
    private var link: CADisplayLink?
    private var gesture: (title: String, before: Project)?

    init(_ project: Project, library: Library?, folder: URL) {
        self.project = project
        self.library = library
        compID = project.root
        media = MediaStore(folder: folder); mixer = Mixer(media: folder); renderer = Renderer(frames: media)
    }

    var comp: Composition { project.comp(compID) ?? project.rootComp }
    var layers: [Layer] { comp.layers }
    var selected: Layer? { selection.count == 1 ? comp.layer(selection.first!) : nil }
    var duration: Double { max(comp.duration, 0) }
    var frame: Double { 1 / project.fps }

    // MARK: Changing the project

    /// One undoable change. Returns false when nothing changed.
    @discardableResult
    func perform(_ title: String, by author: Author = .you, sound: UISound? = nil, _ change: (inout Project) -> Void) -> Bool {
        finishGesture()
        let before = project
        change(&project)
        guard project != before else { return false }
        record(Step(title: title, author: author, before: before, after: project))
        if let sound { Sounds.shared.play(sound) }
        return true
    }

    @discardableResult
    func edit(_ title: String, by author: Author = .you, sound: UISound? = nil, _ change: (inout Composition) -> Void) -> Bool {
        perform(title, by: author, sound: sound) { $0.edit(compID, change) }
    }

    @discardableResult
    func editLayer(_ id: UUID, _ title: String, by author: Author = .you, sound: UISound? = nil, _ change: (inout Layer) -> Void) -> Bool {
        guard let l = comp.layer(id), !l.locked else { fail("This layer is locked."); return false }
        return edit(title, by: author, sound: sound) { c in if let i = c.index(id) { change(&c.layers[i]) } }
    }

    /// Changes during a drag. They become one undo step when `finishGesture` runs.
    func live(_ title: String, _ change: (inout Composition) -> Void) {
        if gesture == nil { gesture = (title, project) }
        project.edit(compID, change)
    }
    func liveLayer(_ id: UUID, _ title: String, _ change: (inout Layer) -> Void) {
        guard comp.layer(id)?.locked == false else { return }
        live(title) { c in if let i = c.index(id) { change(&c.layers[i]) } }
    }
    func finishGesture() {
        guard let g = gesture else { return }
        gesture = nil
        if project != g.before { record(Step(title: g.title, author: .you, before: g.before, after: project)) }
    }

    private func record(_ s: Step) {
        past.append(s)
        if past.count > 200 { past.removeFirst() }
        future = []
        settle()
    }

    func undo() {
        finishGesture()
        guard let s = past.popLast() else { return }
        future.append(s); project = s.before; settle()
    }
    func redo() {
        guard let s = future.popLast() else { return }
        past.append(s); project = s.after; settle()
    }
    /// Goes back to just before a step in the history.
    func rewind(before id: UUID) { while past.contains(where: { $0.id == id }) { undo() } }

    private func settle() {
        project.modified = Date()
        if project.comp(compID) == nil { compID = project.root; path = [] }
        let live = Set(comp.layers.map(\.id))
        if !selection.isSubset(of: live) { selection.formIntersection(live) }
        library?.saveLater(project)
        if isPlaying { play() }
    }

    func fail(_ text: String) {
        problem = Problem(text: text); failures += 1
        Sounds.shared.play(.error)
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    // MARK: Playback

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard duration > 0 else { return }
        if time >= duration - frame { time = 0 }
        isPlaying = true
        player.play(project, comp: compID, from: time, mixer: mixer)
        if link == nil {
            let l = CADisplayLink(target: Tick { [weak self] in self?.tick() }, selector: #selector(Tick.fire))
            l.add(to: .main, forMode: .common); link = l
        }
    }
    func pause() {
        guard isPlaying else { return }
        isPlaying = false; player.stop(); link?.invalidate(); link = nil
        time = snapped(time)
    }
    private func tick() {
        let t = player.time
        if t >= duration { pause(); time = max(0, duration - frame) } else { time = t }
    }
    func seek(_ t: Double) {
        if isPlaying { pause() }
        time = min(max(0, snapped(t)), max(0, duration)); player.seek(time)
    }
    func snapped(_ t: Double) -> Double { (t * project.fps).rounded() / project.fps }

    private final class Tick { let f: () -> Void; init(_ f: @escaping () -> Void) { self.f = f }; @objc func fire() { f() } }

    // MARK: Layers

    func add(_ layer: Layer, title: String? = nil, by author: Author = .you) {
        edit(title ?? "Add \(layer.name)", by: author, sound: .addLayer) { c in
            let at = selection.compactMap { c.index($0) }.min() ?? 0
            var l = layer; l.color = c.layers.count % 6
            c.layers.insert(l, at: at)
        }
        selection = [layer.id]
    }

    func addMedia(_ refs: [MediaRef], by author: Author = .you) {
        guard !refs.isEmpty else { return }
        var ids: [UUID] = []
        perform(refs.count == 1 ? "Add \(refs[0].name)" : "Add \(refs.count) files", by: author, sound: .addLayer) { p in
            p.media += refs
            p.edit(compID) { c in
                // Pictures and videos follow each other from the playhead; sounds start at the playhead together.
                var t = c.layers.isEmpty ? 0 : time
                for r in refs {
                    var l = Layer(name: r.name, content: .media(r.id), start: r.kind == .audio ? time : t, duration: r.kind == .image ? 4 : max(Composition.shortest, r.duration))
                    l.color = c.layers.count % 6
                    if r.kind != .audio {
                        let k = min(c.width / r.width, c.height / r.height)
                        l.transform.scaleX = Animated(k); l.transform.scaleY = Animated(k); t += l.duration
                    }
                    ids.append(l.id)
                    if r.kind == .audio { c.layers.append(l) } else { c.layers.insert(l, at: 0) }
                }
            }
        }
        selection = Set(ids.suffix(1))
    }

    func split() {
        let ids = selection.isEmpty ? Set(comp.layers.filter { $0.isActive(at: time) }.map(\.id)) : selection
        var tails: Set<UUID> = []
        if !edit("Split", sound: .tap, { c in for id in ids { if let t = c.split(id, at: time) { tails.insert(t) } } }) { fail("Move the playhead over the middle of a clip to split it."); return }
        selection = tails
    }
    func deleteSelection(ripple: Bool = false) {
        let ids = selection
        guard !ids.isEmpty else { return fail("Select a layer first.") }
        if !edit(ripple ? "Ripple delete" : "Delete", sound: .menuClose, { c in for id in ids { c.delete(id, at: time, ripple: ripple) } }) { fail("This layer is locked.") }
    }
    func duplicateSelection() {
        var made: Set<UUID> = []
        edit("Duplicate", sound: .addLayer) { c in for id in selection { if let n = c.duplicate(id) { made.insert(n) } } }
        if !made.isEmpty { selection = made }
    }
    func group() {
        guard selection.count > 1 else { return fail("Select two or more layers to group them.") }
        let g = UUID(), ids = selection
        edit("Group") { c in for i in c.layers.indices where ids.contains(c.layers[i].id) { c.layers[i].group = g } }
    }
    func ungroup() { let ids = selection; edit("Ungroup") { c in for i in c.layers.indices where ids.contains(c.layers[i].id) { c.layers[i].group = nil } } }
    func select(_ id: UUID, extend: Bool = false) {
        let g = comp.layer(id)?.group
        let ids = g == nil ? [id] : Set(layers.filter { $0.group == g }.map(\.id))
        if extend { selection.formSymmetricDifference(ids) } else { selection = ids }
    }
    func precompose() {
        guard !selection.isEmpty else { return fail("Select the layers to nest.") }
        var holder: UUID?
        perform("Nest layers", sound: .addLayer) { holder = $0.precompose(selection, in: compID, name: "Nested \($0.comps.count)") }
        if let holder { selection = [holder] }
    }
    func open(_ id: UUID) { guard project.comp(id) != nil, id != compID else { return }; pause(); path.append(compID); compID = id; selection = []; time = 0; Sounds.shared.play(.workspace) }
    func closeComp() { guard let up = path.popLast() else { return }; pause(); compID = up; selection = []; time = 0; Sounds.shared.play(.workspace) }

    /// The picture the home screen shows for this project.
    func savePoster() {
        guard let library, !project.rootComp.layers.isEmpty else { return }
        let c = project.rootComp, img = renderer.image(project, at: min(max(0, c.duration - frame), max(time, c.duration * 0.3)), options: .init(scale: 480 / max(c.width, c.height)))
        if let g = GPU.cgImage(img) { try? UIImage(cgImage: g).jpegData(compressionQuality: 0.8)?.write(to: library.poster(project.id), options: .atomic) }
    }

    /// All parts of the separated figure a layer belongs to.
    func figure(of id: UUID) -> Set<UUID> {
        guard let tag = comp.layer(id)?.part else { return [] }
        return Set(layers.filter { $0.part?.figure == tag.figure }.map(\.id))
    }

    // MARK: Properties

    /// Sets what the user sees now: a keyframe when the property is animated, otherwise its constant.
    func set(_ p: Prop, _ v: Double, on id: UUID, title: String = "Change value") {
        liveLayer(id, title) { l in
            guard var a = l[p] else { return }
            a.set(v, at: l.contentTime(time)); l[p] = a
        }
    }
    /// Sets a marker at the playhead, or takes the one there away.
    func toggleMarker() { edit("Marker", sound: .keyframe) { c in if let i = c.markers.firstIndex(where: { abs($0.time - time) < frame / 2 }) { c.markers.remove(at: i) } else { c.markers.append(Marker(time: time, color: c.markers.count)) } } }
    func toggleKey(_ p: Prop, on id: UUID) {
        guard let l = comp.layer(id), let a = l[p] else { return }
        let c = l.contentTime(time)
        if let k = a.key(at: c) { editLayer(id, "Remove keyframe", sound: .tap) { l in var a = l[p]!; a.removeKey(k.id); l[p] = a } }
        else { editLayer(id, "Add keyframe", sound: .keyframe) { l in var a = l[p]!; a.setKey(a.at(c), at: c); l[p] = a } }
        focus = p
    }

    /// Puts other media into a layer. Its size on the canvas, timing, movement, masks and effects stay.
    @discardableResult
    func replace(_ id: UUID, with ref: MediaRef) -> Bool {
        guard let l = comp.layer(id), ref.kind != .audio, ref.width > 0, ref.height > 0 else { fail("Choose a picture or video to put in this layer."); return false }
        let old = Renderer.size(of: l, in: project, comp: comp), k = max(old.width / ref.width, old.height / ref.height)
        guard k > 0 else { fail("This layer has no picture to replace."); return false }
        return editLayer(id, "Put \(ref.name) in \(l.name)", sound: .addLayer) { l in
            l.content = .media(ref.id); l.name = ref.name; l.cutout = nil; l.part = nil; l.puppet = nil; l.sourceStart = 0
            for q in [Prop.scaleX, .scaleY] { l[q]?.multiply(by: k) }
            for q in [Prop.anchorX, .anchorY] { l[q]?.multiply(by: 1 / k) }
            for m in l.masks.indices { for q in [MaskProp.x, .y, .width, .height, .feather, .expansion] { l.masks[m][q].multiply(by: 1 / k) } }
        }
    }

    func addEffect(_ d: EffectDef, to id: UUID? = nil, by author: Author = .you) {
        guard let id = id ?? selection.first else { return fail("Select a layer, then choose an effect.") }
        let e = d.instance()
        let ok = editLayer(id, "Add \(d.title)", by: author, sound: .effect) { l in
            if l.graph != nil { l.graph!.append(e) } else { l.effects.append(e) }
        }
        if ok { landed = (id, (landed?.count ?? 0) + 1) }
    }
}
