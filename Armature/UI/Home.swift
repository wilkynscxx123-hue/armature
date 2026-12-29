import SwiftUI

struct Root: View {
    @StateObject private var settings: Settings
    @StateObject private var library: Library
    @StateObject private var pointer = Pointer()
    @State private var open: Project?
    @State private var started: Bool
    @State private var problem: String?
    @Namespace private var space

    /// Made once, although SwiftUI may build this view several times. Tests begin with an empty app, or with what the last test left.
    private static let shared: Library = {
        let args = ProcessInfo.processInfo.arguments
        #if DEBUG
        if args.contains("-fresh") {
            UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
            let d = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
        }
        #endif
        // Exports, shared captions and copies of picked videos must not pile up where nobody sees them.
        let left = FileManager.default.temporaryDirectory
        for f in (try? FileManager.default.contentsOfDirectory(at: left, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: f) }
        let l = Library()
        if args.contains("-sample"), let p = try? Sample.make(in: l) { try? l.create(p) }
        return l
    }()
    init() {
        let l = Self.shared
        _settings = StateObject(wrappedValue: Settings()); _library = StateObject(wrappedValue: l)
        _started = State(initialValue: ProcessInfo.processInfo.arguments.contains("-noopening"))
    }

    var body: some View {
        ZStack {
            if let p = open {
                EditorScreen(project: p, library: library) { library.waitForSaves(); library.reload(); Sounds.shared.play(.menuClose); animate(Motion.stage) { open = nil } }
                    .id(p.id).transition(.asymmetric(insertion: .modifier(active: Gate(open: 0), identity: Gate(open: 1)), removal: .scale(scale: 0.95).combined(with: .opacity))).zIndex(2)
            } else if started {
                Home(library: library, pointer: pointer, space: space, open: show).transition(.opacity)
            } else { Opening(space: space, done: { animate(Motion.stage) { started = true } }, pointer: pointer).transition(.opacity) }
        }
        .tracksPointer(pointer).environmentObject(settings).environmentObject(library)
        .preferredColorScheme(settings.theme.scheme).tint(Ink.markText)
        .onOpenURL { u in started = true; library.waitForSaves(); library.bring(u, show) }
        .alert("Something went wrong", isPresented: Binding(get: { (problem ?? library.problem) != nil }, set: { if !$0 { problem = nil; library.problem = nil } })) { Button("OK") {} } message: { Text(problem ?? library.problem ?? "") }
    }

    private func show(_ id: UUID) {
        do { let p = try library.load(id); library.tidy(id); Sounds.shared.play(.workspace); animate(Motion.stage) { open = p } } catch { problem = "This project could not be opened. \(error.localizedDescription)" }
    }
}

/// Two shutters that part from the middle, as a projector gate does.
private struct Gate: ViewModifier, Animatable {
    var open: Double
    var animatableData: Double { get { open } set { open = newValue } }
    func body(content: Content) -> some View {
        // Drawn over the editor. A mask around it left text undrawn after the first opening.
        content.scaleEffect(0.94 + 0.06 * open).overlay {
            GeometryReader { g in
                let h = max(0, g.size.height * (1 - open) / 2)
                VStack(spacing: 0) { Ink.desk.frame(height: h); Spacer(minLength: 0); Ink.desk.frame(height: h) }
            }.ignoresSafeArea().allowsHitTesting(false)
        }
    }
}

struct Home: View {
    @ObservedObject var library: Library
    @ObservedObject var pointer: Pointer
    var space: Namespace.ID
    var open: (UUID) -> Void
    @EnvironmentObject var settings: Settings
    @State private var making = false
    @State private var showSettings = false
    @State private var search = ""
    @State private var naming: Library.Entry?
    @State private var name = ""
    @State private var removing: Library.Entry?
    @State private var bringing = false
    @State private var share: URL?
    @State private var shown = false

