import Photos
import SwiftUI
import UniformTypeIdentifiers

/// The frame every sheet shares.
struct Sheet<Inner: View>: View {
    var title: String
    @ViewBuilder var content: () -> Inner
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text(title).font(Face.title).foregroundStyle(Ink.text); Spacer(); IconButton(.close, "Close") { dismiss() }.accessibilityIdentifier("close-sheet") }.padding(.leading, 18).padding(.trailing, 8).padding(.top, 12)
            content()
        }.background(Ink.panel.ignoresSafeArea())
    }
}

// MARK: Text

struct TextSheet: View {
    @EnvironmentObject var store: EditorStore
    @State private var text = ""
    @FocusState private var focused: Bool
    static let fonts = ["HelveticaNeue-Bold", "HelveticaNeue", "HelveticaNeue-CondensedBlack", "AvenirNext-Heavy", "AvenirNext-Regular", "Futura-Bold", "Futura-CondensedExtraBold", "DINCondensed-Bold", "Georgia-Bold", "Georgia-Italic", "Didot-Bold", "TimesNewRomanPS-BoldMT", "AmericanTypewriter-Bold", "Menlo-Bold", "Courier-Bold", "Copperplate-Bold", "MarkerFelt-Wide", "Noteworthy-Bold", "ChalkboardSE-Bold", "SnellRoundhand-Black", "Chalkduster", "Papyrus", "Rockwell-Bold", "GillSans-Bold", "Optima-Bold", "Baskerville-Bold", "BradleyHandITCTT-Bold", "Zapfino"]
    var body: some View {
        Sheet(title: "Text") {
            if let l = store.selected, case .text(let s) = l.content {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Your text", text: $text, axis: .vertical).font(.system(size: 20, weight: .semibold)).foregroundStyle(Ink.text).lineLimit(1...6).focused($focused).padding(14).background(Ink.well, in: Notched()).accessibilityIdentifier("text-field")
                            .onChange(of: text) { _, t in store.liveLayer(l.id, "Edit text") { if case .text(var s) = $0.content { s.text = t; $0.content = .text(s) }; $0.name = t.isEmpty ? "Text" : String(t.prefix(30)).replacingOccurrences(of: "\n", with: " ") } }
                        Text("Typeface").font(Face.heading).foregroundStyle(Ink.text)
                        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { ForEach(Self.fonts.filter { UIFont(name: $0, size: 12) != nil }, id: \.self) { f in
                            Button { set(l) { $0.font = f } } label: { Text("Ag").font(.custom(f, size: 24)).foregroundStyle(s.font == f ? Ink.onMark : Ink.text).frame(width: 62, height: 52).background(s.font == f ? Ink.mark : Ink.raised, in: Notched(cut: 6)) }.buttonStyle(PressStyle()).accessibilityLabel(f)
                        } } }
                        Choice(items: TextSpec.Align.allCases.map { ($0, $0.rawValue.capitalizedFirst) }, value: s.align) { v in set(l) { $0.align = v } }
                        Text("How it appears").font(Face.heading).foregroundStyle(Ink.text)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], spacing: 6) { ForEach(TextSpec.Move.allCases, id: \.self) { m in
                            Button { set(l) { $0.move = m; $0.progress = nil } } label: { VStack(spacing: 4) { TextMovePreview(move: m).frame(height: 40); Text(m == .none ? "Still" : m == .blurIn ? "Blur in" : m.rawValue.capitalizedFirst).font(Face.small) }.foregroundStyle(s.move == m ? Ink.onMark : Ink.text).frame(maxWidth: .infinity).padding(.vertical, 6).background(s.move == m ? Ink.mark : Ink.raised, in: Notched(cut: 6)) }.buttonStyle(PressStyle()).accessibilityIdentifier("textmove-\(m.rawValue)")
                        } }
                        if s.move != .none {
                            Choice(items: TextSpec.Unit.allCases.map { ($0, "By \($0.rawValue)") }, value: s.unit) { v in set(l) { $0.unit = v } }
                            ValueRow(title: "Each takes", value: s.moveDuration, range: 0.02...2, initial: 0.5, unit: " s", digits: 2) { v in live(l) { $0.moveDuration = v } } done: { store.finishGesture() }
                            ValueRow(title: "Gap", value: s.stagger, range: 0...0.5, initial: 0.04, unit: " s", digits: 2) { v in live(l) { $0.stagger = v } } done: { store.finishGesture() }
                        }
                    }.padding(18)
                }.onAppear { text = s.text; if s.text == "Text" { focused = true; text = "" } }
            } else { Hint(icon: .text, title: "No text selected", text: "Select a text layer to edit it.") }
        }.onDisappear { if text.isEmpty, let l = store.selected, case .text(let s) = l.content, s.text.isEmpty { live(l) { $0.text = "Text" } }; store.finishGesture() }
    }
    private func set(_ l: Layer, _ f: @escaping (inout TextSpec) -> Void) { store.editLayer(l.id, "Style text") { if case .text(var s) = $0.content { f(&s); $0.content = .text(s) } } }
    private func live(_ l: Layer, _ f: @escaping (inout TextSpec) -> Void) { store.liveLayer(l.id, "Style text") { if case .text(var s) = $0.content { f(&s); $0.content = .text(s) } } }
}

