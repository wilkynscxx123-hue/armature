import PhotosUI
import SwiftUI

/// How the editor looks right now. None of it belongs to the project.
@MainActor
final class EditorUI: ObservableObject {
    @Published var zoom = 90.0
    @Published var canvas = CanvasMode.move
    @Published var pin: UUID?
    @Published var snapping = true
    @Published var expanded = true
    @Published var adding = false
    @Published var arranging = false
    @Published var sheet: Sheet?
    @Published var node: UUID?
    @Published var brush = PartEditor.Brush()
    @Published var brushTool = PartEditor.Tool.erase
    @Published var showRebuilt = false
    /// A panel the layout does not hold, shown over it for a moment.
    @Published var extra: Panel?
    var isWide = false
    func open(_ p: Panel, in w: Workspace) { if (isWide ? w.wide : w.narrow).panels.contains(p) { showPanel(p) } else { extra = p } }
    let assistant = Assistant()
    let art: ClipArt
    enum Sheet: String, Identifiable { case workspaces, export, settings, text, captions, separate; var id: String { rawValue } }
    init(store: EditorStore) { art = ClipArt(folder: store.media.folder, mixer: store.mixer) }
}

struct EditorScreen: View {
    @StateObject private var store: EditorStore
    @StateObject private var ui: EditorUI
    @StateObject private var pointer = Pointer()
    @EnvironmentObject var settings: Settings
    @Environment(\.horizontalSizeClass) private var wide
    @State private var picked: [PhotosPickerItem] = []
    @State private var picking = false
    @State private var files = false
    @State private var importing = false
    @State private var naming = false
    @State private var name = ""
    var close: () -> Void

    init(project: Project, library: Library, close: @escaping () -> Void) {
        let s = EditorStore(project, library: library, folder: library.media(project.id))
        _store = StateObject(wrappedValue: s); _ui = StateObject(wrappedValue: EditorUI(store: s)); self.close = close
    }

