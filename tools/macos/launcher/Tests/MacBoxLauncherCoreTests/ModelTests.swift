import Foundation
import Testing
@testable import MacBoxLauncherCore

private func modelTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeScript(_ text: String, named name: String, in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

private func processesContaining(_ text: String) throws -> [String] {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-axo", "command="]
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
        .split(separator: "\n")
        .map(String.init)
        .filter { $0.contains(text) }
}

private func lineCount(_ url: URL) -> Int {
    guard let data = try? Data(contentsOf: url) else { return 0 }
    return String(decoding: data, as: UTF8.self).split(separator: "\n").count
}

private func waitForLineCount(_ url: URL, _ count: Int, timeout: TimeInterval = 2) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if lineCount(url) >= count { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return lineCount(url) >= count
}

@MainActor private func waitForSettled(_ model: LiveLauncherModel, timeout: TimeInterval = 2) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        switch model.session {
        case .idle, .finished, .failed: return true
        case .precompiling, .running, .stopping: break
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@MainActor
@Test func defaultsToEnglish() throws {
    let directory = try modelTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = LiveLauncherModel(settingsDirectory: directory, logsDirectory: directory.appendingPathComponent("logs"), repoRoot: nil)
    #expect(model.language == .english)
}

@MainActor
@Test func languagePersists() throws {
    let directory = try modelTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logs = directory.appendingPathComponent("logs")
    let first = LiveLauncherModel(settingsDirectory: directory, logsDirectory: logs, repoRoot: nil)
    first.language = .portugueseBrazil
    let second = LiveLauncherModel(settingsDirectory: directory, logsDirectory: logs, repoRoot: nil)
    #expect(second.language == .portugueseBrazil)
}

@MainActor
@Test func missingRepoDisablesPlay() throws {
    let directory = try modelTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let missing = directory.appendingPathComponent("missing-repo")
    let model = LiveLauncherModel(settingsDirectory: directory, logsDirectory: directory.appendingPathComponent("logs"), repoRoot: missing)
    model.options = LaunchOptions(titleExecutable: URL(fileURLWithPath: "/tmp/title.exe"))

    model.play()

    #expect(model.session == .idle)
    #expect(model.commandLine() == nil)
}

@MainActor
@Test func playWhileRunningIsIgnored() async throws {
    let directory = try modelTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let repo = directory.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    let script = try makeScript("#!/bin/sh\nsleep 5\n", named: "macbox.sh", in: repo)
    let game = directory.appendingPathComponent("game", isDirectory: true)
    try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
    let title = game.appendingPathComponent("title.exe")
    try Data().write(to: title)

    let model = LiveLauncherModel(settingsDirectory: directory.appendingPathComponent("settings"), logsDirectory: directory.appendingPathComponent("logs"), repoRoot: repo)
    model.options = LaunchOptions(titleExecutable: title)
    model.play()
    model.play()

    var matches: [String] = []
    let deadline = Date().addingTimeInterval(1)
    while matches.isEmpty, Date() < deadline {
        matches = try processesContaining(script.path)
        if matches.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    #expect(matches.count == 1)
    model.stop()
}

@MainActor
@Test func repoRevalidationDropsMissingAndChoicePersists() throws {
    let directory = try modelTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let first = directory.appendingPathComponent("repo-a", isDirectory: true)
    let second = directory.appendingPathComponent("repo-b", isDirectory: true)
    for repo in [first, second] {
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        _ = try makeScript("#!/bin/sh\nexit 0\n", named: "macbox.sh", in: repo)
    }
    let settings = directory.appendingPathComponent("settings", isDirectory: true)
    let logs = directory.appendingPathComponent("logs", isDirectory: true)
    let model = LiveLauncherModel(settingsDirectory: settings, logsDirectory: logs, repoRoot: first)
    #expect(model.repoRoot == first)

    let moved = directory.appendingPathComponent("repo-moved", isDirectory: true)
    try FileManager.default.moveItem(at: first, to: moved)
    model.revalidateRepo()
    #expect(model.repoRoot == nil)

    #expect(model.locateRepo(second))
    let reopened = LiveLauncherModel(settingsDirectory: settings, logsDirectory: logs, repoRoot: nil)
    #expect(reopened.repoRoot == second)
}

@MainActor
@Test func cancelBeforeStartDoesNotRunProcess() async throws {
    let directory = try modelTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let repo = directory.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    let script = try makeScript("""
#!/bin/sh
printf 'start\n' >> "$0.starts"
sleep 5
""", named: "macbox.sh", in: repo)
    let game = directory.appendingPathComponent("game", isDirectory: true)
    try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
    let title = game.appendingPathComponent("title.exe")
    try Data().write(to: title)
    let model = LiveLauncherModel(settingsDirectory: directory.appendingPathComponent("settings"), logsDirectory: directory.appendingPathComponent("logs"), repoRoot: repo)
    model.options = LaunchOptions(titleExecutable: title)

    model.play()
    model.stop()
    try await Task.sleep(for: .milliseconds(250))

    #expect(!FileManager.default.fileExists(atPath: script.path + ".starts"))
    #expect(model.session == .idle)
}

@MainActor
@Test func playDuringCancellationWaitsForPipelineBeforeNextSession() async throws {
    let directory = try modelTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let repo = directory.appendingPathComponent("repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    let script = try makeScript("""
#!/bin/sh
printf 'start\n' >> "$0.starts"
trap 'sleep 0.4; exit 0' TERM
i=0
while [ "$i" -lt 100 ]; do
  sleep 0.1
  i=$((i + 1))
done
""", named: "macbox.sh", in: repo)
    let starts = URL(fileURLWithPath: script.path + ".starts")
    let game = directory.appendingPathComponent("game", isDirectory: true)
    try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
    let title = game.appendingPathComponent("title.exe")
    try Data().write(to: title)
    let model = LiveLauncherModel(settingsDirectory: directory.appendingPathComponent("settings"), logsDirectory: directory.appendingPathComponent("logs"), repoRoot: repo)
    model.options = LaunchOptions(titleExecutable: title)

    model.play()
    #expect(await waitForLineCount(starts, 1))
    model.stop()
    model.play()
    try await Task.sleep(for: .milliseconds(100))
    #expect(lineCount(starts) == 1)
    #expect(await waitForSettled(model))

    for _ in 0..<20 where lineCount(starts) < 2 {
        model.play()
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(lineCount(starts) == 2)
    model.stop()
    _ = await waitForSettled(model)
}