/// The real text renderer at thumbnail size.
private struct TextMovePreview: View {
    var move: TextSpec.Move
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.displayScale) private var scale
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 15, paused: reduce || move == .none)) { line in
            if let i = picture(reduce ? 2 : line.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8)) { Image(decorative: i, scale: scale).renderingMode(.template) }
        }.accessibilityHidden(true)
    }
    private func picture(_ t: Double) -> CGImage? {
        var s = TextSpec(); s.text = "Abc"; s.size = 24; s.move = move; s.stagger = 0.12; s.moveDuration = 0.45
        return Drawing.text(s, at: t, density: scale).flatMap { GPU.cgImage($0, CGRect(x: -40 * scale, y: -18 * scale, width: 80 * scale, height: 36 * scale)) }
    }
}

// MARK: Captions

struct CaptionSheet: View {
    @EnvironmentObject var store: EditorStore
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [Captions.Line] = []
    @State private var style = Captions.Style.clean
    @State private var language = Locale.current
    @State private var languages: [Locale] = []
    @State private var listening = false
    @State private var importing = false
    @State private var share: Shared?
    var body: some View {
        Sheet(title: "Captions") {
            List {
                SwiftUI.Section {
                    if languages.isEmpty { Text("This device has no offline speech recognition. You can still import an SRT or VTT file.").font(Face.label).foregroundStyle(Ink.soft) }
                    else { Picker("Spoken language", selection: $language) { ForEach(languages, id: \.identifier) { Text(Captions.name($0)).tag($0) } }.font(Face.body) }
                    HStack {
                        if !languages.isEmpty { Button(listening ? "Listening" : "Listen to the clip") { listen() }.buttonStyle(FilledStyle()).disabled(listening) }
                        Button("Import SRT") { importing = true }.buttonStyle(FilledStyle(strong: false))
                        if !lines.isEmpty { Button("Share SRT") { export() }.buttonStyle(FilledStyle(strong: false)) }
                    }
                    if listening { HStack { ProgressView(); Text("Speech is recognised on this device. Nothing is uploaded.").font(Face.small).foregroundStyle(Ink.faint) } }
                    Choice(items: Captions.Style.allCases.map { ($0, $0.title) }, value: style) { style = $0 }
                }.listRowBackground(Ink.panel)
                if !lines.isEmpty {
                    SwiftUI.Section("Check the words before you add them") {
                        ForEach($lines) { $l in HStack(alignment: .firstTextBaseline) { Text(clock(l.start, fps: store.project.fps)).font(Face.clock(13)).foregroundStyle(Ink.faint); TextField("Caption", text: $l.text, axis: .vertical).font(Face.body).foregroundStyle(Ink.text) } }.onDelete { lines.remove(atOffsets: $0) }
                    }.listRowBackground(Ink.panel)
                }
            }.scrollContentBackground(.hidden).listStyle(.plain)
            if !lines.isEmpty { Button("Add \(lines.count) captions") { add() }.buttonStyle(FilledStyle()).padding(12) }
        }
        .task { languages = await Task.detached { Captions.languages }.value; language = languages.first { $0.identifier == Locale.current.identifier } ?? languages.first { $0.language.languageCode == Locale.current.language.languageCode } ?? languages.first ?? .current }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .data]) { r in
            do { let u = try r.get(), ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }; lines = try Captions.parse(String(contentsOf: u, encoding: .utf8)) } catch { store.fail(error.localizedDescription) }
        }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
        .overlay(alignment: .top) { if let p = store.problem { Notice(text: p.text) { store.problem = nil }.id(p.id) } }
    }
    private func listen() {
        let pick = store.selected.flatMap { l in l.mediaID.flatMap { store.project.mediaRef($0) }?.hasAudio == true ? l : nil } ?? store.layers.first { $0.mediaID.flatMap { store.project.mediaRef($0) }?.hasAudio == true }
        guard let l = pick else { return store.fail("Add a clip with speech first.") }
        listening = true
        Task { if let r = await AITools.listen(l, store, language: language) { withAnimation(Motion.panel) { lines = r }; Sounds.shared.play(.success) }; listening = false }
    }
    private func add() { let made = Captions.layers(lines.filter { !$0.text.isEmpty }, style: style, comp: store.comp); store.edit("Add captions", sound: .success) { $0.layers.insert(contentsOf: made, at: 0) }; dismiss() }
    private func export() { let u = FileManager.default.temporaryDirectory.appendingPathComponent("\(store.project.name.replacingOccurrences(of: "/", with: "-")).srt"); do { try Captions.srt(lines).write(to: u, atomically: true, encoding: .utf8); share = Shared(url: u) } catch { store.fail(error.localizedDescription) } }
}