    var body: some View {
        GeometryReader { g in
            let isWide = g.size.width > 700
            VStack(spacing: 0) {
                bar(isWide).onAppear { ui.isWide = isWide }.onChange(of: isWide) { ui.isWide = $1 }
                DockView(dock: isWide ? settings.current.wide : settings.current.narrow, path: [], change: { change($0, isWide) })
                    .padding(.horizontal, isWide ? 5 : 0).padding(.bottom, isWide ? 5 : 0)
            }
            .overlay(alignment: isWide ? .bottomLeading : .bottomTrailing) {
                if !ui.arranging {
                    GooMenu(items: addItems, open: $ui.adding).padding(isWide ? 22 : 14).offset(x: isWide ? g.size.width * 0.34 : 0)
                }
            }
        }
        .background(Ink.desk.ignoresSafeArea())
        .tracksPointer(pointer)
        .environmentObject(store).environmentObject(ui).environmentObject(pointer)
        .overlay(alignment: .top) { if let p = store.problem { Notice(text: p.text) { store.problem = nil }.id(p.id).padding(.top, 54) } }
        .overlay { if importing { Busy(text: "Copying your media into the project") } else if let w = store.work { Busy(text: w.text, progress: w.progress) { store.stopWork() } } }
        .animation(Motion.panel, value: store.work == nil)
        .sheet(item: $ui.extra) { p in PanelView(panel: p).environmentObject(store).environmentObject(ui).environmentObject(pointer).environmentObject(settings).preferredColorScheme(settings.theme.scheme).presentationDetents([.medium, .large]).presentationBackground(Ink.panel) }
        .animation(Motion.panel, value: store.problem?.id)
        .photosPicker(isPresented: $picking, selection: $picked, matching: .any(of: [.images, .videos]))
        .onChange(of: picked) { _, items in if !items.isEmpty { picked = []; Task { await load(items) } } }
        .fileImporter(isPresented: $files, allowedContentTypes: [.movie, .image, .audio], allowsMultipleSelection: true) { r in
            switch r { case .success(let urls): bring(urls); case .failure(let e): store.fail(e.localizedDescription) }
        }
        .sheet(item: $ui.sheet) { s in
            Group {
                switch s {
                case .workspaces: WorkspaceSheet()
                case .export: ExportSheet(project: store.project, renderer: store.renderer, mixer: store.mixer)
                case .settings: SettingsSheet(project: store)
                case .text: TextSheet()
                case .captions: CaptionSheet()
                case .separate: SeparateSheet()
                }
            }
            .environmentObject(store).environmentObject(ui).environmentObject(settings).preferredColorScheme(settings.theme.scheme)
        }
        .onChange(of: ui.sheet) { _, s in Sounds.shared.play(s == nil ? .menuClose : .panel); if s != nil { store.pause() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in store.media.releaseMemory() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in store.pause(); store.finishGesture() }
        .alert("Rename project", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Rename") { let n = name.trimmingCharacters(in: .whitespaces); if !n.isEmpty { store.perform("Rename project") { $0.name = n } } }
            Button("Cancel", role: .cancel) {}
        }
        .background(shortcuts)
    }

    private func change(_ d: Dock, _ isWide: Bool) {
        // A preset is never overwritten: the first change to one makes the user's own copy.
        var w = settings.current
        if Workspace.isPreset(w.id) {
            w = w.copy(named: "My \(w.name)")
            if isWide { w.wide = d } else { w.narrow = d }
            settings.customWorkspaces.append(w); settings.workspace = w.id
        } else if let i = settings.customWorkspaces.firstIndex(where: { $0.id == w.id }) {
            if isWide { settings.customWorkspaces[i].wide = d } else { settings.customWorkspaces[i].narrow = d }
        }
    }

    private func bar(_ isWide: Bool) -> some View {
        HStack(spacing: isWide ? 4 : 0) {
            IconButton(.back, "Projects") { store.pause(); store.finishGesture(); store.savePoster(); close() }.accessibilityIdentifier("close-project")
            Button { name = store.project.name; naming = true } label: { Text(store.project.name).font(Face.heading).foregroundStyle(Ink.text).lineLimit(1).frame(minHeight: 44) }.accessibilityHint("Renames the project")
            Spacer(minLength: 4)
            if ui.arranging {
                Button("Done") { animate(Motion.stage) { ui.arranging = false }; Sounds.shared.play(.save) }.buttonStyle(FilledStyle()).accessibilityIdentifier("arrange-done")
            } else {
                Button { animate(Motion.panel) { settings.advanced.toggle() } } label: {
                    Text(settings.advanced ? "Advanced" : "Simple").font(Face.label).foregroundStyle(Ink.text).contentTransition(.numericText()).padding(.horizontal, 10).frame(height: 30).background(Ink.raised, in: Notched(cut: 6)).frame(minHeight: 44)
                }.buttonStyle(PressStyle(sound: .workspace)).accessibilityLabel("Editing mode").accessibilityValue(settings.advanced ? "Advanced" : "Simple").accessibilityIdentifier("mode")
                Button { ui.sheet = .workspaces } label: {
                    HStack(spacing: 6) { IconView(.workspace, size: 18); if isWide { Text("Layout: \(settings.current.name)").font(Face.label) } }
                        .foregroundStyle(Ink.text).padding(.horizontal, 9).frame(height: 30).background(Ink.raised, in: Notched(cut: 6)).frame(minHeight: 44)
                }.buttonStyle(PressStyle()).accessibilityLabel("Editor layout").accessibilityValue(settings.current.name).accessibilityIdentifier("workspace")
                ThemeButton()
                IconButton(.settings, "Settings") { ui.sheet = .settings }.accessibilityIdentifier("settings")
                Button { ui.sheet = .export } label: { HStack(spacing: 6) { IconView(.export, size: 17); if isWide { Text("Export") } }.font(Face.label).foregroundStyle(Ink.onMark).padding(.horizontal, 11).frame(height: 30).background(Ink.mark, in: Notched(cut: 6)).frame(minHeight: 44) }
                    .buttonStyle(PressStyle()).accessibilityLabel("Export").accessibilityIdentifier("export")
            }
        }
        .padding(.horizontal, 6).frame(height: 46).background(Ink.desk)
    }

    private var addItems: [GooItem] {
        [
            GooItem(icon: .media, title: "Photos") { picking = true },
            GooItem(icon: .folder, title: "Files") { files = true },
            GooItem(icon: .text, title: "Text") { store.add(Layer(name: "Text", content: .text(TextSpec()), start: store.time, duration: 4)); ui.sheet = .text },
            GooItem(icon: .shape, title: "Shape") { store.add(Layer(name: "Shape", content: .shape(ShapeSpec()), start: store.time, duration: 4)) },
            GooItem(icon: .adjustment, title: "Adjust") { store.add(Layer(name: "Adjustment", content: .adjustment, start: store.time, duration: max(2, store.duration - store.time))) },
            GooItem(icon: .null, title: "Null") { store.add(Layer(name: "Null", content: .null, start: store.time, duration: max(2, store.duration - store.time))) },
        ]
    }

    private func load(_ items: [PhotosPickerItem]) async {
        importing = true
        var urls: [URL] = []
        for i in items { if let f = try? await i.loadTransferable(type: PickedFile.self) { urls.append(f.url) } }
        if urls.count < items.count { store.fail("\(items.count - urls.count) of \(items.count) items could not be loaded from Photos.") }
        bring(urls, removing: true)
    }

    private func bring(_ urls: [URL], removing: Bool = false) {
        importing = true
        let folder = store.media.folder
        Task.detached {
            var refs: [MediaRef] = [], bad: String?
            for u in urls { do { refs.append(try Library.importFile(u, into: folder)) } catch { bad = error.localizedDescription }; if removing { try? FileManager.default.removeItem(at: u) } }
            let done = refs, problem = bad
            await MainActor.run { importing = false; animate(Motion.land) { store.addMedia(done) }; if let problem { store.fail(problem) } }
        }
    }

    private func run(_ s: Shortcut) {
        switch s {
        case .undo: store.undo()
        case .split: store.split()
        case .duplicate: store.duplicateSelection()
        case .group: store.group()
        case .keyframe: if let l = store.selected { store.toggleKey(store.focus ?? .x, on: l.id) }
        case .cutout: if let l = store.selected { Task { await AITools.cutOut(l, store) } }
        case .marker: store.toggleMarker()
        case .layout: ui.sheet = .workspaces
        case .export: ui.sheet = .export
        }
    }

    private var shortcuts: some View {
        Group {
            Button("") { store.togglePlay() }.keyboardShortcut(.space, modifiers: [])
            Button("") { store.redo() }.keyboardShortcut(KeyEquivalent(Character(settings.key(.undo))), modifiers: [.command, .shift])
            Button("") { store.deleteSelection() }.keyboardShortcut(.delete, modifiers: [])
            Button("") { store.seek(store.time - store.frame) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") { store.seek(store.time + store.frame) }.keyboardShortcut(.rightArrow, modifiers: [])
            ForEach(Shortcut.allCases) { s in Button("") { run(s) }.keyboardShortcut(KeyEquivalent(Character(settings.key(s)))) }
        }.opacity(0).accessibilityHidden(true)
    }
}

struct PickedFile: Transferable {
    var url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try take($0) }
        FileRepresentation(importedContentType: .image) { try take($0) }
    }
    private static func take(_ r: ReceivedTransferredFile) throws -> PickedFile {
        let to = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + r.file.lastPathComponent)
        try FileManager.default.copyItem(at: r.file, to: to)
        return PickedFile(url: to)
    }
}

