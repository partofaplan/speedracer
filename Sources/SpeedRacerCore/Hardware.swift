import Foundation
import IOKit
import Metal

/// What this Mac has to run models with.
public struct HardwareProfile: Codable, Equatable, Sendable {
    /// For example "Apple M3 Pro".
    public var chipName: String
    public var isAppleSilicon: Bool
    public var totalMemoryBytes: Int64
    public var performanceCores: Int
    public var efficiencyCores: Int
    public var gpuCores: Int?
    /// How much memory Metal recommends one process keep on the GPU. On Apple Silicon
    /// this is the practical ceiling for a fully GPU-offloaded model.
    public var gpuWorkingSetBytes: Int64?

    public init(
        chipName: String, isAppleSilicon: Bool, totalMemoryBytes: Int64,
        performanceCores: Int, efficiencyCores: Int, gpuCores: Int?, gpuWorkingSetBytes: Int64?
    ) {
        self.chipName = chipName
        self.isAppleSilicon = isAppleSilicon
        self.totalMemoryBytes = totalMemoryBytes
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.gpuCores = gpuCores
        self.gpuWorkingSetBytes = gpuWorkingSetBytes
    }

    /// Memory a model can use without starving macOS and other apps.
    public var modelBudgetBytes: Int64 {
        let reserve = max(Int64(3) << 30, Int64(Double(totalMemoryBytes) * 0.12))
        let afterReserve = max(totalMemoryBytes - reserve, totalMemoryBytes / 2)
        if let gpu = gpuWorkingSetBytes, gpu > 0 { return min(gpu, afterReserve) }
        // No Metal figure: Apple Silicon defaults to roughly two thirds of RAM.
        return min(Int64(Double(totalMemoryBytes) * 0.66), afterReserve)
    }

    public var summary: String {
        var parts = [chipName, "\(ByteFormat.memory(totalMemoryBytes)) memory"]
        if let gpuCores { parts.append("\(gpuCores)-core GPU") }
        return parts.joined(separator: " · ")
    }

    public static func detect() -> HardwareProfile {
        let brand = Sysctl.string("machdep.cpu.brand_string") ?? "Unknown CPU"
        let arm = (Sysctl.int("hw.optional.arm64") ?? 0) == 1
        let total = Sysctl.int("hw.memsize") ?? Int64(ProcessInfo.processInfo.physicalMemory)
        let allCores = Sysctl.int("hw.physicalcpu") ?? Int64(ProcessInfo.processInfo.processorCount)
        let pCores = Sysctl.int("hw.perflevel0.physicalcpu") ?? allCores
        let eCores = Sysctl.int("hw.perflevel1.physicalcpu") ?? 0
        let workingSet = MTLCreateSystemDefaultDevice().map { Int64($0.recommendedMaxWorkingSetSize) }
        return HardwareProfile(
            chipName: brand,
            isAppleSilicon: arm,
            totalMemoryBytes: total,
            performanceCores: Int(pCores),
            efficiencyCores: Int(eCores),
            gpuCores: arm ? appleGPUCoreCount() : nil,
            gpuWorkingSetBytes: arm ? workingSet : nil
        )
    }

    private static func appleGPUCoreCount() -> Int? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"), &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }
        var result: Int?
        while case let service = IOIteratorNext(iterator), service != 0 {
            if result == nil,
               let value = IORegistryEntryCreateCFProperty(service, "gpu-core-count" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber {
                result = value.intValue
            }
            IOObjectRelease(service)
        }
        return result
    }
}

enum Sysctl {
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    static func int(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        // 4-byte sysctls fill only the low half, which is the right value on little-endian.
        return value
    }
}

public enum ByteFormat {
    public static let gib = Double(1 << 30)

    /// "4.9 GB". Decimal gigabytes, like Finder and the model hubs, used for every size the app
    /// compares or adds up: downloads, memory needs and the memory budget.
    public static func gigabytes(_ bytes: Int64, decimals: Int = 1) -> String {
        let gb = Double(bytes) / 1_000_000_000
        if gb < 1, decimals > 0 { return String(format: "%.0f MB", Double(bytes) / 1_000_000) }
        return String(format: "%.\(decimals)f GB", gb)
    }

    /// "812 bytes", "34 KB", "2.4 MB", "1.3 GB": an ordinary file's size, in decimal units like Finder.
    public static func fileSize(_ bytes: Int64) -> String {
        switch bytes {
        case ..<1_000: return bytes == 1 ? "1 byte" : "\(bytes) bytes"
        case ..<1_000_000: return String(format: "%.0f KB", Double(bytes) / 1_000)
        case ..<1_000_000_000: return String(format: "%.1f MB", Double(bytes) / 1_000_000)
        default: return String(format: "%.1f GB", Double(bytes) / 1_000_000_000)
        }
    }

    /// Installed RAM the way macOS states it: a "36 GB" Mac has 36 binary gigabytes.
    /// Only for naming the machine; sizes that are compared use `gigabytes`.
    public static func memory(_ bytes: Int64) -> String {
        let value = Double(bytes) / gib
        return value >= 10 || value == value.rounded() ? String(format: "%.0f GB", value) : String(format: "%.1f GB", value)
    }
}