// MARK: Workspaces

/// A drawing of an arrangement, made from the arrangement itself.
struct DockSketch: View {
    var dock: Dock
    var body: some View {
        GeometryReader { g in
            switch dock {
            case .tabs(_, let shown): ZStack { Notched(cut: 3).fill(shown == .preview ? Ink.text.opacity(0.8) : shown == .timeline ? Ink.mark.opacity(0.85) : Ink.pressed); if min(g.size.width, g.size.height) > 13 { IconView(Icon(shown), size: min(16, min(g.size.width, g.size.height) * 0.6)).foregroundStyle(shown == .preview ? Ink.panel : shown == .timeline ? Ink.onMark : Ink.soft) } }
            case .split(let v, let s, let a, let b):
                if v { VStack(spacing: 2) { DockSketch(dock: a).frame(height: max(1, (g.size.height - 2) * s)); DockSketch(dock: b) } } else { HStack(spacing: 2) { DockSketch(dock: a).frame(width: max(1, (g.size.width - 2) * s)); DockSketch(dock: b) } }
            }
        }
    }
}

struct WorkspaceSheet: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var ui: EditorUI
    @Environment(\.dismiss) private var dismiss
    @State private var naming: Workspace?
    @State private var name = ""
    @State private var editingTools = false
    var body: some View {
        Sheet(title: "Editor layout") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("A layout only arranges the editor. Your project stays exactly as it is.").font(Face.label).foregroundStyle(Ink.soft)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) { ForEach(settings.workspaces) { w in card(w) } }
                    HStack {
                        Button("Move panels") { ui.arranging = true; dismiss() }.buttonStyle(FilledStyle()).accessibilityIdentifier("arrange")
                        Button("Save a copy") { naming = settings.current.copy(named: ""); name = "My layout" }.buttonStyle(FilledStyle(strong: false)).accessibilityIdentifier("copy-layout")
                    }
                    Text("Panels in this layout").font(Face.heading).foregroundStyle(Ink.text)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 6)], spacing: 6) { ForEach(Panel.allCases) { p in
                        let on = dock.panels.contains(p), fixed = p == .preview || p == .timeline
                        Button { animate(Motion.panel) { change { on ? ($0.removing(p) ?? $0) : $0.adding(p) } } } label: { HStack(spacing: 6) { IconView(Icon(p), size: 16); Text(p.title).font(Face.label); Spacer(); IconView(on ? .eye : .eyeOff, size: 15) }.foregroundStyle(on ? Ink.text : Ink.faint).padding(.horizontal, 10).frame(minHeight: 44).background(on ? Ink.raised : .clear, in: Notched(cut: 5)).overlay(Notched(cut: 5).strokeBorder(Ink.line)) }
                            .buttonStyle(PressStyle()).disabled(fixed).accessibilityAddTraits(on ? .isSelected : []).accessibilityIdentifier("panel-\(p.rawValue)")
                    } }
                    ValueRow(title: "Track height", value: settings.current.trackHeight, range: 22...90, initial: 34, digits: 0) { v in edit { $0.trackHeight = v } } done: {}
                    Button(editingTools ? "Done with buttons" : "Choose and order tool buttons") { animate(Motion.panel) { editingTools.toggle() } }.buttonStyle(ChipStyle())
                    if editingTools { tools }
                    Section(title: "Keyboard letters", startOpen: false) {
                        Text("Pressed together with Command on a hardware keyboard.").font(Face.small).foregroundStyle(Ink.faint)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 6)], spacing: 6) { ForEach(Shortcut.allCases) { s in
                            HStack { Text(s.title).font(Face.label).foregroundStyle(Ink.text); Spacer()
                                TextField("", text: Binding(get: { settings.key(s).uppercased() }, set: { settings.setKey($0, for: s) })).font(Face.number).multilineTextAlignment(.center).textInputAutocapitalization(.characters).autocorrectionDisabled().foregroundStyle(Ink.text).frame(width: 40, height: 34).background(Ink.well, in: Notched(cut: 4)).accessibilityLabel("Letter for \(s.title)")
                            }.padding(.leading, 10).frame(minHeight: 44)
                        } }
                        Button("Standard letters") { settings.keys = [:] }.buttonStyle(ChipStyle())
                    }
                    if !Workspace.isPreset(settings.current.id) {
                        HStack {
                            Button("Rename") { naming = settings.current; name = settings.current.name }.buttonStyle(ChipStyle())
                            Button("Reset") { reset() }.buttonStyle(ChipStyle())
                            Button("Delete layout") { let id = settings.current.id; settings.workspace = Workspace.standard.id; settings.customWorkspaces.removeAll { $0.id == id }; Sounds.shared.play(.menuClose) }.buttonStyle(ChipStyle())
                        }
                    }
                }.padding(18)
            }
        }
        .alert("Name this layout", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Save") { if var w = naming, !name.isEmpty { w.name = name; if let i = settings.customWorkspaces.firstIndex(where: { $0.id == w.id }) { settings.customWorkspaces[i] = w } else { settings.customWorkspaces.append(w); settings.workspace = w.id }; Sounds.shared.play(.save) } }
            Button("Cancel", role: .cancel) {}
        }
    }
    private var dock: Dock { ui.isWide ? settings.current.wide : settings.current.narrow }
    private func card(_ w: Workspace) -> some View {
        let on = w.id == settings.workspace
        return Button { animate(Motion.stage) { settings.workspace = w.id }; Sounds.shared.play(.workspace) } label: {
            VStack(alignment: .leading, spacing: 7) {
                DockSketch(dock: ui.isWide ? w.wide : w.narrow).aspectRatio(ui.isWide ? 1.4 : 0.8, contentMode: .fit).frame(maxWidth: .infinity)
                Text(w.name).font(Face.heading).foregroundStyle(Ink.text); Text(w.note).font(Face.small).foregroundStyle(Ink.soft).multilineTextAlignment(.leading).lineLimit(3, reservesSpace: true)
            }.padding(10).background(Ink.well, in: Notched()).overlay(Notched().strokeBorder(on ? Ink.markText : Ink.line, lineWidth: on ? 2.5 : 1))
        }.buttonStyle(PressStyle(sound: nil)).accessibilityAddTraits(on ? .isSelected : []).accessibilityLabel("\(w.name). \(w.note)").accessibilityIdentifier("layout-\(w.name)")
    }
    private var tools: some View {
        List {
            ForEach(settings.current.tools) { t in HStack { IconView(Icon(t), size: 18); Text(t.title).font(Face.label) }.foregroundStyle(Ink.text) }
                .onMove { a, b in edit { $0.tools.move(fromOffsets: a, toOffset: b) } }.onDelete { i in edit { $0.tools.remove(atOffsets: i) } }.listRowBackground(Ink.panel)
            ForEach(Tool.allCases.filter { !settings.current.tools.contains($0) }) { t in Button { edit { $0.tools.append(t) } } label: { HStack { IconView(Icon(t), size: 18); Text(t.title).font(Face.label); Spacer(); IconView(.plus, size: 15) }.foregroundStyle(Ink.faint) }.listRowBackground(Ink.panel).accessibilityLabel("Add \(t.title)") }
        }.environment(\.editMode, .constant(.active)).listStyle(.plain).scrollContentBackground(.hidden).frame(height: 320)
    }
    /// Presets are never changed: the first edit makes a copy.
    private func edit(_ f: (inout Workspace) -> Void) {
        var w = settings.current
        if Workspace.isPreset(w.id) { w = w.copy(named: "My \(w.name)"); f(&w); settings.customWorkspaces.append(w); settings.workspace = w.id } else if let i = settings.customWorkspaces.firstIndex(where: { $0.id == w.id }) { f(&settings.customWorkspaces[i]) }
    }
    private func change(_ f: (Dock) -> Dock) { edit { if ui.isWide { $0.wide = f($0.wide) } else { $0.narrow = f($0.narrow) } } }
    private func reset() { let base = Workspace.presets.first { $0.style == settings.current.style } ?? .standard; animate(Motion.stage) { edit { $0.wide = base.wide; $0.narrow = base.narrow; $0.tools = base.tools; $0.trackHeight = base.trackHeight } }; Sounds.shared.play(.workspace) }
}

