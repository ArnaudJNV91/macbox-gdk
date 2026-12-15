import Foundation
import Testing
@testable import MacBoxLauncherCore

@Test func probeReadsThisMac() {
    let specs = MacSpecsProbe.current()
    #expect(specs.unifiedMemoryBytes == ProcessInfo.processInfo.physicalMemory)
    #expect(specs.gpuWorkingSetLimitBytes > 0)
    #expect(specs.performanceCores > 0)
}

@Test func samplerReportsLoadsInRange() async throws {
    let sampler = UsageSampler()
    _ = sampler.sample(gameProcessGroup: nil)
    try await Task.sleep(for: .seconds(1))
    let usage = sampler.sample(gameProcessGroup: nil)

    #expect(usage.cpuLoad >= 0 && usage.cpuLoad <= 1)
    if let gpuLoad = usage.gpuLoad {
        #expect(gpuLoad >= 0 && gpuLoad <= 1)
    }
    #expect(usage.otherAppsBytes + usage.freeBytes <= ProcessInfo.processInfo.physicalMemory)
}