/// A message that says what went wrong and what to do, then leaves.
struct Notice: View {
    var text: String, done: () -> Void
    @State private var knock = 0
    var body: some View {
        Text(text).font(Face.label).foregroundStyle(Ink.text).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 11)
            .background(Ink.raised, in: Notched()).overlay(Notched().strokeBorder(Ink.line)).shadow(color: .black.opacity(0.25), radius: 12, y: 5)
            .frame(maxWidth: 420).padding(.horizontal, 16).shakes(knock)
            .transition(.move(edge: .top).combined(with: .opacity)).onTapGesture(perform: done)
            .task { knock += 1; UIAccessibility.post(notification: .announcement, argument: text); try? await Task.sleep(for: .seconds(4)); done() }
            .accessibilityIdentifier("notice")
    }
}

/// Work without a known length. The two limbs of the logo walk.
struct Busy: View {
    var text: String, progress: Double?, stop: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduce
    init(text: String, progress: Double? = nil, stop: (() -> Void)? = nil) { self.text = text; self.progress = progress; self.stop = stop }
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                TimelineView(.animation(minimumInterval: 1 / 60, paused: reduce)) { t in
                    Logo(swing: 1 + sin(t.date.timeIntervalSinceReferenceDate * 5) * 0.11, bar: progress ?? 1).foregroundStyle(Ink.text).frame(width: 60, height: 60)
                }
                Text(text).font(Face.label).foregroundStyle(Ink.text).multilineTextAlignment(.center)
                if let progress { Text("\(Int(progress * 100))%").font(Face.clock(24)).foregroundStyle(Ink.text).contentTransition(.numericText()) }
                if let stop { Button("Stop", action: stop).buttonStyle(FilledStyle(strong: false)) }
            }
            .padding(26).background(Ink.panel, in: Notched(cut: 12)).shadow(color: .black.opacity(0.3), radius: 24, y: 10)
        }
        .transition(.opacity)
    }
}

