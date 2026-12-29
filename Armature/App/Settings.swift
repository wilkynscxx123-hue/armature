import SwiftUI

enum Theme: String, CaseIterable, Identifiable, Codable {
    case dark, light, system
    var id: String { rawValue }
    var title: String { self == .system ? "Follow system" : rawValue.capitalizedFirst }
    var scheme: ColorScheme? { self == .dark ? .dark : self == .light ? .light : nil }
}

/// Choices that outlive a project.
@MainActor
final class Settings: ObservableObject {
    private let store: UserDefaults
    @Published var theme: Theme { didSet { store.set(theme.rawValue, forKey: "theme") } }
    @Published var advanced: Bool { didSet { store.set(advanced, forKey: "advanced") } }
    @Published var soundOn: Bool { didSet { store.set(soundOn, forKey: "soundOn"); Sounds.shared.volume = soundOn ? soundVolume : 0 } }
    @Published var soundVolume: Double { didSet { store.set(soundVolume, forKey: "soundVolume"); Sounds.shared.volume = soundOn ? soundVolume : 0 } }
    @Published var workspace: UUID { didSet { store.set(workspace.uuidString, forKey: "workspace") } }
    @Published var customWorkspaces: [Workspace] { didSet { store.set(try? JSONEncoder().encode(customWorkspaces), forKey: "workspaces") } }
    @Published var favourites: Set<String> { didSet { store.set(Array(favourites).sorted(), forKey: "favourites") } }
    @Published var recent: [String] { didSet { store.set(recent, forKey: "recent") } }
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
        seenWelcome = store.bool(forKey: "seenWelcome")
        Sounds.shared.volume = soundOn ? soundVolume : 0
    }

    var workspaces: [Workspace] { Workspace.presets + customWorkspaces }
    var current: Workspace { workspaces.first { $0.id == workspace } ?? .standard }
    func used(_ effect: String) { recent = Array(([effect] + recent.filter { $0 != effect }).prefix(24)) }
}
