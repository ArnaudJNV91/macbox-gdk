import AppKit
import Foundation
import Observation

@MainActor
@Observable
public final class LiveLauncherModel: LauncherModel {
    public var language: UILanguage {
        didSet {
            settings.language = language
            saveSettings()
        }
    }

    public private(set) var repoRoot: URL?
    public let specs: MacSpecs
    public private(set) var usage: LiveUsage
    public private(set) var recentTitles: [URL]
    public private(set) var executableCandidates: [URL]
    public var options: LaunchOptions? {
        didSet {
            if restoring {
                recompute()
                return
            }
            persistOptions()
            recompute()
            dismissResult()
        }
    }
    public private(set) var effective: EffectiveSettings?
    public private(set) var verdict: Verdict?
    public private(set) var session: SessionState
    /// Set when a write destination is refused (inside a clone or the game folder).
    public private(set) var storageError: LauncherPathError?
    /// The log to open when the stopped session still had processes after 30 s.
    public private(set) var stopWarningLog: URL?
    /// The log of the last finished or failed session, kept reachable after dismissing it.
    public private(set) var lastLogURL: URL?

    private let settingsStore: SettingsStore
    private let historyStore: HistoryStore
    private let settingsDirectory: URL
    private let logsDirectory: URL
    private let sampler = UsageSampler()
    private var settings: LauncherSettings
    private var sampleTask: Task<Void, Never>?
    private var pipelineTask: Task<Void, Never>?
    private var activeRunner: SessionRunner?
    private var peakGameBytes: UInt64?
    private var restoring = false
    private var activationObserver: NSObjectProtocol?

