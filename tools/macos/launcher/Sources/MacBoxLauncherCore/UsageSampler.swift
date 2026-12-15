import Darwin
import Foundation
import IOKit

public final class UsageSampler {
    private var previousCPU: (active: UInt64, total: UInt64)?

    public init() {}

    public func sample(gameProcessGroup: pid_t?) -> LiveUsage {
        let gameBytes = gameProcessGroup.flatMap(gameFootprint(processGroup:))
        let measuredGameBytes = gameBytes ?? 0
        let (usedBytes, freeBytes) = memoryUsage()
        let otherAppsBytes = usedBytes > measuredGameBytes ? usedBytes - measuredGameBytes : 0
        return LiveUsage(
            otherAppsBytes: otherAppsBytes,
            gameBytes: gameBytes,
            freeBytes: freeBytes,
            cpuLoad: cpuLoad(),
            gpuLoad: gpuLoad()
        )
    }

    private func memoryUsage() -> (used: UInt64, free: UInt64) {
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, ProcessInfo.processInfo.physicalMemory) }

        var pageSize = vm_size_t()
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { return (0, ProcessInfo.processInfo.physicalMemory) }
        let page = UInt64(pageSize)
        let internalBytes = UInt64(statistics.internal_page_count) * page
        let purgeableBytes = UInt64(statistics.purgeable_count) * page
        let wiredBytes = UInt64(statistics.wire_count) * page
        let compressedBytes = UInt64(statistics.compressor_page_count) * page
        let anonymousBytes = internalBytes > purgeableBytes ? internalBytes - purgeableBytes : 0
        let used = anonymousBytes + wiredBytes + compressedBytes
        let total = ProcessInfo.processInfo.physicalMemory
        return (min(used, total), total > used ? total - used : 0)
    }

    private func cpuLoad() -> Double {
        guard let current = cpuTicks() else { return 0 }
        defer { previousCPU = current }
        guard let previous = previousCPU, current.total > previous.total else { return 0 }
        let totalDelta = current.total - previous.total
        let activeDelta = current.active > previous.active ? current.active - previous.active : 0
        return min(1, max(0, Double(activeDelta) / Double(totalDelta)))
    }

    private func cpuTicks() -> (active: UInt64, total: UInt64)? {
        var processorCount = natural_t()
        var processorInfo: processor_info_array_t?
        var processorInfoCount = mach_msg_type_number_t()
        let result = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &processorCount, &processorInfo, &processorInfoCount)
        guard result == KERN_SUCCESS, let info = processorInfo else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(processorInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        var active: UInt64 = 0
        var total: UInt64 = 0
        let states = Int(CPU_STATE_MAX)
        for processor in 0..<Int(processorCount) {
            let base = processor * states
            let user = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            let system = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            let idle = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            let nice = UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
            active += user + system + nice
            total += user + system + nice + idle
        }
        return (active, total)
    }

    private func gpuLoad() -> Double? {
        var iterator = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            guard let value = IORegistryEntryCreateCFProperty(entry, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
                  let statistics = value as? [String: Any],
                  let percent = statistics["Device Utilization %"] as? NSNumber else {
                continue
            }
            return min(1, max(0, percent.doubleValue / 100))
        }
        return nil
    }

    /// `nil` when the group has no readable process: absence of a sample, not a zero.
    private func gameFootprint(processGroup: pid_t) -> UInt64? {
        var pids = [pid_t](repeating: 0, count: 128)
        var pidCount: Int
        while true {
            let capacity = pids.count * MemoryLayout<pid_t>.stride
            pidCount = pids.withUnsafeMutableBufferPointer { buffer in
                Int(proc_listpgrppids(processGroup, buffer.baseAddress, Int32(capacity)))
            }
            if pidCount < pids.count { break }
            pids = [pid_t](repeating: 0, count: pids.count * 2)
        }
        guard pidCount > 0 else { return nil }
        var bytes: UInt64 = 0
        var readable = false
        for pid in pids.prefix(pidCount) where pid > 0 {
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) { pointer in
                // libproc declares the buffer as void **; the bytes written are still rusage_info_v4.
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            if result == 0 {
                bytes += usage.ri_phys_footprint
                readable = true
            }
        }
        return readable ? bytes : nil
    }
}
