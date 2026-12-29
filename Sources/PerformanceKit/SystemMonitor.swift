import Foundation
import IOKit.ps
import Synchronization

/// Current load of the Mac, readable from any thread.
public final class SystemMonitor: Sendable {
    public static let shared = SystemMonitor()
    private let memory = Mutex(MemoryPressure.normal)
    private let lastInteraction = Mutex(ContinuousClock.Instant?.none)
    private let source: any DispatchSourceMemoryPressure

    private init() {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let event = source.data
            memory.withLock { $0 = event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal }
        }
        source.activate()
    }

    public var signals: SystemSignals {
        let info = ProcessInfo.processInfo
        return SystemSignals(thermalState: info.thermalState, memory: memory.withLock(\.self),
                             onBattery: Self.isOnBattery, lowPower: info.isLowPowerModeEnabled)
    }

    /// Call while the user edits; background jobs then hold back briefly.
    public func noteInteraction() { lastInteraction.withLock { $0 = .now } }
    public var userIsBusy: Bool { lastInteraction.withLock { $0.map { $0.duration(to: .now) < .milliseconds(400) } ?? false } }

    private static var isOnBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return false }
        return type == kIOPMBatteryPowerKey
    }
}
