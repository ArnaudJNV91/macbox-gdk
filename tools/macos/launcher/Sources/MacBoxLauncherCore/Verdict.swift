import Foundation

public enum MemoryModel {
    public static let seriesSBaseGiB = 12.4      // measured: 16 GB Apple M5, heavy title, gameplay peak
    public static let seriesXBaseGiB = 18.9      // measured: 16 GB Apple M5, heavy title, gameplay peak
    public static let runtimeOverheadGiB = 1.5   // included in the measured totals
    public static let texture128GiB = -3.0       // measured: 16 GB Apple M5, heavy title, gameplay peak
    public static let texture256GiB = -1.1       // measured: 16 GB Apple M5, heavy title, gameplay peak
    public static let texture512GiB = -0.5       // estimate — not measured
    public static let texture1024GiB = -0.25     // estimate — not measured
    public static let frameGenerationGiB = 0.3   // estimate — not measured
    public static let rayTracingGiB = 0.5        // estimate — not measured
    public static let display1600x900GiB = 0.15  // estimate — not measured
    public static let display1920x1080GiB = 0.3  // estimate — not measured
    public static let fullscreenGiB = 0.5        // estimate — not measured
}

public func verdict(for settings: EffectiveSettings, mac: MacSpecs, usage: LiveUsage, measured: SessionSummary?) -> Verdict {
    let gib: UInt64 = 1_073_741_824
    var estimatedGiB = settings.console == .seriesS ? MemoryModel.seriesSBaseGiB : MemoryModel.seriesXBaseGiB
    estimatedGiB += MemoryModel.runtimeOverheadGiB
    switch settings.textureBudget {
    case .px128: estimatedGiB += MemoryModel.texture128GiB
    case .px256: estimatedGiB += MemoryModel.texture256GiB
    case .px512: estimatedGiB += MemoryModel.texture512GiB
    case .px1024: estimatedGiB += MemoryModel.texture1024GiB
    case .unlimited: break
    }
    if settings.frameGeneration { estimatedGiB += MemoryModel.frameGenerationGiB }
    if settings.rayTracing { estimatedGiB += MemoryModel.rayTracingGiB }
    switch settings.display {
    case .window(let width, let height):
        if width == 1600 && height == 900 { estimatedGiB += MemoryModel.display1600x900GiB }
        if width == 1920 && height == 1080 { estimatedGiB += MemoryModel.display1920x1080GiB }
    case .fullscreen:
        estimatedGiB += MemoryModel.fullscreenGiB
    }

    var isMeasured = false
    var reasons: [VerdictReason] = []
    var needed = UInt64((estimatedGiB * Double(gib)).rounded())
    if let measured, measured.hasTitleEvidence, let peak = measured.peakGameBytes {
        needed = peak
        isMeasured = true
        reasons.append(.usingMeasuredPeak(peak))
    }

    let memoryAvailable = mac.unifiedMemoryBytes > usage.otherAppsBytes ? mac.unifiedMemoryBytes - usage.otherAppsBytes : 0
    let available = min(mac.gpuWorkingSetLimitBytes, memoryAvailable)
    if needed > mac.gpuWorkingSetLimitBytes {
        reasons.append(.exceedsGPULimit(needed: needed, limit: mac.gpuWorkingSetLimitBytes))
    }
    if needed > memoryAvailable {
        reasons.append(.exceedsMemory(needed: needed, available: available))
    }

    var level: VerdictLevel
    if needed > available {
        level = .unstable
    } else if available == 0 || needed * 100 > available * 85 {
        level = .tight
        if available > 0 {
            reasons.append(.lowHeadroom(percentFree: Int(((available - needed) * 100) / available)))
        }
    } else {
        level = .smooth
    }

    if settings.rayTracing && !mac.hardwareRayTracing {
        reasons.append(.rayTracingWithoutHardware)
        if level == .smooth { level = .tight }
    }
    if settings.console == .seriesX, let gpuCores = mac.gpuCores, gpuCores < 16 {
        reasons.append(.seriesXOnSmallGPU(gpuCores: gpuCores))
        if level == .smooth { level = .tight }
    }

    return Verdict(
        level: level,
        estimatedGameBytes: needed,
        isMeasured: isMeasured,
        reasons: reasons,
        lastAverageFPS: measured?.hasTitleEvidence == true ? measured?.averageFPS : nil
    )
}

extension SessionSummary {
    /// A peak is usable evidence only when the title actually ran: it rendered frames
    /// (average FPS) or the session ended cleanly / was stopped by the user.
    public var hasTitleEvidence: Bool {
        guard peakGameBytes != nil else { return false }
        return averageFPS != nil || exitCode == 0 || exitCode == 143
    }
}
