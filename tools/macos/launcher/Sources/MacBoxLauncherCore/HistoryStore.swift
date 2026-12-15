import Foundation

public final class HistoryStore {
    private let directory: URL
    private let lock = NSLock()
    private var cache: [String: SessionSummary]?

    public init(directory: URL) {
        self.directory = directory
    }

    public func last(for options: LaunchOptions) -> SessionSummary? {
        lock.lock()
        defer { lock.unlock() }
        return values()[key(for: options)]
    }

    public func record(_ summary: SessionSummary, for options: LaunchOptions, gameDirectory: URL? = nil) {
        lock.lock()
        defer { lock.unlock() }
        let resolved = LauncherPaths.resolved(directory)
        guard LauncherPaths.refusal(for: resolved.appendingPathComponent("history.json"), gameDirectory: gameDirectory) == nil else {
            return
        }
        // Re-read before writing: another instance may have recorded a session meanwhile.
        var entries = read()
        entries[key(for: options)] = summary
        cache = entries
        do {
            try FileManager.default.createDirectory(at: resolved, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(entries).write(to: resolved.appendingPathComponent("history.json"), options: .atomic)
        } catch {
            // History is advisory; losing one write must never break a session.
        }
    }

    private var fileURL: URL {
        LauncherPaths.resolved(directory).appendingPathComponent("history.json")
    }

    private func values() -> [String: SessionSummary] {
        if let cache { return cache }
        let loaded = read()
        cache = loaded
        return loaded
    }

    private func read() -> [String: SessionSummary] {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        return (try? JSONDecoder().decode([String: SessionSummary].self, from: data)) ?? [:]
    }

    private func key(for options: LaunchOptions) -> String {
        var normalized = options
        normalized.precompileShaders = false
        normalized.measureFPS = false
        normalized.titleExecutable = normalized.titleExecutable.standardizedFileURL
        normalized.gameDirectory = normalized.gameDirectory?.standardizedFileURL
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(normalized) else { return normalized.titleExecutable.path }
        return String(decoding: data, as: UTF8.self)
    }
}
