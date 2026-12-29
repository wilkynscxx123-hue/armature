import AVFoundation
import Foundation
import Speech

/// Speech to timed text, on this device only.
enum Captions {
    struct Word: Codable, Hashable { var text: String; var start: Double; var end: Double }
    struct Line: Codable, Hashable, Identifiable { var id = UUID(); var text: String; var start: Double; var end: Double }
    enum Failure: LocalizedError {
        case denied, unavailable(String), nothing, badFile
        var errorDescription: String? {
            switch self {
            case .denied: return "Armature may not use speech recognition. Turn it on in the Settings app under Privacy, or import a subtitle file."
            case .unavailable(let l): return "This device has no offline speech recognition for \(l). Armature does not send your sound to a server, so choose another language or import a subtitle file."
            case .nothing: return "No speech was found in this clip."
            case .badFile: return "This is not a subtitle file Armature can read. Use an SRT or VTT file."
            }
        }
    }

    static var languages: [Locale] { SFSpeechRecognizer.supportedLocales().filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true }.sorted { name($0) < name($1) } }
    static func name(_ l: Locale) -> String { Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier }

    /// Words with source times.
    static func listen(_ pcm: PCM, from a: Double, to b: Double, locale: Locale) async throws -> [Word] {
        let ok = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        guard ok else { throw Failure.denied }
        guard let r = SFSpeechRecognizer(locale: locale), r.isAvailable, r.supportsOnDeviceRecognition else { throw Failure.unavailable(name(locale)) }
        let q = SFSpeechAudioBufferRecognitionRequest()
        q.requiresOnDeviceRecognition = true; q.shouldReportPartialResults = false; q.addsPunctuation = true; q.taskHint = .dictation
        let f = AVAudioFormat(standardFormatWithSampleRate: PCM.rate, channels: 1)!, first = max(0, Int(a * PCM.rate)), last = min(pcm.count, Int(b * PCM.rate))
        pcm.withSamples { s in
            for at in stride(from: first, to: last, by: 48000) {
                let n = min(48000, last - at)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n)) else { return }
                buffer.frameLength = AVAudioFrameCount(n)
                for i in 0..<n { buffer.floatChannelData![0][i] = (s[(at + i) * 2] + s[(at + i) * 2 + 1]) / 2 }
                q.append(buffer)
            }
        }
        q.endAudio()
        return try await withCheckedThrowingContinuation { c in
            var words: [Word] = [], done = false
            _ = r.recognitionTask(with: q) { result, error in
                guard !done else { return }
                if let result {
                    // Long recordings come as several finished stretches.
                    let new = result.bestTranscription.segments.map { Word(text: $0.substring, start: a + $0.timestamp, end: a + $0.timestamp + max(0.08, $0.duration)) }
                    if let n = new.first, let i = words.firstIndex(where: { $0.start >= n.start - 0.01 }) { words.removeSubrange(i...) }
                    words += new
                    if result.isFinal { done = true; words.isEmpty ? c.resume(throwing: Failure.nothing) : c.resume(returning: words) }
                } else if let error { done = true; words.isEmpty ? c.resume(throwing: (error as NSError).code == 1110 ? Failure.nothing : error) : c.resume(returning: words) }
            }
        }
    }

    /// Breaks at pauses, at the end of sentences and before lines get long.
    static func lines(_ words: [Word], most: Int = 5) -> [Line] {
        var out: [Line] = [], now: [Word] = []
        func close() { if let a = now.first, let b = now.last { out.append(Line(text: now.map(\.text).joined(separator: " "), start: a.start, end: b.end)) }; now = [] }
        for w in words {
            if let l = now.last, w.start - l.end > 0.55 || now.count >= most || l.text.last.map({ ".!?".contains($0) }) == true { close() }
            now.append(w)
        }
        close()
        // A line stays until the next one when the gap is short, which avoids flicker.
        for i in out.indices.dropLast() where out[i + 1].start - out[i].end < 0.35 { out[i].end = out[i + 1].start }
        return out
    }

    static func read(_ url: URL) throws -> [Line] {
        guard let n = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, n < 4 << 20 else { throw Failure.badFile }
        return try parse(String(contentsOf: url, encoding: .utf8))
    }
    static func parse(_ text: String) throws -> [Line] {
        func time(_ s: Substring) -> Double? {
            let p = s.trimmingCharacters(in: .whitespaces).split(separator: " ").first?.replacingOccurrences(of: ",", with: ".").split(separator: ":") ?? []
            guard (2...3).contains(p.count) else { return nil }
            var t = 0.0; for q in p { guard let v = Double(q), v >= 0, v < 1000 else { return nil }; t = t * 60 + v }; return t
        }
        var out: [Line] = []
        for block in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: "\n\n") {
            let rows = block.split(separator: "\n", omittingEmptySubsequences: true)
            guard let i = rows.firstIndex(where: { $0.contains("-->") }) else { continue }
            let ends = rows[i].components(separatedBy: "-->")
            guard ends.count == 2, let a = time(Substring(ends[0])), let b = time(Substring(ends[1])), b > a else { continue }
            let said = rows[(i + 1)...].joined(separator: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            if out.count == 5000 { break }
            if !said.isEmpty { out.append(Line(text: said, start: a, end: b)) }
        }
        guard !out.isEmpty else { throw Failure.badFile }
        return out
    }

    static func srt(_ lines: [Line]) -> String {
        func t(_ v: Double) -> String { let ms = Int((v * 1000).rounded()); return String(format: "%02d:%02d:%02d,%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000) }
        return lines.enumerated().map { "\($0 + 1)\n\(t($1.start)) --> \(t($1.end))\n\($1.text)\n" }.joined(separator: "\n")
    }

    enum Style: String, CaseIterable, Identifiable {
        case clean, pop, block, typed
        var id: String { rawValue }
        var title: String { switch self { case .clean: return "Clean"; case .pop: return "Word by word"; case .block: return "Outlined"; case .typed: return "Typed" } }
        func spec(_ text: String, width: Double) -> TextSpec {
            var s = TextSpec(); s.text = text; s.size = width * 0.062; s.font = "HelveticaNeue-Bold"
            switch self {
            case .clean: s.shadowOpacity = 0.7; s.shadowBlur = width * 0.012; s.shadowY = width * 0.003
            case .pop: s.size = width * 0.078; s.move = .scale; s.unit = .word; s.moveDuration = 0.22; s.stagger = 0.13; s.shadowOpacity = 0.8; s.shadowBlur = width * 0.01
            case .block: s.size = width * 0.07; s.strokeWidth = width * 0.012; s.color = RGBA(r: 1, g: 0.86, b: 0.25)
            case .typed: s.font = "Menlo-Bold"; s.size = width * 0.05; s.move = .typewriter; s.unit = .character; s.moveDuration = 0.02; s.stagger = 0.03; s.shadowOpacity = 0.7
            }
            return s
        }
    }

    /// Long lines wrap so they stay inside the picture.
    static func wrap(_ s: String, spec: TextSpec, width: Double) -> String {
        guard !s.contains("\n") else { return s }
        var rows = [""], probe = spec
        for w in s.split(separator: " ") {
            probe.text = rows.last! + (rows.last!.isEmpty ? "" : " ") + w
            if !rows.last!.isEmpty, Drawing.rect(probe).width > width * 0.86 { rows.append(String(w)) } else { rows[rows.count - 1] = probe.text }
        }
        return rows.joined(separator: "\n")
    }
    static func layers(_ lines: [Line], style: Style, comp: Composition) -> [Layer] {
        let group = UUID()
        return lines.map { l in
            var s = style.spec(l.text, width: min(comp.width, comp.height)); s.text = wrap(l.text, spec: s, width: comp.width)
            var y = Layer(name: l.text, content: .text(s), start: l.start, duration: max(0.1, l.end - l.start)); y.transform.y = Animated(comp.height * 0.3); y.group = group; y.color = 3
            return y
        }
    }
}

extension Layer {
    /// The moment on the timeline when the clip shows this source time. nil when it never does.
    func timelineTime(source s: Double) -> Double? {
        let a = sourceTime(content: inset), b = sourceTime(content: inset + duration)
        guard b != a, (min(a, b) - 1e-6...max(a, b) + 1e-6).contains(s) else { return nil }
        var lo = inset, hi = inset + duration
        for _ in 0..<40 { let m = (lo + hi) / 2; if (sourceTime(content: m) < s) == (b > a) { lo = m } else { hi = m } }
        return start + (lo + hi) / 2 - inset
    }
}
