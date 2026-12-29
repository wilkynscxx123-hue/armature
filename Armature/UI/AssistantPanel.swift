import SwiftUI

struct AssistantPanel: View {
    @EnvironmentObject var store: EditorStore
    @EnvironmentObject var ui: EditorUI
    @State private var text = ""
    @State private var knock = 0
    var body: some View {
        AssistantLog(assistant: ui.assistant, use: { text = $0; send() })
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 6) {
                    DissolveField(prompt: "Say what should change", text: $text, icon: .assistant, onSubmit: send).accessibilityIdentifier("assistant-field")
                    Button("Do it", action: send).buttonStyle(FilledStyle()).disabled(ui.assistant.thinking).accessibilityIdentifier("assistant-send")
                }.padding(8).background(Ink.panel).shakes(knock)
            }
    }
    private func send() {
        let t = text; guard !t.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        text = ""
        Task { await ui.assistant.ask(t, store); if ui.assistant.entries.last?.done.isEmpty == true { knock += 1 } }
    }
}

private struct AssistantLog: View {
    @EnvironmentObject var store: EditorStore
    @ObservedObject var assistant: Assistant
    var use: (String) -> Void
    var body: some View {
        ScrollViewReader { r in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if assistant.entries.isEmpty {
                        Text("Tell me what to change. I edit the layers and keyframes in your project, and every step can be undone.").font(Face.body).foregroundStyle(Ink.soft)
                        ForEach(Assistant.examples, id: \.self) { e in Button { use(e) } label: { Text(e).font(Face.label).foregroundStyle(Ink.text).multilineTextAlignment(.leading).padding(.horizontal, 12).frame(minHeight: 40).background(Ink.raised, in: Notched(cut: 6)) }.buttonStyle(PressStyle()) }
                        Text(Assistant.modelReady ? "Unusual wording is understood with Apple's language model on this device." : "I understand editing words such as fade, zoom, slower, warmer or the name of any effect. I do not understand free conversation on this device.").font(Face.small).foregroundStyle(Ink.faint)
                    }
                    ForEach(assistant.entries) { e in entry(e).id(e.id).transition(.move(edge: .bottom).combined(with: .opacity)) }
                    if assistant.thinking { Text("Working on it").font(Face.label).foregroundStyle(Ink.soft).glint(0.9, every: 0.4) }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .animation(Motion.panel, value: assistant.entries.count)
            .onChange(of: assistant.entries.count) { if let l = assistant.entries.last { withAnimation { r.scrollTo(l.id, anchor: .bottom) } } }
        }
    }
    private func entry(_ e: Assistant.Entry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(e.asked).font(Face.heading).foregroundStyle(Ink.text)
            ForEach(Array(e.done.enumerated()), id: \.offset) { _, d in HStack(alignment: .top, spacing: 7) { IconView(.check, size: 14).foregroundStyle(Ink.markText); Text(d).font(Face.label).foregroundStyle(Ink.soft).strikethrough(e.undone) } }
            if let t = e.trouble { Text(t).font(Face.label).foregroundStyle(Ink.playhead).fixedSize(horizontal: false, vertical: true) }
            if !e.steps.isEmpty && !e.undone && store.past.contains(where: { e.steps.contains($0.id) }) { Button("Undo this") { assistant.undo(e.id, store) }.buttonStyle(ChipStyle()) }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("assistant-entry")
    }
}
