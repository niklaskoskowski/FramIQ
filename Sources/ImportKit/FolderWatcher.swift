import CoreServices
import Foundation

/// Reports when something changes in folders or below them. Stops when it is released.
public final class FolderWatcher: @unchecked Sendable {
    private final class Receiver: Sendable {
        let onChange: @Sendable () -> Void
        init(_ onChange: @escaping @Sendable () -> Void) { self.onChange = onChange }
    }
    private let stream: FSEventStreamRef

    public init?(_ folders: [URL], onChange: @escaping @Sendable () -> Void) {
        let receiver = Unmanaged.passRetained(Receiver(onChange))
        var context = FSEventStreamContext(version: 0, info: receiver.toOpaque(), retain: nil, release: { Unmanaged<Receiver>.fromOpaque($0!).release() }, copyDescription: nil)
        // Several files that arrive together are reported once.
        guard !folders.isEmpty, let stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in Unmanaged<Receiver>.fromOpaque(info!).takeUnretainedValue().onChange() }, &context,
                                                                folders.map(\.path) as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .global(qos: .utility))
        FSEventStreamStart(stream)
    }

    deinit { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
}
