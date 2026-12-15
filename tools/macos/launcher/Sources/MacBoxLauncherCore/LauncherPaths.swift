import Darwin
import Foundation

public enum LauncherPathError: Error, Equatable {
    case insideRepo(URL)
    case insideGameFolder(URL)
}

/// Destination policy for everything the launcher writes: settings, history, logs.
public enum LauncherPaths {
    public static let rootMarker = ".macbox-root"

    /// Resolves symlinks of the components that exist, keeping the missing tail.
    public static func resolved(_ url: URL) -> URL {
        let absolute = url.standardizedFileURL
        var existing = absolute
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path) {
            if existing.path == "/" { break }
            let parent = existing.deletingLastPathComponent()
            if parent.path == existing.path { break }
            tail.insert(existing.lastPathComponent, at: 0)
            existing = parent
        }
        var real = existing
        if let resolvedPath = realpath(existing.path, nil) {
            real = URL(fileURLWithPath: String(cString: resolvedPath))
            free(resolvedPath)
        }
        return tail.reduce(real) { $0.appendingPathComponent($1) }
    }

    public static func refusal(for url: URL, gameDirectory: URL? = nil) -> LauncherPathError? {
        let target = resolved(url)
        if let gameDirectory {
            let game = resolved(gameDirectory)
            if target.path == game.path || target.path.hasPrefix(game.path.hasSuffix("/") ? game.path : game.path + "/") {
                return .insideGameFolder(game)
            }
        }
        var ancestor = target
        while true {
            if FileManager.default.fileExists(atPath: ancestor.appendingPathComponent(rootMarker).path) {
                return .insideRepo(ancestor)
            }
            if ancestor.path == "/" { break }
            let parent = ancestor.deletingLastPathComponent()
            if parent.path == ancestor.path { break }
            ancestor = parent
        }
        return nil
    }
}