// MARK: Settings

struct ThemePicker: View {
    @EnvironmentObject var settings: Settings
    @Namespace private var mark
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Theme.allCases) { t in
                Button { animate(Motion.stage) { settings.theme = t } } label: {
                    VStack(spacing: 7) {
                        ZStack { swatch(t == .light ? .light : .dark); if t == .system { swatch(.light).mask { GeometryReader { g in Path { $0.addLines([CGPoint(x: g.size.width, y: 0), CGPoint(x: g.size.width, y: g.size.height), CGPoint(x: 0, y: g.size.height)]) } } } } }.frame(height: 58).clipShape(Notched(cut: 7))
                            .overlay { if settings.theme == t { Notched(cut: 7).strokeBorder(Ink.markText, lineWidth: 2.5).matchedGeometryEffect(id: "t", in: mark) } else { Notched(cut: 7).strokeBorder(Ink.line) } }
                        Text(t.title).font(Face.label).foregroundStyle(Ink.text)
                    }
                }.buttonStyle(PressStyle()).accessibilityAddTraits(settings.theme == t ? .isSelected : []).accessibilityIdentifier("theme-\(t.rawValue)")
            }
        }
    }
    private func swatch(_ s: ColorScheme) -> some View {
        ZStack { Ink.desk; VStack(alignment: .leading, spacing: 4) { Capsule().fill(Ink.text).frame(width: 34, height: 4); HStack(spacing: 3) { Rectangle().fill(Ink.tape(0)).frame(height: 9); Rectangle().fill(Ink.mark).frame(width: 14, height: 9) }; Rectangle().fill(Ink.tape(3)).frame(width: 40, height: 9) }.padding(9).background(Ink.panel).padding(8) }.environment(\.colorScheme, s)
    }
}