    private var entries: [Library.Entry] { search.isEmpty ? library.entries : library.entries.filter { $0.name.localizedCaseInsensitiveContains(search) } }
    var body: some View {
        GeometryReader { g in
            let wide = g.size.width > 700
            ZStack(alignment: .topLeading) {
                GravityWell(pointer: pointer)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 10) {
                            Logo().foregroundStyle(Ink.text).frame(width: 34, height: 34).matchedGeometryEffect(id: "logo", in: space)
                            Text("Armature").font(.system(size: 17, weight: .semibold).width(.expanded)).foregroundStyle(Ink.text).glint(0.7, every: 9)
                            Spacer(); if let w = library.working { Text(w).font(Face.small).foregroundStyle(Ink.soft).glint(0.9, every: 0.4) }; IconButton(.folder, "Open a project file") { bringing = true }; ThemeButton(); IconButton(.settings, "Settings") { showSettings = true }.accessibilityIdentifier("settings")
                        }.padding(.top, 6)
                        if library.entries.isEmpty { first(g.size) } else {
                            HStack(spacing: 10) { DissolveField(prompt: "Search projects", text: $search); Button("New project") { making = true }.buttonStyle(FilledStyle()).fixedSize().accessibilityIdentifier("new-project") }.padding(.top, wide ? 90 : 60)
                            if entries.isEmpty { Text("No project has “\(search)” in its name.").font(Face.body).foregroundStyle(Ink.soft).padding(.top, 20) }
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: wide ? 210 : 150), spacing: 14)], spacing: 18) { ForEach(Array(entries.enumerated()), id: \.element.id) { i, e in card(e, i) } }
                        }
                    }.padding(.horizontal, wide ? 34 : 18).padding(.bottom, 40)
                }.scrollBounceBehavior(.basedOnSize)
            }
            .lamp(pointer)
        }
        .onAppear { withAnimation(UIAccessibility.isReduceMotionEnabled ? Motion.calm : .spring(response: 0.6, dampingFraction: 0.8)) { shown = true } }
        .sheet(isPresented: $making) { NewProjectSheet(library: library) { id in making = false; open(id) }.environmentObject(settings).preferredColorScheme(settings.theme.scheme).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $showSettings) { SettingsSheet().environmentObject(settings).preferredColorScheme(settings.theme.scheme) }
        .sheet(item: Binding(get: { share.map(Shared.init) }, set: { share = $0?.url })) { ShareSheet(items: [$0.url]) }
        .fileImporter(isPresented: $bringing, allowedContentTypes: [.armature, .data]) { r in if case .success(let u) = r { library.bring(u, open) } }
        .alert("Rename project", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) { TextField("Name", text: $name); Button("Rename") { if let n = naming, !name.isEmpty { library.rename(n.id, name) } }; Button("Cancel", role: .cancel) {} }
        .confirmationDialog("Delete “\(removing?.name ?? "")”? Its media goes too, and this cannot be undone.", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) { Button("Delete project", role: .destructive) { if let r = removing { animate(Motion.panel) { library.delete(r.id) }; Sounds.shared.play(.menuClose) } } }
    }

    private func pack(_ id: UUID) {
        guard library.working == nil else { return }
        library.working = "Packing"
        Task {
            let l = library, r = await Task.detached { Result { try l.pack(id) } }.value
            l.working = nil
            switch r { case .success(let u): share = u; case .failure(let e): l.problem = "The project could not be packed. \(e.localizedDescription)" }
        }
    }

    private func first(_ s: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Build a move,\njoint by joint.").font(.system(size: s.width > 700 ? 46 : 34, weight: .semibold).width(.expanded)).foregroundStyle(Ink.text).lineSpacing(2)
            Text("Cut clips, animate layers, and give a flat picture a skeleton.").font(.system(size: 16)).foregroundStyle(Ink.soft)
            HStack { Button("New project") { making = true }.buttonStyle(FilledStyle()).accessibilityIdentifier("new-project"); Button("Open the sample") { do { let p = try Sample.make(in: library); try library.create(p); open(p.id) } catch { library.problem = error.localizedDescription } }.buttonStyle(FilledStyle(strong: false)).accessibilityIdentifier("sample") }
        }.frame(maxWidth: 520, alignment: .leading).padding(.top, max(120, s.height * 0.46)).opacity(shown ? 1 : 0).offset(y: shown ? 0 : 18)
    }

    private func card(_ e: Library.Entry, _ i: Int) -> some View {
        Button { open(e.id) } label: {
            VStack(alignment: .leading, spacing: 7) {
                Poster(library: library, id: e.id, stamp: e.modified).aspectRatio(max(0.7, min(1.6, e.size.width / e.size.height)), contentMode: .fit).clipShape(Notched(cut: 12)).overlay(Notched(cut: 12).strokeBorder(Ink.line))
                Text(e.name).font(Face.heading).foregroundStyle(Ink.text).lineLimit(1)
                HStack { Text(clock(e.duration, fps: 30).prefix(5)).font(Face.clock(13)); Text(e.modified.formatted(.relative(presentation: .named))).font(Face.small) }.foregroundStyle(Ink.soft)
            }
        }
        .buttonStyle(PressStyle(sound: nil)).opacity(shown ? 1 : 0).offset(y: shown ? 0 : 26).animation(UIAccessibility.isReduceMotionEnabled ? Motion.calm : Motion.panel.delay(Double(min(i, 10)) * 0.04), value: shown)
        .contextMenu { Button("Rename") { naming = e; name = e.name }; Button("Duplicate") { library.duplicate(e.id) }; Button("Share with its media") { pack(e.id) }; Button("Delete", role: .destructive) { removing = e } }
        .accessibilityLabel("Project \(e.name)").accessibilityIdentifier("project-\(e.name)")
    }
}

