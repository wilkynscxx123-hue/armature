import SwiftUI

/// Shows the app's own parts at work. Every demo runs the component the editor uses, never a recording or a copy.
struct Showcase: View {
    @EnvironmentObject var settings: Settings
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pointer = Pointer()
    @Namespace private var space
    @State private var opening = false
    @State private var adding = false
    @State private var added = "Nothing added yet"
    @State private var errors = 0
    @State private var search = "Tap the cross"
    @State private var layout = 0
    @State private var advanced = false
    @State private var landed = false
    @State private var exposure = 0.35
    @State private var move = CharacterMove.walk
    private let effects = ["glitchBlocks", "burnReveal", "godRays", "inkReveal", "rgbSplit", "lightTrails"].compactMap { EffectLibrary.byID[$0] }

    var body: some View {
        ZStack {
            Ink.desk.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    HStack { Text("Motion showcase").font(Face.title).foregroundStyle(Ink.text).glint(0.9, every: 4); Spacer(); ThemeButton(); IconButton(.close, "Close") { dismiss() }.accessibilityIdentifier("close-showcase") }
                    Text("These are the parts the editor is made of. Touch them.").font(Face.body).foregroundStyle(Ink.soft)

                    demo("Gravity well", "The hole stays put. The dust leans towards your finger or pointer.") { GravityWell(pointer: pointer).frame(height: 260).clipShape(Notched(cut: 12)) }
                    demo("Opening", "Two limbs swing on one hinge, lock, and hand the logo to the home screen.") { Button("Play the opening") { opening = true }.buttonStyle(FilledStyle()) }
                    demo("Liquid menu", added) { GooMenu(items: [(Icon.media, "Photos"), (.text, "Text"), (.shape, "Shape"), (.sound, "Sound"), (.adjustment, "Adjust")].map { i, t in GooItem(icon: i, title: t) { added = "You chose \(t)" } }, open: $adding).frame(maxWidth: .infinity).padding(.top, 150) }.zIndex(2)
                    demo("Clearing a field", "The letters break into the grains they were drawn from.") { DissolveField(prompt: "Type something", text: $search) }
                    demo("Error", "Knocked once, then it settles.") { Button("Show an error") { errors += 1; Sounds.shared.play(.error) }.buttonStyle(FilledStyle(strong: false)).shakes(errors) }
                    demo("Changing layout", "\(Workspace.presets[layout].name): \(Workspace.presets[layout].note)") {
                        VStack(alignment: .leading) {
                            DockSketch(dock: Workspace.presets[layout].wide).frame(height: 180).id(layout).transition(.asymmetric(insertion: .scale(scale: 0.92).combined(with: .opacity), removal: .opacity))
                            Button("Next layout") { Sounds.shared.play(.workspace); animate(Motion.stage) { layout = (layout + 1) % Workspace.presets.count } }.buttonStyle(ChipStyle())
                        }
                    }
                    demo("Simple and advanced", "Tools fold away and come back in order.") {
                        VStack(alignment: .leading, spacing: 8) {
                            Button(advanced ? "Make it simple" : "Show everything") { Sounds.shared.play(.workspace); advanced.toggle() }.buttonStyle(ChipStyle())
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62), spacing: 6)], spacing: 6) {
                                ForEach(Array(Tool.allCases.prefix(advanced ? 15 : 5).enumerated()), id: \.element) { i, t in IconView(Icon(t), size: 22).foregroundStyle(Ink.text).frame(maxWidth: .infinity, minHeight: 50).background(Ink.raised, in: Notched(cut: 6)).transition(.scale(scale: 0.5).combined(with: .opacity)).moves(Motion.land.delay(Double(i) * 0.02), advanced) }
                            }.moves(Motion.panel, advanced)
                        }
                    }
                    demo("A preset landing on the timeline", "The clip gives way, then the keyframes follow.") {
                        VStack(alignment: .leading, spacing: 10) {
                            ZStack(alignment: .leading) {
                                Notched(cut: 6).fill(Ink.tape(0)).frame(height: 40).scaleEffect(x: 1, y: landed ? 1 : 0.8)
                                ForEach(0..<6) { i in Rectangle().fill(Ink.mark).frame(width: 10, height: 10).rotationEffect(.degrees(45)).offset(x: 22 + Double(i) * 46, y: landed ? 0 : -46).opacity(landed ? 1 : 0).moves(Motion.land.delay(Double(i) * 0.05), landed) }
                            }.moves(Motion.land, landed).frame(height: 56)
                            Button(landed ? "Lift" : "Drop") { landed.toggle(); Sounds.shared.play(landed ? .effect : .keyframe) }.buttonStyle(ChipStyle())
                        }
                    }
                    demo("Live effect previews", "Each picture is made by the real effect on your GPU.") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 8)], spacing: 8) { ForEach(effects) { d in EffectTile(def: d, star: settings.favourites.contains(d.id), add: {}, onStar: { settings.favourites.formSymmetricDifference([d.id]) }) } }
                    }
                    demo("Character movement", "\(move.title), made of ordinary keyframes on a jointed figure.") {
                        VStack { MovePreview(move: move).frame(height: 190).id(move); ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 4) { ForEach(CharacterMove.allCases) { m in Button(m.title) { move = m }.buttonStyle(ChipStyle()) } } } }
                    }
                    demo("Interface sounds", settings.soundOn ? "All are synthesised by the app." : "Sounds are off in Settings.") {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6)], spacing: 6) { ForEach(UISound.allCases) { s in Button { Sounds.shared.play(s) } label: { Text(s.title).font(Face.label).foregroundStyle(Ink.text).frame(maxWidth: .infinity, minHeight: 44).background(Ink.raised, in: Notched(cut: 5)) }.buttonStyle(PressStyle(sound: nil)) } }
                    }
                }.padding(20).frame(maxWidth: 760).frame(maxWidth: .infinity)
            }
            // Keeps the clock and battery readable over what scrolls by.
            .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 0).background(Ink.desk, ignoresSafeAreaEdges: .top) }.lamp(pointer)
            if opening {
                Opening(space: space, done: { animate(Motion.stage) { opening = false } }, pointer: pointer).transition(.opacity)
            }
        }.tracksPointer(pointer)
    }
    private func demo<V: View>(_ title: String, _ note: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) { Text(title).font(Face.heading).foregroundStyle(Ink.text); Text(note).font(Face.label).foregroundStyle(Ink.soft).contentTransition(.opacity) }
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
