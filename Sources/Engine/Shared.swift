import Synchronization

final class Counter: Sendable {
    private let value: Mutex<Int>
    init(_ start: Int) { value = Mutex(start) }
    func increment() -> Int { value.withLock { $0 += 1; return $0 } }
    func decrement() -> Int { value.withLock { $0 -= 1; return $0 } }
}

final class Collector<Value: Sendable>: Sendable {
    private let storage = Mutex<[Value]>([])
    func append(_ value: Value) { storage.withLock { $0.append(value) } }
    var values: [Value] { storage.withLock { $0 } }
}