private struct Poster: View {
    var library: Library, id: UUID, stamp: Date
    @State private var image: UIImage?
    var body: some View { ZStack { Rectangle().fill(Ink.well); if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fill) } else { Logo().foregroundStyle(Ink.line).frame(width: 44) } }.task(id: stamp) {
        let l = library, id = self.id
        image = await Task.detached {
            let path = l.poster(id).path
            // Projects from templates and files have no cover yet.
            if !FileManager.default.fileExists(atPath: path), let p = try? l.load(id) { l.drawPoster(p) }
            return UIImage(contentsOfFile: path)
        }.value
    } }
}

private struct NewProjectSheet: View {
    @ObservedObject var library: Library
    var made: (UUID) -> Void
    @State private var name = ""
    @State private var shape = "9:16"
    @State private var fps = 30.0
    @State private var short = 1080.0
    @State private var template: Template?
    private var size: CGSize { let p = shape.split(separator: ":").compactMap { Double($0) }, k = short / min(p[0], p[1]); return CGSize(width: (p[0] * k / 2).rounded() * 2, height: (p[1] * k / 2).rounded() * 2) }
    private static let shapes: [(String, String)] = [("9:16", "Reels, Shorts"), ("1:1", "Square"), ("4:5", "Portrait post"), ("16:9", "Widescreen"), ("4:3", "Classic"), ("21:9", "Cinema")]
    var body: some View {
        Sheet(title: "New project") {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Name", text: $name, prompt: Text("Untitled").foregroundStyle(Ink.faint)).font(.system(size: 18, weight: .semibold)).foregroundStyle(Ink.text).padding(13).background(Ink.well, in: Notched()).accessibilityIdentifier("project-name")
                    ScrollView(.horizontal, showsIndicators: false) { HStack(alignment: .bottom, spacing: 10) { ForEach(Self.shapes, id: \.0) { r, use in
                        let p = r.split(separator: ":").compactMap { Double($0) }, k = 62 / max(p[0], p[1])
                        Button { animate(Motion.quick) { shape = r } } label: { VStack(spacing: 6) { Notched(cut: 5).fill(shape == r ? Ink.mark : Ink.raised).overlay(Notched(cut: 5).strokeBorder(Ink.line)).frame(width: p[0] * k, height: p[1] * k).frame(height: 64, alignment: .bottom); Text(r).font(Face.heading).foregroundStyle(Ink.text); Text(use).font(Face.small).foregroundStyle(Ink.faint) }.frame(minWidth: 76) }.buttonStyle(PressStyle()).accessibilityLabel("\(r), \(use)").accessibilityAddTraits(shape == r ? .isSelected : []).accessibilityIdentifier("shape-\(r)")
                    } } }
                    TemplateRow(width: size.width, height: size.height, picked: $template)
                    if template != nil { Text("Swap the coloured layers for your own: select one, open Media and choose “Put in”.").font(Face.small).foregroundStyle(Ink.soft) }
                    Choice(items: [(720.0, "720p"), (1080, "1080p"), (1440, "1440p"), (2160, "4K")], value: short) { short = $0 }
                    Choice(items: [24.0, 25, 30, 50, 60].map { ($0, "\(Int($0)) fps") }, value: fps) { fps = $0 }
                }.padding(18)
            }
            .safeAreaInset(edge: .bottom) {
                Button("Create project") {
                    let n = name.trimmingCharacters(in: .whitespaces), title = n.isEmpty ? template?.title ?? "Untitled" : n
                    let x = template?.build(name: title, width: size.width, height: size.height, fps: fps) ?? Project(name: title, width: size.width, height: size.height, fps: fps)
                    do { try library.create(x); made(x.id) } catch { library.problem = "The project could not be created. \(error.localizedDescription)" }
                }.buttonStyle(FilledStyle()).accessibilityIdentifier("create").frame(maxWidth: .infinity).padding(12).background(Ink.panel)
            }
        }
    }
}

