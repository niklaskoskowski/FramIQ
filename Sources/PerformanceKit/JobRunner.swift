import Foundation

/// Runs work in parallel, adapts to the system while running and keeps the Mac awake meanwhile.
public enum JobRunner {
    public static func run<Item: Sendable>(
        _ items: [Item], reason: String,
        limit: @escaping @Sendable () -> Int,
        work: @escaping @Sendable (Item) async -> Void
    ) async {
        guard !items.isEmpty else { return }
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        defer { ProcessInfo.processInfo.endActivity(activity) }

        await withTaskGroup(of: Void.self) { group in
            var running = 0
            var next = items.startIndex
            while !Task.isCancelled, next < items.endIndex || running > 0 {
                let allowed = limit()
                if next < items.endIndex, running < allowed {
                    let item = items[next]
                    next += 1
                    running += 1
                    group.addTask(priority: .utility) { await work(item) }
                } else if running > 0 {
                    await group.next()
                    running -= 1
                } else {
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    /// Standard limit for background jobs on this Mac.
    public static func backgroundLimit(base: Int = PerformanceTier.current.parallelRAWs, mode: PowerMode) -> @Sendable () -> Int {
        {
            let monitor = SystemMonitor.shared
            let limit = Throttle.concurrency(base: base, mode: mode, signals: monitor.signals)
            return monitor.userIsBusy ? min(limit, 1) : limit
        }
    }
}
