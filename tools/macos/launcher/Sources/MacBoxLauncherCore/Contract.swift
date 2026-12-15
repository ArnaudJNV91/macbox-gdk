import Foundation
import Observation

public enum Preset: String, CaseIterable, Codable, Sendable {
    case auto, lowRAM = "low-ram", balanced, high, quality
}
public enum ConsoleProfile: String, CaseIterable, Codable, Sendable {
    case seriesS = "series-s", seriesX = "series-x"
}
public enum DisplayMode: Hashable, Codable, Sendable {
    case window(width: Int, height: Int)
    case fullscreen
}
public enum TextureBudget: Int, CaseIterable, Codable, Sendable {
    case px128 = 128, px256 = 256, px512 = 512, px1024 = 1024, unlimited = 0
}
public enum Upscaler: String, CaseIterable, Codable, Sendable {
    case temporal, spatial, bilinear, off = "0"
}
public enum UILanguage: String, CaseIterable, Codable, Sendable {
    case english = "en", portugueseBrazil = "pt-BR"
}

/// What the user picked. `nil` = use the preset's value (no flag is passed).
public struct LaunchOptions: Hashable, Codable, Sendable {
    public var titleExecutable: URL
    public var gameDirectory: URL? = nil          // nil = the executable's folder
    public var preset: Preset = .auto
    public var console: ConsoleProfile? = nil
    public var display: DisplayMode? = nil
    public var retina: Bool? = nil
    public var frameGeneration: Bool? = nil
    public var textureBudget: TextureBudget? = nil
    public var upscaler: Upscaler? = nil
    public var fpsHUD: Bool? = nil
    public var rayTracing: Bool = false
    public var precompileShaders: Bool = false
    public var measureFPS: Bool = false
    public init(titleExecutable: URL) { self.titleExecutable = titleExecutable }
}

/// What the run will use: preset resolved (Auto → by RAM) plus explicit overrides.
public struct EffectiveSettings: Equatable, Sendable {
    public var preset: Preset                     // never .auto
    public var console: ConsoleProfile
    public var display: DisplayMode
    public var retina: Bool
    public var frameGeneration: Bool
    public var textureBudget: TextureBudget
    public var upscaler: Upscaler
    public var fpsHUD: Bool
    public var pairedWaves: Bool
    public var rayTracing: Bool
    public var isCustom: Bool                     // at least one explicit override
    public init(preset: Preset, console: ConsoleProfile, display: DisplayMode, retina: Bool,
                frameGeneration: Bool, textureBudget: TextureBudget, upscaler: Upscaler,
                fpsHUD: Bool, pairedWaves: Bool, rayTracing: Bool, isCustom: Bool) {
        self.preset = preset; self.console = console; self.display = display; self.retina = retina
        self.frameGeneration = frameGeneration; self.textureBudget = textureBudget; self.upscaler = upscaler
        self.fpsHUD = fpsHUD; self.pairedWaves = pairedWaves; self.rayTracing = rayTracing; self.isCustom = isCustom
    }
}

public struct MacSpecs: Equatable, Codable, Sendable {
    public var chipName: String
    public var performanceCores: Int
    public var efficiencyCores: Int
    public var gpuCores: Int?
    public var unifiedMemoryBytes: UInt64
    public var gpuWorkingSetLimitBytes: UInt64
    public var hardwareRayTracing: Bool
    public var osVersion: String
    public init(chipName: String, performanceCores: Int, efficiencyCores: Int, gpuCores: Int? = nil,
                unifiedMemoryBytes: UInt64, gpuWorkingSetLimitBytes: UInt64, hardwareRayTracing: Bool,
                osVersion: String) {
        self.chipName = chipName; self.performanceCores = performanceCores; self.efficiencyCores = efficiencyCores
        self.gpuCores = gpuCores; self.unifiedMemoryBytes = unifiedMemoryBytes
        self.gpuWorkingSetLimitBytes = gpuWorkingSetLimitBytes; self.hardwareRayTracing = hardwareRayTracing
        self.osVersion = osVersion
    }
}

public struct LiveUsage: Equatable, Sendable {
    public var otherAppsBytes: UInt64
    public var gameBytes: UInt64?                 // measured while a session runs
    public var freeBytes: UInt64
    public var cpuLoad: Double                    // 0...1
    public var gpuLoad: Double?                   // 0...1; nil when unavailable
    public init(otherAppsBytes: UInt64, gameBytes: UInt64? = nil, freeBytes: UInt64, cpuLoad: Double,
                gpuLoad: Double? = nil) {
        self.otherAppsBytes = otherAppsBytes; self.gameBytes = gameBytes; self.freeBytes = freeBytes
        self.cpuLoad = cpuLoad; self.gpuLoad = gpuLoad
    }
}

public enum VerdictLevel: String, Codable, Sendable { case smooth, tight, unstable }

public enum VerdictReason: Equatable, Sendable {
    case exceedsGPULimit(needed: UInt64, limit: UInt64)
    case exceedsMemory(needed: UInt64, available: UInt64)
    case lowHeadroom(percentFree: Int)
    case rayTracingWithoutHardware
    case seriesXOnSmallGPU(gpuCores: Int)
    case usingMeasuredPeak(UInt64)
}

public struct Verdict: Equatable, Sendable {
    public var level: VerdictLevel
    public var estimatedGameBytes: UInt64
    public var isMeasured: Bool
    public var reasons: [VerdictReason]
    public var lastAverageFPS: Double?
    public init(level: VerdictLevel, estimatedGameBytes: UInt64, isMeasured: Bool, reasons: [VerdictReason],
                lastAverageFPS: Double? = nil) {
        self.level = level; self.estimatedGameBytes = estimatedGameBytes; self.isMeasured = isMeasured
        self.reasons = reasons; self.lastAverageFPS = lastAverageFPS
    }
}

public struct SessionSummary: Codable, Equatable, Sendable {
    public var date: Date
    public var duration: TimeInterval
    public var exitCode: Int32
    public var averageFPS: Double?
    public var peakGameBytes: UInt64?
    public var macboxCommit: String?
    public init(date: Date, duration: TimeInterval, exitCode: Int32, averageFPS: Double? = nil,
                peakGameBytes: UInt64? = nil, macboxCommit: String? = nil) {
        self.date = date; self.duration = duration; self.exitCode = exitCode
        self.averageFPS = averageFPS; self.peakGameBytes = peakGameBytes; self.macboxCommit = macboxCommit
    }
}

public enum SessionState: Equatable, Sendable {
    case idle
    case precompiling(progress: Double?)
    case running
    case stopping
    case finished(SessionSummary)
    case failed(exitCode: Int32, logTail: [String], logURL: URL)
}

@MainActor
public protocol LauncherModel: AnyObject, Observable {
    var language: UILanguage { get set }
    var repoRoot: URL? { get }
    var specs: MacSpecs { get }
    var usage: LiveUsage { get }
    var recentTitles: [URL] { get }
    var executableCandidates: [URL] { get }       // .exe files of the chosen game folder, declared one first
    var options: LaunchOptions? { get set }       // nil until a game folder is chosen
    var effective: EffectiveSettings? { get }
    var verdict: Verdict? { get }
    var session: SessionState { get }
    func chooseGameFolder(_ folder: URL)          // sets gameDirectory and the first candidate
    func chooseTitle(_ executable: URL)           // one of executableCandidates, or a recent title
    func locateRepo(_ folder: URL) -> Bool        // false when the folder has no macbox.sh
    func commandLine() -> String?                 // shell-quoted, for Copy command
    func play()                                   // ignored unless idle, finished or failed
    func stop()                                   // SIGTERM only
}