/// A small project made of drawn pictures, so every tool can be tried without importing anything.
enum Sample {
    @MainActor static func make(in library: Library) throws -> Project {
        var p = Project(name: "Sample scene"); let folder = library.media(p.id)
        let sky = try Library.writePNG(scenery(), to: folder), doll = try Library.writePNG(figure(), to: folder)
        let a = MediaRef(name: "Hills", file: sky, kind: .image, width: 1080, height: 1920), b = MediaRef(name: "Figure", file: doll, kind: .image, width: 800, height: 1280)
        p.media = [a, b]
        var back = Layer(name: "Hills", content: .media(a.id), duration: 6), man = Layer(name: "Figure", content: .media(b.id), duration: 6), title = Layer(name: "Joint by joint", content: .text({ var t = TextSpec(); t.text = "Joint by joint"; t.size = 118; t.font = "AvenirNext-Heavy"; t.move = .rise; t.unit = .word; t.stagger = 0.16; return t }()), start: 0.4, duration: 5.6)
        back.transform.scaleX = Animated(1, keys: [.init(time: 0, value: 1), .init(time: 6, value: 1.14)]); back.transform.scaleY = back.transform.scaleX
        man.transform.y = Animated(180); man.transform.scaleX = Animated(0.95); man.transform.scaleY = Animated(0.95); man.color = 1; title.transform.y = Animated(-640); title.color = 2
        p.edit(p.root) { $0.layers = [title, man, back] }
        return p
    }
    private static func draw(_ w: Int, _ h: Int, _ f: (CGContext) -> Void) -> CGImage { let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: GPU.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!; c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1); f(c); return c.makeImage()! }
    private static func rgb(_ v: UInt32) -> CGColor { CGColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
    private static func scenery() -> CGImage {
        draw(1080, 1920) { c in
            c.drawLinearGradient(CGGradient(colorsSpace: GPU.sRGB, colors: [rgb(0x274B57), rgb(0xD98B52), rgb(0xF3C987)] as CFArray, locations: [0, 0.6, 1])!, start: .zero, end: CGPoint(x: 0, y: 1300), options: .drawsAfterEndLocation)
            c.setFillColor(rgb(0xFBE7C0)); c.fillEllipse(in: CGRect(x: 690, y: 760, width: 210, height: 210))
            for (y, h, k, s, col) in [(1180.0, 90.0, 0.0052, 0.0, UInt32(0x8A6A5C)), (1330, 70, 0.0071, 2, 0x5B5250), (1530, 60, 0.0048, 4, 0x33393A)] { c.beginPath(); c.move(to: CGPoint(x: 0, y: 1920)); for x in stride(from: 0.0, through: 1080, by: 8) { c.addLine(to: CGPoint(x: x, y: y - sin(x * k + s) * h - sin(x * k * 2.6 + s) * h * 0.35)) }; c.addLine(to: CGPoint(x: 1080, y: 1920)); c.setFillColor(rgb(col)); c.fillPath() }
        }
    }
    /// Drawn with arms away from the body, which is also how a picture should look for a clean separation.
    static func figure() -> CGImage {
        draw(800, 1280) { c in
            c.scaleBy(x: 2, y: 2); c.setLineCap(.round); c.setLineJoin(.round)
            func limb(_ p: [(Double, Double)], _ w: Double, _ col: UInt32) { c.setStrokeColor(rgb(col)); c.setLineWidth(w); c.addLines(between: p.map { CGPoint(x: $0.0, y: $0.1) }); c.strokePath() }
            func blob(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ col: UInt32) { c.setFillColor(rgb(col)); c.fillEllipse(in: CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)) }
            limb([(226, 350), (236, 460), (242, 570)], 38, 0x35506B); limb([(174, 350), (164, 460), (158, 570)], 38, 0x2D465F)
            limb([(242, 588), (262, 592)], 22, 0xE9E3D6); limb([(158, 588), (138, 592)], 22, 0xE9E3D6)
            limb([(252, 184), (305, 262), (345, 342)], 27, 0xC4472F); limb([(148, 184), (95, 262), (55, 342)], 27, 0xB23E28)
            blob(352, 356, 29, 32, 0xE4B08C); blob(48, 356, 29, 32, 0xE4B08C)
            c.setFillColor(rgb(0xD5533A)); c.addPath(CGPath(roundedRect: CGRect(x: 146, y: 166, width: 108, height: 196), cornerWidth: 28, cornerHeight: 28, transform: nil)); c.fillPath()
            limb([(200, 170), (200, 130)], 26, 0xD69F7B); blob(200, 82, 118, 116, 0x2C211D); blob(200, 100, 84, 92, 0xE4B08C)
            limb([(178, 86), (190, 84)], 4, 0x2C211D); limb([(210, 84), (222, 86)], 4, 0x2C211D); blob(184, 98, 8, 11, 0x1D1A19); blob(216, 98, 8, 11, 0x1D1A19); limb([(190, 124), (200, 128), (210, 124)], 4, 0x9A3F33)
        }
    }
}