struct SettingsSheet: View {
    @EnvironmentObject var settings: Settings
    /// Only inside a project.
    var project: EditorStore?
    @State private var showcase = false
    @State private var cleared: String?
    var body: some View {
        Sheet(title: "Settings") {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Section(title: "Appearance") { ThemePicker().padding(.bottom, 12) }
                    Section(title: "Editing") {
                        Toggle(isOn: $settings.advanced) { VStack(alignment: .leading, spacing: 2) { Text("Advanced mode").font(Face.label).foregroundStyle(Ink.text); Text("Shows depth, anchors, parents and every tool button.").font(Face.small).foregroundStyle(Ink.faint) } }.tint(Ink.markText).frame(minHeight: 52).accessibilityIdentifier("advanced")
                    }
                    if let project { ProjectOptions(store: project) }
                    Section(title: "Interface sounds") {
                        Toggle(isOn: $settings.soundOn) { Text("Play sounds").font(Face.label).foregroundStyle(Ink.text) }.tint(Ink.markText).frame(minHeight: 44).accessibilityIdentifier("sounds")
                        if settings.soundOn {
                            ValueRow(title: "Loudness", value: settings.soundVolume, range: 0...1, initial: 0.5, unit: "%", factor: 100, digits: 0) { settings.soundVolume = $0 } done: { Sounds.shared.play(.success) }
                            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) { ForEach(UISound.allCases) { s in Button(s.title) { Sounds.shared.play(s) }.font(Face.label).foregroundStyle(Ink.text).padding(.horizontal, 10).frame(height: 32).background(Ink.raised, in: Notched(cut: 5)) } } }.padding(.bottom, 10)
                        }
                    }
                    Section(title: "About") {
                        Button("Motion showcase") { showcase = true }.buttonStyle(ChipStyle()).accessibilityIdentifier("showcase")
                        HStack { Button("Clear caches") { cleared = Caches.clear() }.buttonStyle(ChipStyle()); if let cleared { Text(cleared).font(Face.small).foregroundStyle(Ink.faint) } }
                        Text("Movement follows the Reduce Motion setting of your device.").font(Face.small).foregroundStyle(Ink.faint)
                        Text(Self.credits).font(Face.small).foregroundStyle(Ink.faint).padding(.vertical, 8).fixedSize(horizontal: false, vertical: true)
                        DisclosureGroup { Text(Self.licences).font(Face.small).foregroundStyle(Ink.faint).textSelection(.enabled) } label: { Text("Full licence texts").font(Face.label).foregroundStyle(Ink.text) }.tint(Ink.soft).padding(.bottom, 10)
                    }
                }.padding(.top, 6)
            }
        }.fullScreenCover(isPresented: $showcase) { Showcase().environmentObject(settings).preferredColorScheme(settings.theme.scheme) }
    }
    static let licences = Bundle.main.url(forResource: "Licences", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    static let credits = "Body parts: Self-Correction Human Parsing by Peike Li and others, MIT licence. Upscaling: Real-ESRGAN by Xintao Wang and others, BSD 3-Clause licence. Everything else in Armature is its own work or part of iOS."
}

