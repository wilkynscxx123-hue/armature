import SwiftUI

enum Theme: String, CaseIterable, Identifiable, Codable {
    case dark, light, system
    var id: String { rawValue }
    var title: String { self == .system ? "Follow system" : rawValue.capitalizedFirst }
    var scheme: ColorScheme? { self == .dark ? .dark : self == .light ? .light : nil }
}

/// The change between dark and light: a picture of the old look is drawn away like a window shade. Going light lifts it, going dark pulls the new look down.
@MainActor
enum Shade {
    static func draw(up: Bool) {
        guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first, let old = w.snapshotView(afterScreenUpdates: false) else { return }
        old.isUserInteractionEnabled = false; w.addSubview(old)
        Sounds.shared.play(.panel)
        if UIAccessibility.isReduceMotionEnabled { UIView.animate(withDuration: 0.2) { old.alpha = 0 } completion: { _ in old.removeFromSuperview() }; return }
        let m = UIView(frame: old.bounds); m.backgroundColor = .black; old.mask = m
        UIView.animate(withDuration: 0.62, delay: 0.03, usingSpringWithDamping: 0.92, initialSpringVelocity: 0) { m.frame.origin.y = up ? -old.bounds.height : old.bounds.height } completion: { _ in old.removeFromSuperview() }
    }
}

/// Choices that outlive a project.
@MainActor
final class Settings: ObservableObject {
    private let store: UserDefaults
    @Published var theme: Theme { didSet { store.set(theme.rawValue, forKey: "theme"); if theme != oldValue { Shade.draw(up: theme == .light) } } }
    @Published var advanced: Bool { didSet { store.set(advanced, forKey: "advanced") } }
    @Published var soundOn: Bool { didSet { store.set(soundOn, forKey: "soundOn"); Sounds.shared.volume = soundOn ? soundVolume : 0 } }
    @Published var soundVolume: Double { didSet { store.set(soundVolume, forKey: "soundVolume"); Sounds.shared.volume = soundOn ? soundVolume : 0 } }
    @Published var workspace: UUID { didSet { store.set(workspace.uuidString, forKey: "workspace") } }
    @Published var customWorkspaces: [Workspace] { didSet { store.set(try? JSONEncoder().encode(customWorkspaces), forKey: "workspaces") } }
    @Published var favourites: Set<String> { didSet { store.set(Array(favourites).sorted(), forKey: "favourites") } }
    @Published var recent: [String] { didSet { store.set(recent, forKey: "recent") } }
    /// Letters the user chose instead of the standard ones.
    @Published var keys: [String: String] { didSet { store.set(keys, forKey: "keys") } }
    @Published var seenWelcome: Bool { didSet { store.set(seenWelcome, forKey: "seenWelcome") } }

    init(store: UserDefaults = .standard) {
        self.store = store
        theme = store.string(forKey: "theme").flatMap(Theme.init) ?? .system
        advanced = store.bool(forKey: "advanced")
        soundOn = store.object(forKey: "soundOn") as? Bool ?? true
        soundVolume = store.object(forKey: "soundVolume") as? Double ?? 0.5
        workspace = store.string(forKey: "workspace").flatMap(UUID.init) ?? Workspace.standard.id
        customWorkspaces = store.data(forKey: "workspaces").flatMap { try? JSONDecoder().decode([Workspace].self, from: $0) } ?? []
        favourites = Set(store.stringArray(forKey: "favourites") ?? [])
        recent = store.stringArray(forKey: "recent") ?? []
        keys = store.dictionary(forKey: "keys") as? [String: String] ?? [:]
        seenWelcome = store.bool(forKey: "seenWelcome")
        Sounds.shared.volume = soundOn ? soundVolume : 0
    }

    var workspaces: [Workspace] { Workspace.presets + customWorkspaces }
    var current: Workspace { workspaces.first { $0.id == workspace } ?? .standard }
    func key(_ s: Shortcut) -> String { keys[s.rawValue] ?? s.standard }
    /// Gives a command a letter. A command that had it takes the old one, so no letter does two things.
    func setKey(_ k: String, for s: Shortcut) {
        guard let c = k.lowercased().last, c.isLetter, c.isASCII else { return }
        let new = String(c), old = key(s)
        if let other = Shortcut.allCases.first(where: { $0 != s && key($0) == new }) { keys[other.rawValue] = old }
        keys[s.rawValue] = new
    }
    func used(_ effect: String) { recent = Array(([effect] + recent.filter { $0 != effect }).prefix(24)) }
}
