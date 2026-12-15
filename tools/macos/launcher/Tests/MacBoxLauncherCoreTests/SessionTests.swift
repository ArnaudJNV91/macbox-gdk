import Darwin
import Foundation
import Testing
@testable import MacBoxLauncherCore

private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SessionState] = []

    func append(_ state: SessionState) {
        lock.lock()
        values.append(state)
        lock.unlock()
    }

    var last: SessionState? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }
}

private final class StopWarningRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?

    func record(_ url: URL) {
        lock.lock()
        value = url
        lock.unlock()
    }

    var url: URL? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private func tempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeScript(_ text: String, named name: String, in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent(name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

private func invocation(for script: URL, workingDirectory: URL) -> Invocation {
    Invocation(executable: script, arguments: [], environment: [:], workingDirectory: workingDirectory)
}

private func realPath(_ url: URL) -> String {
    guard let resolved = realpath(url.path, nil) else { return url.path }
    defer { free(resolved) }
    return String(cString: resolved)
}

private func waitForTerminal(_ recorder: StateRecorder, timeout: TimeInterval = 5) async -> SessionState? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let state = recorder.last {
            switch state {
            case .finished, .failed:
                return state
            default:
                break
            }
        }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return recorder.last
}

@Test func runnerReportsFailureWithTail() async throws {
    let directory = try tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logs = directory.appendingPathComponent("logs", isDirectory: true)
    let script = try writeScript("""
#!/bin/sh
i=1
while [ "$i" -le 50 ]; do
  echo "line $i"
  i=$((i + 1))
done
exit 3
""", named: "fail.sh", in: directory)

    let runner = SessionRunner(logsDirectory: logs)
    let recorder = StateRecorder()
    runner.onStateChange = { state in recorder.append(state) }
    try runner.start(invocation(for: script, workingDirectory: directory))

    guard case .failed(let exitCode, let logTail, let logURL) = await waitForTerminal(recorder) else {
        Issue.record("expected failed state, got \(String(describing: recorder.last))")
        return
    }
    #expect(exitCode == 3)
    #expect(logTail.count == 40)
    #expect(logTail.first == "line 11")
    #expect(logTail.last == "line 50")
    #expect(FileManager.default.fileExists(atPath: logURL.path))
    #expect(logURL.path.hasPrefix(realPath(logs)))
}

@Test func stopSendsSIGTERM() async throws {
    let directory = try tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logs = directory.appendingPathComponent("logs", isDirectory: true)
    let script = try writeScript("""
#!/bin/sh
fifo="$0.fifo"
rm -f "$fifo"
mkfifo "$fifo"
trap 'rm -f "$fifo"; exit 0' TERM
: > "$0.ready"
while :; do
  read x < "$fifo"
done
""", named: "sleep.sh", in: directory)

    let runner = SessionRunner(logsDirectory: logs)
    let recorder = StateRecorder()
    runner.onStateChange = { state in recorder.append(state) }
    try runner.start(invocation(for: script, workingDirectory: directory))
    #expect(runner.processGroup != nil)
    let ready = URL(fileURLWithPath: script.path + ".ready")
    let deadline = Date().addingTimeInterval(1)
    while !FileManager.default.fileExists(atPath: ready.path), Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(FileManager.default.fileExists(atPath: ready.path))
    runner.stop()

    guard case .finished(let summary) = await waitForTerminal(recorder) else {
        Issue.record("expected finished state, got \(String(describing: recorder.last))")
        return
    }
    #expect(summary.exitCode == 0)
}

@Test func stopWatchesWholeGroupAndWarnsWhileLeaderStillRuns() async throws {
    let directory = try tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let logs = directory.appendingPathComponent("logs", isDirectory: true)
    let script = try writeScript("""
#!/bin/sh
trap '' TERM
(
  sleep 0.50
) &
: > "$0.ready"
sleep 0.25
exit 0
""", named: "group.sh", in: directory)

    let runner = SessionRunner(logsDirectory: logs, stopWarningDelay: 0.1)
    let recorder = StateRecorder()
    let warning = StopWarningRecorder()
    runner.onStateChange = { state in recorder.append(state) }
    runner.onStopWarning = { url in warning.record(url) }
    try runner.start(invocation(for: script, workingDirectory: directory))
    let ready = URL(fileURLWithPath: script.path + ".ready")
    let readyDeadline = Date().addingTimeInterval(1)
    while !FileManager.default.fileExists(atPath: ready.path), Date() < readyDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(FileManager.default.fileExists(atPath: ready.path))
    runner.stop()

    guard case .finished(let summary) = await waitForTerminal(recorder) else {
        Issue.record("expected finished state, got \(String(describing: recorder.last))")
        return
    }
    #expect(summary.exitCode == 0)
    #expect(summary.duration >= 0.35)
    #expect(warning.url != nil)
    if let url = warning.url {
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}

@Test func fpsParserAverages() {
    let lines = [
        "INFO metal frame summary fps=42.00 frame_ms=24 gpu_ms=12",
        "\u{1b}[2m2026-12-14T00:00:00Z\u{1b}[0m \u{1b}[32mINFO\u{1b}[0m metal frame summary \u{1b}[3mfps\u{1b}[0m\u{1b}[2m=\u{1b}[0m58.50 frame_ms=17 gpu_ms=9",
        "unrelated line fps=999"
    ]
    #expect(FPSLog.windowFPS(in: lines[0]) == 42)
    #expect(FPSLog.windowFPS(in: lines[1]) == 58.5)
    #expect(FPSLog.windowFPS(in: lines[2]) == nil)
    #expect(FPSLog.average(of: lines) == 50.25)
}

@Test func historyRoundTrip() throws {
    let directory = try tempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    var options = LaunchOptions(titleExecutable: URL(fileURLWithPath: "/tmp/title.exe"))
    options.textureBudget = .px256
    options.precompileShaders = true
    options.measureFPS = true
    let summary = SessionSummary(date: Date(), duration: 123.5, exitCode: 0, averageFPS: 42.25, peakGameBytes: 1234, macboxCommit: "abc")

    store.record(summary, for: options)
    let reopened = HistoryStore(directory: directory)
    #expect(reopened.last(for: options) == summary)

    var changed = options
    changed.textureBudget = .px512
    #expect(reopened.last(for: changed) == nil)
}
