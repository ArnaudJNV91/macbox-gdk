import Foundation

public struct LauncherSettings: Codable, Equatable, Sendable {
    public var language: UILanguage
    public var repoPath: String?
    public var recentTitles: [String]
    public var optionsByTitle: [String: LaunchOptions]

    public init(language: UILanguage = .english, repoPath: String? = nil, recentTitles: [String] = [], optionsByTitle: [String: LaunchOptions] = [:]) {
        self.language = language
        self.repoPath = repoPath
        self.recentTitles = recentTitles
        self.optionsByTitle = optionsByTitle
    }
}

public final class SettingsStore {
    let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func load() -> LauncherSettings {
        guard let data = try? Data(contentsOf: LauncherPaths.resolved(directory).appendingPathComponent("settings.json")) else {
            return LauncherSettings()
        }
        return (try? JSONDecoder().decode(LauncherSettings.self, from: data)) ?? LauncherSettings()
    }

    public func save(_ settings: LauncherSettings, gameDirectory: URL? = nil) {
        let resolved = LauncherPaths.resolved(directory)
        let url = resolved.appendingPathComponent("settings.json")
        guard LauncherPaths.refusal(for: url, gameDirectory: gameDirectory) == nil else { return }
        do {
            try FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(settings).write(to: url, options: .atomic)
        } catch {
            // Settings are important to the user experience, but a write failure must not crash the launcher.
        }
    }
}