private struct ProjectOptions: View {
    @ObservedObject var store: EditorStore
    var body: some View {
        let c = store.comp
        Section(title: "This project") {
            Choice(items: [("9:16", "9:16"), ("1:1", "1:1"), ("4:5", "4:5"), ("16:9", "16:9"), ("4:3", "4:3"), ("21:9", "21:9")], value: Self.ratio(c)) { r in let s = Self.size(r, min(c.width, c.height)); store.edit("Change shape", sound: .workspace) { $0.width = s.0; $0.height = s.1 } }
            Button("Reframe around the subject") { let c = store.comp, tall = c.height > c.width; Task { await AITools.reframe(store, width: tall ? 1920 : 1080, height: tall ? 1080 : 1920) } }.buttonStyle(ChipStyle())
            Choice(items: [24.0, 25, 30, 50, 60].map { ($0, "\(Int($0)) fps") }, value: store.project.fps) { v in store.perform("Frame rate") { $0.fps = v } }
            RGBARow(title: "Background", value: c.background ?? .black) { v in store.edit("Background colour") { $0.background = v } }
            Text("\(Int(c.width)) by \(Int(c.height)) pixels").font(Face.small).foregroundStyle(Ink.faint).padding(.bottom, 8)
        }
    }
    static func ratio(_ c: Composition) -> String { [("9:16", 9.0 / 16), ("1:1", 1), ("4:5", 0.8), ("16:9", 16.0 / 9), ("4:3", 4.0 / 3), ("21:9", 21.0 / 9)].min { abs($0.1 - c.width / c.height) < abs($1.1 - c.width / c.height) }!.0 }
    static func size(_ r: String, _ short: Double) -> (Double, Double) { let p = r.split(separator: ":").compactMap { Double($0) }, k = short / min(p[0], p[1]); return ((p[0] * k / 2).rounded() * 2, (p[1] * k / 2).rounded() * 2) }
}

