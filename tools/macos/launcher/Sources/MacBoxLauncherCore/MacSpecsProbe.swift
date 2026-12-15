import Darwin
import Foundation
import IOKit
import Metal

public enum MacSpecsProbe {
    public static func current() -> MacSpecs {
        let device = MTLCreateSystemDefaultDevice()
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        return MacSpecs(
            chipName: sysctlString("machdep.cpu.brand_string"),
            performanceCores: Int(sysctlUInt64("hw.perflevel0.physicalcpu")),
            efficiencyCores: Int(sysctlUInt64("hw.perflevel1.physicalcpu")),
            gpuCores: gpuCoreCount(),
            unifiedMemoryBytes: sysctlUInt64("hw.memsize"),
            gpuWorkingSetLimitBytes: UInt64(device?.recommendedMaxWorkingSetSize ?? 0),
            hardwareRayTracing: device?.supportsFamily(.apple9) ?? false,
            osVersion: "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)"
        )
    }

    private static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "" }
        let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
        return String(decoding: bytes[..<end].map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func sysctlUInt64(_ name: String) -> UInt64 {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.stride
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return 0 }
        return value
    }

    private static func gpuCoreCount() -> Int? {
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
            if let value = IORegistryEntryCreateCFProperty(entry, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
               let number = value as? NSNumber {
                return number.intValue
            }
        }
        return nil
    }
}
