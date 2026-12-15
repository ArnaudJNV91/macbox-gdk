import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

public enum SessionRunnerError: Error, Equatable {
    case alreadyRunning
    case cannotCreateLog
    case spawnFailed(Int32)
    case pathRefused(LauncherPathError)
}

public final class SessionRunner: @unchecked Sendable {
    public var onStateChange: (@MainActor (SessionState) -> Void)?
    /// Called once when the group still has processes 30 s after Stop.
    public var onStopWarning: (@MainActor (URL) -> Void)?

    private let logsDirectory: URL
    private let stopWarningDelay: TimeInterval
    private let lock = NSLock()
    private var processID: pid_t?
    private var groupID: pid_t?
    private var generation: UInt64 = 0
    private var completedSummary: SessionSummary?
    private var stopRequestedAt: Date?
    private var currentLogURL: URL?

    public init(logsDirectory: URL, stopWarningDelay: TimeInterval = 30) {
        self.logsDirectory = logsDirectory
        self.stopWarningDelay = stopWarningDelay
    }

    public var processGroup: pid_t? {
        lock.lock()
        defer { lock.unlock() }
        return groupID
    }

    public var lastSummary: SessionSummary? {
        lock.lock()
        defer { lock.unlock() }
        return completedSummary
    }

    public var logURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return currentLogURL
    }

    public func start(_ invocation: Invocation, gameDirectory: URL? = nil) throws {
        lock.lock()
        guard processID == nil else {
            lock.unlock()
            throw SessionRunnerError.alreadyRunning
        }
        lock.unlock()

        let logs = LauncherPaths.resolved(logsDirectory)
        if let refusal = LauncherPaths.refusal(for: logs.appendingPathComponent("session.log"), gameDirectory: gameDirectory) {
            throw SessionRunnerError.pathRefused(refusal)
        }
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        var logURL = logs.appendingPathComponent(logName())
        var descriptor = openLog(logURL)
        var suffix = 0
        while descriptor < 0 && errno == EEXIST && suffix < 100 {
            suffix += 1
            logURL = logs.appendingPathComponent(logName(suffix: suffix))
            descriptor = openLog(logURL)
        }
        guard descriptor >= 0 else { throw SessionRunnerError.cannotCreateLog }

        var pid = pid_t()
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, descriptor, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, descriptor, STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, descriptor)
        posix_spawn_file_actions_addchdir_np(&actions, invocation.workingDirectory.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setpgroup(&attributes, 0)
        var signalMask = sigset_t()
        sigemptyset(&signalMask)
        posix_spawnattr_setsigmask(&attributes, &signalMask)
        var defaultSignals = sigset_t()
        sigemptyset(&defaultSignals)
        sigaddset(&defaultSignals, SIGTERM)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let executablePath = invocation.executable.path
        let argvStrings = [executablePath] + invocation.arguments
        var argv = argvStrings.map { strdup($0) } + [nil]
        var environment = ProcessInfo.processInfo.environment
        for key in invocation.unsetEnvironment { environment.removeValue(forKey: key) }
        for (key, value) in invocation.environment { environment[key] = value }
        let envStrings = environment.map { "\($0.key)=\($0.value)" }
        var envp = envStrings.map { strdup($0) } + [nil]
        defer {
            for pointer in argv where pointer != nil { free(pointer) }
            for pointer in envp where pointer != nil { free(pointer) }
        }

        let result = posix_spawn(&pid, executablePath, &actions, &attributes, &argv, &envp)
        close(descriptor)
        guard result == 0 else { throw SessionRunnerError.spawnFailed(result) }

        lock.lock()
        processID = pid
        groupID = pid
        completedSummary = nil
        stopRequestedAt = nil
        currentLogURL = logURL
        generation += 1
        let currentGeneration = generation
        lock.unlock()

        emit(.running)
        monitor(pid: pid, group: pid, generation: currentGeneration, startedAt: Date(), logURL: logURL)
        watchForWindow(rootPID: pid, generation: currentGeneration)
    }

    public func stop() {
        lock.lock()
        guard let group = groupID else {
            lock.unlock()
            return
        }
        if stopRequestedAt == nil { stopRequestedAt = Date() }
        lock.unlock()
        if kill(-group, SIGTERM) == 0 {
            emit(.stopping)
        }
    }

    private func openLog(_ url: URL) -> Int32 {
        open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_APPEND, 0o644)
    }

    /// Writes a launcher-side startup error without following a final symlink.
    public static func writeErrorLog(_ text: String, logsDirectory: URL, gameDirectory: URL?) -> URL? {
        let logs = LauncherPaths.resolved(logsDirectory)
        let probe = logs.appendingPathComponent("spawn-error.log")
        guard LauncherPaths.refusal(for: probe, gameDirectory: gameDirectory) == nil,
              (try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)) != nil else {
            return nil
        }
        for suffix in 0..<100 {
            let name = suffix == 0 ? "spawn-error.log" : "spawn-error-\(suffix).log"
            let url = logs.appendingPathComponent(name)
            let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
            if descriptor < 0 {
                guard errno == EEXIST else { return nil }
                continue
            }
            let data = Data(text.utf8)
            let complete = data.withUnsafeBytes { bytes -> Bool in
                guard let base = bytes.baseAddress else { return true }
                var offset = 0
                while offset < data.count {
                    let written = Darwin.write(descriptor, base.advanced(by: offset), data.count - offset)
                    if written < 0, errno == EINTR { continue }
                    if written <= 0 { return false }
                    offset += written
                }
                return true
            }
            close(descriptor)
            return complete ? url : nil
        }
        return nil
    }

    private func emit(_ next: SessionState) {
        lock.lock()
        let callback = onStateChange
        lock.unlock()
        Task { @MainActor in
            callback?(next)
        }
    }

    private func stopRequestedAt(generation: UInt64) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        guard self.generation == generation else { return nil }
        return stopRequestedAt
    }

    private func monitor(pid: pid_t, group: pid_t, generation: UInt64, startedAt: Date, logURL: URL) {
        DispatchQueue.global().async { [weak self] in
            guard let self else { return }
            var status = Int32()
            var leaderReaped = false
            var exitCode = Int32(1)
            var warned = false

            // The group belongs to the session: a child that outlives the leader keeps it
            // active. The leader may itself ignore SIGTERM for a while, so reap it with
            // WNOHANG instead of blocking before the group check. Never escalate the signal.
            while true {
                if !leaderReaped {
                    while true {
                        let result = waitpid(pid, &status, WNOHANG)
                        if result == pid {
                            leaderReaped = true
                            exitCode = self.decodeExitStatus(status)
                            break
                        }
                        if result == 0 { break }
                        if errno == EINTR { continue }
                        leaderReaped = true
                        break
                    }
                }

                let members = self.groupHasMembers(group)
                if !warned, members, let requested = self.stopRequestedAt(generation: generation),
                   Date().timeIntervalSince(requested) >= self.stopWarningDelay {
                    warned = true
                    self.notifyStopWarning(logURL: logURL, generation: generation)
                }
                if leaderReaped && !members { break }
                usleep(100_000)
            }

            let log = FPSLog.summarize(contentsOf: logURL)
            let summary = SessionSummary(
                date: Date(),
                duration: Date().timeIntervalSince(startedAt),
                exitCode: exitCode,
                averageFPS: log.average,
                peakGameBytes: nil,
                macboxCommit: nil
            )

            self.lock.lock()
            guard self.generation == generation, self.processID == pid else {
                self.lock.unlock()
                return
            }
            self.processID = nil
            self.groupID = nil
            self.completedSummary = summary
            self.lock.unlock()

            if exitCode == 0 {
                self.emit(.finished(summary))
            } else {
                self.emit(.failed(exitCode: exitCode, logTail: log.tail, logURL: logURL))
            }
        }
    }

    private func notifyStopWarning(logURL: URL, generation: UInt64) {
        lock.lock()
        let callback = onStopWarning
        let active = self.generation == generation && processID != nil
        lock.unlock()
        guard active else { return }
        Task { @MainActor in
            callback?(logURL)
        }
    }

    private func groupHasMembers(_ group: pid_t) -> Bool {
        var pids = [pid_t](repeating: 0, count: 32)
        while true {
            let capacity = pids.count * MemoryLayout<pid_t>.stride
            let count = pids.withUnsafeMutableBufferPointer { buffer in
                Int(proc_listpgrppids(group, buffer.baseAddress, Int32(capacity)))
            }
            if count < 0 { return false }
            if count < pids.count { return count > 0 }
            pids = [pid_t](repeating: 0, count: pids.count * 2)
        }
    }

    private func decodeExitStatus(_ status: Int32) -> Int32 {
        if status & 0x7f == 0 {
            return (status >> 8) & 0xff
        }
        return 128 + (status & 0x7f)
    }

    private func logName(suffix: Int = 0) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSSS"
        let stamp = formatter.string(from: Date())
        return suffix == 0 ? stamp + ".log" : "\(stamp)-\(suffix).log"
    }

    private func isActive(generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return self.generation == generation && processID != nil
    }

    private func watchForWindow(rootPID: pid_t, generation: UInt64) {
        DispatchQueue.global().async { [weak self] in
            let deadline = Date().addingTimeInterval(60)
            while Date() < deadline {
                guard let self, self.isActive(generation: generation) else { return }
                if let owner = self.frontWindowOwner(rootPID: rootPID) {
                    self.raiseWindows(ownerPID: owner, generation: generation)
                    return
                }
                usleep(500_000)
            }
        }
    }

    private func frontWindowOwner(rootPID: pid_t) -> pid_t? {
        let owners = processTree(rootPID: rootPID)
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        var largestPID: pid_t?
        var largestArea: CGFloat = 0
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  owners.contains(pid),
                  window[kCGWindowIsOnscreen as String] as? Bool == true,
                  window[kCGWindowLayer as String] as? Int == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { continue }
            let area = rect.width * rect.height
            if area > largestArea {
                largestArea = area
                largestPID = pid
            }
        }
        return largestPID
    }

    private func processTree(rootPID: pid_t) -> Set<pid_t> {
        var owners: Set<pid_t> = [rootPID]
        var pending = [rootPID]
        var children = [pid_t](repeating: 0, count: 32)
        while let parent = pending.popLast() {
            var childCount: Int
            while true {
                let capacity = children.count * MemoryLayout<pid_t>.stride
                childCount = children.withUnsafeMutableBufferPointer { buffer in
                    Int(proc_listchildpids(parent, buffer.baseAddress, Int32(capacity)))
                }
                if childCount < children.count { break }
                children = [pid_t](repeating: 0, count: children.count * 2)
            }
            for child in children.prefix(max(0, childCount)) where child > 0 {
                if owners.insert(child).inserted {
                    pending.append(child)
                }
            }
        }
        return owners
    }

    private func raiseWindows(ownerPID: pid_t, generation: UInt64) {
        DispatchQueue.main.async { [weak self] in
            // The main-queue hop can run after the session ended or another started.
            guard let self, self.isActive(generation: generation) else { return }
            var activated = false
            if let runningApplication = NSRunningApplication(processIdentifier: ownerPID) {
                if let application = NSApp {
                    application.yieldActivation(to: runningApplication)
                }
                activated = runningApplication.activate()
            }
            if !activated {
                self.raiseWindowsWithAccessibility(ownerPID: ownerPID)
            }
        }
    }

    private func raiseWindowsWithAccessibility(ownerPID: pid_t) {
        let application = AXUIElementCreateApplication(ownerPID)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
           let array = value, CFGetTypeID(array) == CFArrayGetTypeID() {
            let windows = array as! CFArray
            for index in 0..<CFArrayGetCount(windows) {
                let element = unsafeBitCast(CFArrayGetValueAtIndex(windows, index), to: AXUIElement.self)
                AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            }
        }
        AXUIElementSetAttributeValue(application, kAXFrontmostAttribute as CFString, true as CFBoolean)
    }
}
