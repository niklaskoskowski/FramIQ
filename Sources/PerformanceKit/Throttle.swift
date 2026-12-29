import Foundation

public enum PowerMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto, quiet, maximum
    public var id: String { rawValue }
}

/// Start values per memory size. More than 48 GB uses the largest tier.
public struct PerformanceTier: Sendable, Hashable {
    public var parallelRAWs: Int
    public var previewCacheBytes: Int

    public init(physicalMemory: UInt64) {
        let gigabyte = 1 << 30
        switch physicalMemory / UInt64(gigabyte) {
        case ..<32: (parallelRAWs, previewCacheBytes) = (2, gigabyte)
        case ..<48: (parallelRAWs, previewCacheBytes) = (4, 4 * gigabyte)
        default: (parallelRAWs, previewCacheBytes) = (6, 8 * gigabyte)
        }
    }
    public static let current = PerformanceTier(physicalMemory: ProcessInfo.processInfo.physicalMemory)
}

public enum MemoryPressure: Int, Sendable, Comparable {
    case normal, warning, critical
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public struct SystemSignals: Sendable {
    public var thermalState: ProcessInfo.ThermalState
    public var memory: MemoryPressure
    public var onBattery: Bool
    public var lowPower: Bool
    public init(thermalState: ProcessInfo.ThermalState = .nominal, memory: MemoryPressure = .normal,
                onBattery: Bool = false, lowPower: Bool = false) {
        self.thermalState = thermalState; self.memory = memory; self.onBattery = onBattery; self.lowPower = lowPower
    }
}

public enum Throttle {
    /// How many background items may run at once. 0 pauses the job.
    public static func concurrency(base: Int, mode: PowerMode, signals: SystemSignals) -> Int {
        // Heat and memory are hard limits in every mode.
        if signals.thermalState == .critical { return 0 }
        if signals.memory == .critical { return 1 }
        var limit = Double(base)
        if mode == .quiet { limit /= 2 }
        if mode != .maximum, signals.onBattery || signals.lowPower { limit /= 2 }
        if signals.thermalState == .serious { limit /= 2 }
        if signals.memory == .warning { limit /= 2 }
        return max(1, Int(limit))
    }
}