struct ThemeButton: View {
    @EnvironmentObject var settings: Settings
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        IconButton(scheme == .dark ? .moon : .sun, "Appearance: \(settings.theme.title)") { settings.theme = scheme == .dark ? .light : .dark }
            .contextMenu { ForEach(Theme.allCases) { t in Button(t.title) { settings.theme = t } } }
            .accessibilityIdentifier("theme")
    }
}

// MARK: Docks

struct DockView: View {
    @EnvironmentObject var ui: EditorUI
    @EnvironmentObject var settings: Settings
    var dock: Dock, path: [Bool], change: (Dock) -> Void
    var root: Dock { dock }
    var body: some View { DockNode(dock: dock, root: dock, path: [], change: change) }
}

private struct DockNode: View {
    @EnvironmentObject var ui: EditorUI
    var dock: Dock, root: Dock, path: [Bool], change: (Dock) -> Void
    @State private var live: Double?
    var body: some View {
        switch dock {
        case .tabs(let p, let shown): TabGroup(panels: p, shown: shown, root: root, change: change)
        case .split(let vertical, let share, let a, let b):
            GeometryReader { g in
                let gap = 6.0, total = (vertical ? g.size.height : g.size.width) - gap, first = max(40, total * (live ?? share))
                let stack = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                stack {
                    DockNode(dock: a, root: root, path: path + [false], change: change).frame(width: vertical ? nil : first, height: vertical ? first : nil)
                    ZStack { Color.clear; Capsule().fill(live == nil ? Ink.faint.opacity(0.55) : Ink.mark).frame(width: vertical ? 34 : 3, height: vertical ? 3 : 34) }
                        .frame(width: vertical ? nil : gap, height: vertical ? gap : nil).contentShape(Rectangle().inset(by: -7))
                        .highPriorityGesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { v in
                            live = min(0.88, max(0.12, share + (vertical ? v.translation.height : v.translation.width) / total))
                        }.onEnded { _ in if let l = live { change(root.resizing(path, to: l)) }; live = nil })
                        .zIndex(2).accessibilityElement().accessibilityLabel("Divider").accessibilityAdjustableAction { change(root.resizing(path, to: share + ($0 == .increment ? 0.05 : -0.05))) }
                    DockNode(dock: b, root: root, path: path + [true], change: change)
                }
            }
        }
    }
}

private struct TabGroup: View {
    @EnvironmentObject var ui: EditorUI
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var pointer: Pointer
    @Environment(\.accessibilityReduceMotion) private var reduce
    var panels: [Panel], shown: Panel, root: Dock, change: (Dock) -> Void
    @State private var now: Panel?
    @State private var over: Dock.Edge?
    @State private var bend = 0.0
    @Namespace private var line
    private var current: Panel { now.flatMap { panels.contains($0) ? $0 : nil } ?? shown }

    var body: some View {
        VStack(spacing: 0) {
            if panels.count > 1 || ui.arranging { tabs }
            PanelView(panel: current).frame(maxWidth: .infinity, maxHeight: .infinity).id(current)
                .transition(reduce ? .opacity : entrance(current))
                .distortionEffect(ShaderLibrary.sheet(.float2(400, 300), .float(bend)), maxSampleOffset: CGSize(width: 0, height: 40), isEnabled: bend > 0.001 && current != .preview)
                .allowsHitTesting(!ui.arranging)
        }
        .background(Ink.panel).clipShape(Notched(cut: 9))
        .overlay { if ui.arranging { arrange } }
        .onReceive(NotificationCenter.default.publisher(for: .showPanel)) { n in if let p = n.object as? Panel, panels.contains(p) { open(p) } }
    }

