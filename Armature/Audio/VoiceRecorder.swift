import AVFoundation
import SwiftUI

/// Records the microphone while the project plays. The microphone is only on between the two taps.
@MainActor
final class VoiceRecorder: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var level = 0.0
    @Published private(set) var seconds = 0.0
    private var recorder: AVAudioRecorder?, starting = false

    enum Problem: LocalizedError {
        case denied, failed
        var errorDescription: String? { self == .denied ? "Armature may not use the microphone. Turn it on in the Settings app under Privacy." : "The microphone could not be started." }
    }

    /// False when a second tap came before the first one had started it.
    func start() async throws -> Bool {
        guard !starting, recorder == nil else { return false }
        starting = true; defer { starting = false }
        guard await AVAudioApplication.requestRecordPermission() else { throw Problem.denied }
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try s.setActive(true)
        let r = try AVAudioRecorder(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a"),
                                    settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: PCM.rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128000])
        r.isMeteringEnabled = true
        guard r.record() else { throw Problem.failed }
        recorder = r; isOn = true; Player.isRecording = true
        // Without headphones the microphone would hear the project, so it plays silently.
        Player.isSilent = !s.currentRoute.outputs.contains { [.headphones, .bluetoothA2DP, .bluetoothLE, .usbAudio].contains($0.portType) }
        return true
    }

    /// Call often while recording. False when the system ended it, for example for a phone call.
    func look() -> Bool {
        guard let r = recorder, r.isRecording else { return false }
        r.updateMeters(); seconds = r.currentTime; level = pow(10, Double(r.averagePower(forChannel: 0)) / 30)
        return true
    }

    func stop() -> URL? {
        guard let r = recorder else { return nil }
        r.stop(); recorder = nil; isOn = false; level = 0; Player.isRecording = false; Player.isSilent = false
        return r.url
    }
}

struct VoiceRow: View {
    @EnvironmentObject var store: EditorStore
    @StateObject private var voice = VoiceRecorder()
    @State private var began = 0.0
    var body: some View {
        HStack(spacing: 10) {
            Button { voice.isOn ? finish() : begin() } label: {
                HStack(spacing: 7) { Circle().fill(Ink.playhead).frame(width: 10, height: 10); Text(voice.isOn ? "Stop  \(clock(voice.seconds, fps: store.project.fps))" : "Record voice") }
            }.buttonStyle(ChipStyle()).accessibilityIdentifier("record-voice")
            if voice.isOn { Capsule().fill(Ink.well).overlay(alignment: .leading) { GeometryReader { g in Capsule().fill(Ink.mark).frame(width: g.size.width * min(1, voice.level)) } }.frame(height: 6).accessibilityHidden(true) } else { Spacer() }
        }
        .padding(.horizontal, 12).frame(minHeight: 50)
        .task(id: voice.isOn) { while voice.isOn, !Task.isCancelled { if !voice.look() { finish() }; try? await Task.sleep(for: .milliseconds(60)) } }
        .onDisappear { finish() }
    }
    private func begin() {
        store.pause(); began = store.time
        Task { do { if try await voice.start(), began < store.duration - store.frame { store.play() } } catch { store.fail(error.localizedDescription) } }
    }
    private func finish() {
        guard let u = voice.stop() else { return }
        store.pause()
        do {
            let ref = try Library.importFile(u, into: store.media.folder, name: "Voice")
            var l = Layer(name: "Voice", content: .media(ref.id), start: began, duration: max(Composition.shortest, ref.duration)); l.color = 2
            store.perform("Record voice", sound: .addLayer) { p in p.media.append(ref); p.edit(store.compID) { $0.layers.insert(l, at: 0) } }
            store.selection = [l.id]
        } catch { store.fail("The recording could not be added. \(error.localizedDescription)") }
        try? FileManager.default.removeItem(at: u)
    }
}