    public init(
        settingsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MacBox Launcher", isDirectory: true),
        logsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/MacBox Launcher", isDirectory: true),
        repoRoot: URL? = nil
    ) {
        let settingsStore = SettingsStore(directory: settingsDirectory)
        let loadedSettings = settingsStore.load()
        self.settingsStore = settingsStore
        self.historyStore = HistoryStore(directory: settingsDirectory)
        self.settingsDirectory = settingsDirectory
        self.logsDirectory = logsDirectory
        self.settings = loadedSettings
        self.language = loadedSettings.language
        self.specs = MacSpecsProbe.current()
        self.usage = LiveUsage(otherAppsBytes: 0, gameBytes: nil, freeBytes: 0, cpuLoad: 0, gpuLoad: nil)
        self.recentTitles = loadedSettings.recentTitles.map(URL.init(fileURLWithPath:))
        self.executableCandidates = []
        self.options = nil
        self.effective = nil
        self.verdict = nil
        self.session = .idle

        if let repoRoot {
            self.repoRoot = repoRoot
        } else if let savedRoot = loadedSettings.repoPath, Self.hasMacboxScript(URL(fileURLWithPath: savedRoot)) {
            self.repoRoot = URL(fileURLWithPath: savedRoot)
        } else if let bundleRoot = Bundle.main.object(forInfoDictionaryKey: "MacBoxRoot") as? String, !bundleRoot.isEmpty,
                  Self.hasMacboxScript(URL(fileURLWithPath: bundleRoot)) {
            self.repoRoot = URL(fileURLWithPath: bundleRoot)
        } else {
            self.repoRoot = nil
        }

        refreshUsage()
        sampleTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                refreshUsage()
                try? await Task.sleep(for: .seconds(1))
            }
        }

        if let lastTitle = recentTitles.first, Self.isRegularFile(lastTitle),
           LauncherPaths.refusal(for: lastTitle) == nil {
            restoreTitle(lastTitle)
        }

        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.revalidateRepo() }
        }
    }

    public func chooseGameFolder(_ folder: URL) {
        let candidates = GameFolderScanner.executables(in: folder)
        executableCandidates = candidates
        guard let first = candidates.first else {
            options = nil
            return
        }
        var chosen = settings.optionsByTitle[key(for: first)] ?? LaunchOptions(titleExecutable: first)
        chosen.titleExecutable = first
        chosen.gameDirectory = folder
        options = chosen
        addRecent(first)
    }

    public func chooseTitle(_ executable: URL) {
        let isCurrentCandidate = executableCandidates.contains(executable)
        let currentGameDirectory = isCurrentCandidate ? options?.gameDirectory : nil
        var chosen = settings.optionsByTitle[key(for: executable)] ?? options ?? LaunchOptions(titleExecutable: executable)
        chosen.titleExecutable = executable
        chosen.gameDirectory = currentGameDirectory ?? chosen.gameDirectory ?? executable.deletingLastPathComponent()
        if !isCurrentCandidate, let folder = chosen.gameDirectory {
            executableCandidates = GameFolderScanner.executables(in: folder)
        }
        options = chosen
        addRecent(executable)
    }

    public func locateRepo(_ folder: URL) -> Bool {
        guard Self.hasMacboxScript(folder) else { return false }
        repoRoot = folder
        settings.repoPath = folder.path
        saveSettings()
        return true
    }

    /// Re-checks the MacBox folder when the window activates; drops a folder that vanished.
    public func revalidateRepo() {
        if let repoRoot, !Self.hasMacboxScript(repoRoot) {
            self.repoRoot = nil
        }
    }

    public func commandLine() -> String? {
        guard let options, let repoRoot, Self.hasMacboxScript(repoRoot) else { return nil }
        return shellCommand(runInvocation(for: options, mac: specs, repoRoot: repoRoot))
    }

    public func play() {
        revalidateRepo()
        guard pipelineTask == nil, let options, let repoRoot, Self.hasMacboxScript(repoRoot) else { return }
        peakGameBytes = nil
        stopWarningLog = nil
        session = options.precompileShaders ? .precompiling(progress: nil) : .running
        pipelineTask = Task { [weak self] in
            await self?.runPipeline(options: options, repoRoot: repoRoot)
        }
    }

    public func stop() {
        pipelineTask?.cancel()
        activeRunner?.stop()
    }

    private static func hasMacboxScript(_ repoRoot: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        let path = repoRoot.appendingPathComponent("macbox.sh").path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    private func runPipeline(options: LaunchOptions, repoRoot: URL) async {
        defer { pipelineTask = nil }
        guard !Task.isCancelled else {
            finishCancelled()
            return
        }
        let gameDirectory = options.gameDirectory ?? options.titleExecutable.deletingLastPathComponent()
        if options.precompileShaders {
            let precompile = await runProcess(precompileInvocation(for: options, mac: specs, repoRoot: repoRoot),
                                              displayAsPrecompile: true, gameDirectory: gameDirectory)
            lastLogURL = precompile.logURL ?? lastLogURL
            guard !Task.isCancelled, case .finished = precompile.state else {
                if Task.isCancelled { finishCancelled() }
                return
            }
        }

        guard !Task.isCancelled else {
            finishCancelled()
            return
        }
        peakGameBytes = nil
        let run = await runProcess(runInvocation(for: options, mac: specs, repoRoot: repoRoot),
                                   displayAsPrecompile: false, gameDirectory: gameDirectory)
        if var summary = run.summary {
            summary.peakGameBytes = peakGameBytes
            summary.macboxCommit = macboxCommit(repoRoot: repoRoot)
            if summary.hasTitleEvidence {
                let historyURL = LauncherPaths.resolved(settingsDirectory).appendingPathComponent("history.json")
                if let refusal = LauncherPaths.refusal(for: historyURL, gameDirectory: gameDirectory) {
                    storageError = refusal
                } else {
                    historyStore.record(summary, for: options, gameDirectory: gameDirectory)
                }
            }
        }
        lastLogURL = run.logURL ?? lastLogURL
        publishTerminal(run.state)
    }

    private func finishCancelled() {
        activeRunner = nil
        session = .idle
    }

    /// Publishes the terminal state only after the pipeline finished its bookkeeping,
    /// so a new Play in the transition is not overwritten by the old task.
    private func publishTerminal(_ state: SessionState) {
        switch state {
        case .finished, .failed: session = state
        default: break
        }
    }

    private func runProcess(_ invocation: Invocation, displayAsPrecompile: Bool, gameDirectory: URL?) async -> (state: SessionState, summary: SessionSummary?, logURL: URL?) {
        let runner = SessionRunner(logsDirectory: logsDirectory)
        activeRunner = runner
        return await withCheckedContinuation { continuation in
            runner.onStateChange = { [weak self, weak runner] state in
                guard let self, let runner, activeRunner === runner else { return }
                updateVisibleSession(state, isPrecompile: displayAsPrecompile)
                switch state {
                case .finished, .failed:
                    runner.onStateChange = nil
                    if activeRunner === runner { activeRunner = nil }
                    continuation.resume(returning: (state, runner.lastSummary, runner.logURL))
                default:
                    break
                }
            }
            runner.onStopWarning = { [weak self] logURL in
                self?.stopWarningLog = logURL
            }
            do {
                try runner.start(invocation, gameDirectory: gameDirectory)
                if displayAsPrecompile {
                    session = .precompiling(progress: nil)
                }
            } catch {
                runner.onStateChange = nil
                if activeRunner === runner { activeRunner = nil }
                let failure: SessionState
                var errorLogURL: URL?
                if let runnerError = error as? SessionRunnerError, case .pathRefused(let refusal) = runnerError {
                    storageError = refusal
                    failure = .failed(exitCode: -1, logTail: [], logURL: logsDirectory)
                } else {
                    let text = "failed to start: \(error)\n"
                    errorLogURL = SessionRunner.writeErrorLog(text, logsDirectory: logsDirectory, gameDirectory: gameDirectory)
                    failure = .failed(exitCode: -1, logTail: [text.trimmingCharacters(in: .newlines)], logURL: errorLogURL ?? logsDirectory)
                }
                session = failure
                continuation.resume(returning: (failure, nil, errorLogURL))
            }
        }
    }

    private func updateVisibleSession(_ state: SessionState, isPrecompile: Bool) {
        switch state {
        case .finished, .failed: stopWarningLog = nil
        default: break
        }
        guard isPrecompile else {
            switch state {
            case .running, .stopping: session = state
            case .precompiling, .idle, .finished, .failed: break
            }
            return
        }
        switch state {
        case .running:
            session = .precompiling(progress: nil)
        case .finished:
            break
        default:
            session = state
        }
    }

    private func refreshUsage() {
        usage = sampler.sample(gameProcessGroup: activeRunner?.processGroup)
        if let gameBytes = usage.gameBytes, gameBytes > 0 {
            peakGameBytes = max(peakGameBytes ?? 0, gameBytes)
        }
        recompute()
    }

    private func recompute() {
        guard let options else {
            effective = nil
            verdict = nil
            return
        }
        let nextEffective = effectiveSettings(for: options, mac: specs)
        effective = nextEffective
        verdict = MacBoxLauncherCore.verdict(for: nextEffective, mac: specs, usage: usage,
                                             measured: historyStore.last(for: options))
    }

    private func persistOptions() {
        guard let options else { return }
        settings.optionsByTitle[key(for: options.titleExecutable)] = options
        saveSettings()
    }

    private func addRecent(_ executable: URL) {
        let path = executable.standardizedFileURL.path
        settings.recentTitles.removeAll { $0 == path }
        settings.recentTitles.insert(path, at: 0)
        settings.recentTitles = Array(settings.recentTitles.prefix(8))
        recentTitles = settings.recentTitles.map(URL.init(fileURLWithPath:))
        saveSettings()
    }

    private func key(for title: URL) -> String {
        title.standardizedFileURL.path
    }

    private func saveSettings() {
        let gameDirectory = currentGameDirectory
        let url = LauncherPaths.resolved(settingsStore.directory).appendingPathComponent("settings.json")
        if let refusal = LauncherPaths.refusal(for: url, gameDirectory: gameDirectory) {
            storageError = refusal
            return
        }
        settingsStore.save(settings, gameDirectory: gameDirectory)
        storageError = nil
    }

    private var currentGameDirectory: URL? {
        if let options { return options.gameDirectory ?? options.titleExecutable.deletingLastPathComponent() }
        return recentTitles.first?.deletingLastPathComponent()
    }

    private func restoreTitle(_ executable: URL) {
        var chosen = settings.optionsByTitle[key(for: executable)] ?? LaunchOptions(titleExecutable: executable)
        chosen.titleExecutable = executable
        chosen.gameDirectory = chosen.gameDirectory ?? executable.deletingLastPathComponent()
        if let folder = chosen.gameDirectory {
            executableCandidates = GameFolderScanner.executables(in: folder)
        }
        // Restoring the last title is not a user edit: do not rewrite preferences here.
        restoring = true
        options = chosen
        restoring = false
    }

    public func dismissResult() {
        switch session {
        case .finished, .failed: session = .idle
        default: break
        }
    }

    private func macboxCommit(repoRoot: URL) -> String? {
        var gitDirectory = repoRoot.appendingPathComponent(".git")
        var isDirectory = ObjCBool(false)
        if FileManager.default.fileExists(atPath: gitDirectory.path, isDirectory: &isDirectory), !isDirectory.boolValue,
           let text = try? String(contentsOf: gitDirectory, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("gitdir: ") {
                let path = String(trimmed.dropFirst("gitdir: ".count))
                gitDirectory = URL(fileURLWithPath: path, relativeTo: repoRoot).standardizedFileURL
            }
        }
        guard let head = try? String(contentsOf: gitDirectory.appendingPathComponent("HEAD"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        if head.hasPrefix("ref: ") {
            let reference = String(head.dropFirst(5))
            // A linked worktree keeps HEAD in its own admin folder and refs in the common one.
            var common = gitDirectory
            if let commonText = try? String(contentsOf: gitDirectory.appendingPathComponent("commondir"), encoding: .utf8) {
                let relative = commonText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !relative.isEmpty {
                    common = URL(fileURLWithPath: relative, relativeTo: gitDirectory).standardizedFileURL
                }
            }
            if let value = try? String(contentsOf: common.appendingPathComponent(reference), encoding: .utf8) {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let packed = try? String(contentsOf: common.appendingPathComponent("packed-refs"), encoding: .utf8) {
                for line in packed.split(separator: "\n") {
                    let parts = line.split(separator: " ")
                    if parts.count == 2, parts[1] == reference {
                        return String(parts[0])
                    }
                }
            }
            return nil
        }
        return head
    }
}