enum Caches {
    /// Only decoded sound, which is made again when it is needed.
    static func clear() -> String {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Sound"), f = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        var n = 0; for x in f { n += (try? x.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0; try? FileManager.default.removeItem(at: x) }
        return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file) + " freed"
    }
}

// MARK: Export

struct ExportSheet: View {
    var project: Project, renderer: Renderer, mixer: Mixer
    @AppStorage("export") private var saved = Data()
    @State private var s = ExportSettings()
    @State private var progress: Double?
    @State private var running: Exporter?
    @State private var done: URL?
    @State private var problem: String?
    @State private var note: String?
    @State private var share: Shared?
    @State private var failures = 0
    @State private var begin = Date()

    var body: some View {
        Sheet(title: done == nil ? "Export" : "Exported") {
            Group { if let p = progress { working(p) } else if let done { finished(done) } else { options } }.frame(maxHeight: .infinity, alignment: .top)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
        }
        .interactiveDismissDisabled(progress != nil)
        .onAppear { s = (try? JSONDecoder().decode(ExportSettings.self, from: saved)) ?? { var x = ExportSettings(); x.fps = project.fps; return x }() }
        .sheet(item: $share) { ShareSheet(items: [$0.url]) }
    }
    private var options: some View {
        let size = Exporter.size(project, s)
        return VStack(alignment: .leading, spacing: 14) {
            Choice(items: ExportSettings.Format.allCases.map { ($0, $0.title) }, value: s.format) { f in s.format = f; if f == .gif { s.shortSide = min(s.shortSide, 720); s.fps = min(s.fps, 25) } }
            if s.format.hasPicture {
                Choice(items: (s.format == .gif ? [240.0, 360, 480, 720] : [720.0, 1080, 1440, 2160]).map { ($0, $0 == 2160 ? "4K" : "\(Int($0))p") }, value: s.shortSide) { s.shortSide = $0 }
                Choice(items: (s.format == .gif ? [10.0, 15, 25] : [24.0, 25, 30, 50, 60]).map { ($0, "\(Int($0)) fps") }, value: s.fps) { s.fps = $0 }
                if s.format == .mp4 || s.format == .hevc { ValueRow(title: "Quality", value: s.quality, range: 0.1...1, initial: 0.7, unit: "%", factor: 100, digits: 0) { s.quality = $0 } done: {} }
                if s.format == .mov || s.format == .png { Toggle(isOn: $s.transparent) { Text("Keep background see-through").font(Face.label).foregroundStyle(Ink.text) }.tint(Ink.markText) }
                Text("\(Int(size.width)) by \(Int(size.height)) pixels, \(clock(project.rootComp.duration, fps: project.fps)) long").font(Face.label).foregroundStyle(Ink.soft)
            }
            if let problem { Text(problem).font(Face.label).foregroundStyle(Ink.playhead).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("export-problem") }
            Button("Export", action: start).buttonStyle(FilledStyle()).shakes(failures).accessibilityIdentifier("start-export")
        }.padding(18)
    }
    private func working(_ p: Double) -> some View {
        let spent = Date().timeIntervalSince(begin)
        return VStack(spacing: 18) {
            FilmGate(project: project, renderer: renderer, progress: p).frame(maxHeight: 320)
            Text("\(Int(p * 100))%").font(Face.clock(46)).foregroundStyle(Ink.text).contentTransition(.numericText()).accessibilityIdentifier("export-progress")
            Text(p > 0.04 && spent > 2 ? "About \(Duration.seconds(spent / p * (1 - p)).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 1))) left" : "Starting").font(Face.label).foregroundStyle(Ink.soft)
            Text("Keep Armature open until this is finished.").font(Face.small).foregroundStyle(Ink.faint)
            Button("Stop") { running?.cancel() }.buttonStyle(FilledStyle(strong: false))
        }.padding(18).frame(maxWidth: .infinity)
    }
    private func finished(_ u: URL) -> some View {
        VStack(spacing: 16) {
            FilmGate(project: project, renderer: renderer, progress: 1).frame(maxHeight: 320)
            Text(weight(u)).font(Face.label).foregroundStyle(Ink.soft).accessibilityIdentifier("export-done")
            HStack { if s.format == .mp4 || s.format == .hevc || s.format == .mov || s.format == .gif { Button("Save to Photos") { Task { await keep(u) } }.buttonStyle(FilledStyle()) }; Button("Share or save to Files") { share = Shared(url: u) }.buttonStyle(FilledStyle(strong: false)) }
            if let note { Text(note).font(Face.label).foregroundStyle(Ink.text).multilineTextAlignment(.center) }
            Button("Export another version") { animate(Motion.panel) { done = nil; note = nil } }.buttonStyle(ChipStyle())
        }.padding(18).frame(maxWidth: .infinity)
    }
    private func weight(_ u: URL) -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.fileSizeKey])) ?? [], all = files.isEmpty ? [u] : files
        let n = all.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        return (files.isEmpty ? "" : "\(files.count) frames, ") + ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
    private func start() {
        saved = (try? JSONEncoder().encode(s)) ?? saved
        let e = Exporter(renderer: renderer, mixer: mixer), p = project, set = s, name = p.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name.isEmpty ? "Armature" : name).appendingPathExtension(set.format.fileExtension)
        begin = Date(); problem = nil; animate(Motion.stage) { progress = 0 }; running = e; UIApplication.shared.isIdleTimerDisabled = true
        Task {
            let r: Result<Void, Error> = await Task.detached(priority: .userInitiated) { Result { var last = 0.0; try e.export(p, set, to: url) { v in guard v - last > 0.004 || v >= 1 else { return }; last = v; Task { @MainActor in if progress != nil { progress = v } } } } }.value
            UIApplication.shared.isIdleTimerDisabled = false; running = nil
            animate(Motion.stage) { progress = nil; if case .success = r { done = url } }
            switch r {
            case .success: Sounds.shared.play(.exportDone); UINotificationFeedbackGenerator().notificationOccurred(.success)
            case .failure(Exporter.Failure.cancelled): break
            case .failure(let x): problem = x.localizedDescription; failures += 1; Sounds.shared.play(.error)
            }
        }
    }
    private func keep(_ u: URL) async {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { note = "Armature may not add to Photos. Turn it on in the Settings app, or use Share."; return }
        do {
            let gif = s.format == .gif
            try await PHPhotoLibrary.shared().performChanges { let r = PHAssetCreationRequest.forAsset(); r.addResource(with: gif ? .photo : .video, fileURL: u, options: nil) }
            note = "Saved to Photos"; Sounds.shared.play(.save)
        } catch { note = "Photos did not take the file. \(error.localizedDescription)" }
    }
}

/// The film being exposed: the frame that is being written, lit from the left as the work goes on.
struct FilmGate: View {
    var project: Project, renderer: Renderer, progress: Double
    var body: some View {
        let c = project.rootComp, t = min(max(0, c.duration - 1 / project.fps), c.duration * progress)
        PreviewPicture(renderer: renderer, request: .init(project: project, comp: project.root, time: t, options: .init(scale: 320 / max(c.width, c.height))))
            .overlay { GeometryReader { g in Rectangle().fill(.black.opacity(0.62)).frame(width: g.size.width * (1 - progress)).offset(x: g.size.width * progress); Rectangle().fill(Ink.mark).frame(width: 2).offset(x: g.size.width * progress - 1).opacity(progress < 1 ? 1 : 0) } }
            .aspectRatio(c.width / c.height, contentMode: .fit).clipShape(Notched(cut: 10)).moves(.linear(duration: 0.3), progress).accessibilityHidden(true)
    }
}