    /// Each kind of panel comes in its own way: libraries slide up like drawers, curves unroll, the assistant swings from its hinge.
    private func entrance(_ p: Panel) -> AnyTransition {
        switch p {
        case .effects, .media: return .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .opacity)
        case .graph, .nodes: return .asymmetric(insertion: .scale(scale: 0.9, anchor: .leading).combined(with: .opacity), removal: .opacity)
        case .assistant: return .asymmetric(insertion: .modifier(active: Hinge(angle: 14), identity: Hinge(angle: 0)).combined(with: .opacity), removal: .opacity)
        case .character: return .asymmetric(insertion: .scale(scale: 1.06).combined(with: .opacity), removal: .opacity)
        default: return .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity)
        }
    }
    private struct Hinge: ViewModifier { var angle: Double; func body(content: Content) -> some View { content.rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), anchor: .top) } }

    private func open(_ p: Panel) {
        guard p != current else { return }
        Sounds.shared.play(.panel)
        if !reduce, p == .effects || p == .media { bend = 1; withAnimation(.spring(response: 0.5, dampingFraction: 0.55)) { bend = 0 } }
        animate(Motion.panel) { now = p }
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(panels) { p in
                    Button { open(p) } label: {
                        HStack(spacing: 5) { IconView(Icon(p), size: 16); Text(p.title).font(Face.label) }
                            .foregroundStyle(p == current ? Ink.text : Ink.faint).padding(.horizontal, 11).frame(height: 36)
                            .overlay(alignment: .bottom) { if p == current { Rectangle().fill(Ink.mark).frame(height: 2.5).matchedGeometryEffect(id: "line", in: line) } }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle(sound: nil)).accessibilityAddTraits(p == current ? .isSelected : []).accessibilityIdentifier("tab-\(p.rawValue)")
                }
            }
        }
        .frame(height: 36).background(Ink.panel)
    }

    private var arrange: some View {
        GeometryReader { g in
            ZStack {
                Notched(cut: 9).fill(Ink.desk.opacity(0.62)); Notched(cut: 9).strokeBorder(Ink.markText, style: StrokeStyle(lineWidth: 1.5, dash: [7, 5]))
                if let over { landing(over, g.size) }
                VStack(spacing: 8) {
                    ForEach(panels) { p in
                        HStack(spacing: 6) {
                            IconView(Icon(p), size: 18); Text(p.title).font(Face.label)
                            if p != .preview && p != .timeline {
                                Button { if let d = root.removing(p) { animate(Motion.stage) { change(d) } } } label: { IconView(.close, size: 14).frame(width: 28, height: 28).contentShape(Rectangle()) }.accessibilityLabel("Hide \(p.title)")
                            }
                        }
                        .foregroundStyle(Ink.text).padding(.leading, 12).padding(.trailing, 6).frame(height: 38).background(Ink.raised, in: Notched(cut: 6)).draggable("panel:" + p.rawValue)
                    }
                }
            }
            .dropDestination(for: String.self) { items, at in
                over = nil
                guard let s = items.first, s.hasPrefix("panel:"), let p = Panel(rawValue: String(s.dropFirst(6))) else { return false }
                animate(Motion.stage) { change(root.moving(p, to: panels.first { $0 != p } ?? panels[0], edge(at, g.size))) }
                Sounds.shared.play(.addLayer); return true
            } isTargeted: { on in if !on { over = nil } else if over == nil { over = .centre } }
            .onChange(of: pointer.at) { _, p in if over != nil, let p { let f = g.frame(in: .global); over = edge(CGPoint(x: p.x - f.minX, y: p.y - f.minY), g.size) } }
        }
    }
    private func edge(_ p: CGPoint, _ s: CGSize) -> Dock.Edge {
        let x = p.x / max(1, s.width), y = p.y / max(1, s.height), d = [(x, Dock.Edge.left), (1 - x, .right), (y, .top), (1 - y, .bottom)].min { $0.0 < $1.0 }!
        return d.0 < 0.27 ? d.1 : .centre
    }
    private func landing(_ e: Dock.Edge, _ s: CGSize) -> some View {
        let w = e == .left || e == .right ? s.width * 0.4 : s.width, h = e == .top || e == .bottom ? s.height * 0.4 : s.height
        return Rectangle().fill(Ink.mark.opacity(0.35)).frame(width: w, height: h).position(x: e == .right ? s.width - w / 2 : w / 2, y: e == .bottom ? s.height - h / 2 : h / 2).moves(Motion.quick, e)
    }
}

extension Notification.Name { static let showPanel = Notification.Name("showPanel") }
@MainActor func showPanel(_ p: Panel) { NotificationCenter.default.post(name: .showPanel, object: p) }

struct PanelView: View {
    var panel: Panel
    var body: some View {
        switch panel {
        case .preview: PreviewPanel()
        case .timeline: TimelinePanel()
        case .tools: ToolsPanel()
        case .properties: PropertiesPanel()
        case .effects: EffectsPanel()
        case .media: MediaPanel()
        case .graph: CurvesPanel()
        case .nodes: NodesPanel()
        case .character: CharacterPanel()
        case .layers: LayersPanel()
        case .audio: SoundPanel()
        case .assistant: AssistantPanel()
        case .history: HistoryPanel()
        }
    }
}
