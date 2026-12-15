import Foundation
import Testing
@testable import MacBoxLauncherCore

private let gib: UInt64 = 1_073_741_824

private func syntheticMac(memory: UInt64, gpuLimit: UInt64, gpuCores: Int?, hardwareRT: Bool) -> MacSpecs {
    MacSpecs(
        chipName: "Synthetic Apple Silicon",
        performanceCores: 4,
        efficiencyCores: 4,
        gpuCores: gpuCores,
        unifiedMemoryBytes: memory,
        gpuWorkingSetLimitBytes: gpuLimit,
        hardwareRayTracing: hardwareRT,
        osVersion: "test"
    )
}

private var mac16: MacSpecs { syntheticMac(memory: 16 * gib, gpuLimit: 11 * gib, gpuCores: 10, hardwareRT: true) }
private var mac16NoRT: MacSpecs { syntheticMac(memory: 16 * gib, gpuLimit: 11 * gib, gpuCores: 10, hardwareRT: false) }
private var mac64: MacSpecs { syntheticMac(memory: 64 * gib, gpuLimit: 48 * gib, gpuCores: 40, hardwareRT: true) }

private func usage(otherApps: UInt64) -> LiveUsage {
    LiveUsage(otherAppsBytes: otherApps, gameBytes: nil, freeBytes: 0, cpuLoad: 0, gpuLoad: nil)
}

private var idle: LiveUsage { usage(otherApps: 4 * gib) }

@Test func seriesSLowRAMFitsOn16() {
    let result = verdict(for: PresetTable.defaults(for: .lowRAM), mac: mac16, usage: idle, measured: nil)
    #expect(result.level == .tight)
}

@Test func seriesXUnstableOn16() {
    let result = verdict(for: PresetTable.defaults(for: .quality), mac: mac16, usage: idle, measured: nil)
    #expect(result.level == .unstable)
    #expect(result.reasons.contains(.exceedsGPULimit(needed: result.estimatedGameBytes, limit: 11 * gib)))
}

@Test func seriesXSmoothOn64() {
    let result = verdict(for: PresetTable.defaults(for: .quality), mac: mac64, usage: idle, measured: nil)
    #expect(result.level == .smooth)
}

@Test func rayTracingWithoutHardwareIsAtLeastTight() {
    var settings = PresetTable.defaults(for: .lowRAM)
    settings.rayTracing = true
    let result = verdict(for: settings, mac: mac16NoRT, usage: idle, measured: nil)
    #expect(result.level != .smooth)
    #expect(result.reasons.contains(.rayTracingWithoutHardware))
}

@Test func busyMacMakesSeriesSUnstable() {
    let failedBeforeFirstFrame = SessionSummary(
        date: Date(), duration: 20, exitCode: 1, averageFPS: nil, peakGameBytes: 100 * 1_048_576, macboxCommit: nil
    )
    let result = verdict(for: PresetTable.defaults(for: .lowRAM), mac: mac16, usage: usage(otherApps: 10 * gib), measured: failedBeforeFirstFrame)
    #expect(result.level == .unstable)
    #expect(!result.isMeasured)
    #expect(result.reasons.contains(.exceedsMemory(needed: result.estimatedGameBytes, available: 6 * gib)))
}

@Test func measuredPeakReplacesEstimate() {
    let summary = SessionSummary(date: Date(), duration: 60, exitCode: 0, averageFPS: 28, peakGameBytes: 9 * gib, macboxCommit: nil)
    let result = verdict(for: PresetTable.defaults(for: .lowRAM), mac: mac16, usage: idle, measured: summary)
    #expect(result.estimatedGameBytes == 9 * gib)
    #expect(result.isMeasured)
    #expect(result.lastAverageFPS == 28)
    #expect(result.reasons.contains(.usingMeasuredPeak(9 * gib)))
}
