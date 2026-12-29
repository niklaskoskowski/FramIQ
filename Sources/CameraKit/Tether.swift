import Foundation
import Observation

public enum CameraError: LocalizedError, Equatable {
    case cannotTrigger, disconnected
    public var errorDescription: String? {
        switch self {
        case .cannotTrigger: "Diese Kamera lässt sich nicht vom Mac auslösen. Löse an der Kamera aus, die Fotos kommen trotzdem an."
        case .disconnected: "Die Verbindung zur Kamera wurde getrennt."
        }
    }
}

/// A file on a connected camera.
@MainActor public protocol CameraFile: AnyObject {
    var name: String { get }
    func download(to folder: URL) async throws -> URL
}

public enum CameraEvent {
    /// Everything that was on the card before is known. From now on `files` are new.
    case ready
    case files([any CameraFile])
    /// The camera or phone is locked, or it is usable again.
    case locked(Bool)
    case closed((any Error)?)
}

@MainActor public protocol Camera: AnyObject {
    var id: String { get }
    var name: String { get }
    /// 0…100.
    var battery: Int? { get }
    func open(_ onEvent: @escaping @MainActor (CameraEvent) -> Void)
    func trigger() async throws
    func close()
}

/// Brings every photo taken from now on from a connected camera into a folder. Nothing on the camera is changed or deleted.
@MainActor @Observable
public final class Tether {
    public enum State: Equatable { case connecting, locked, ready, closed }
    public private(set) var state = State.connecting
    public private(set) var isLoading = false
    public private(set) var canTrigger = true
    /// Names of files that did not arrive.
    public private(set) var failures: [String] = []
    public let folder: URL
    public var name: String { camera.name }
    public var battery: Int? { camera.battery }

    private let camera: any Camera
    private let accepts: (String) -> Bool
    @ObservationIgnored private var queue: [any CameraFile] = []
    @ObservationIgnored private var names: [String: String] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let onEnd: (Tether, (any Error)?) -> Void

    /// - Parameters:
    ///   - accepts: whether a file with this name is a photo.
    ///   - onEnd: called when the camera is gone without `disconnect`.
    public init(_ camera: any Camera, folder: URL, accepts: @escaping (String) -> Bool, onEnd: @escaping (Tether, (any Error)?) -> Void = { _, _ in }) {
        (self.camera, self.folder, self.accepts, self.onEnd) = (camera, folder, accepts, onEnd)
        camera.open { [weak self] in self?.receive($0) }
    }

    public func disconnect() {
        guard state != .closed else { return }
        state = .closed
        camera.close()
    }

    public func trigger() async throws {
        guard state == .ready else { return }
        do { try await camera.trigger() } catch {
            if error as? CameraError == .cannotTrigger { canTrigger = false }
            throw error
        }
    }

    private func receive(_ event: CameraEvent) {
        guard state != .closed else { return }
        switch event {
        case .ready: state = .ready
        case .locked(let isLocked): if state != .ready || isLocked { state = isLocked ? .locked : .connecting }
        case .files(let files):
            guard state == .ready else { return }
            queue += files.filter { accepts($0.name) }
            load()
        case .closed(let error):
            state = .closed
            onEnd(self, error)
        }
    }

    /// One after the other: cameras answer only one request at a time.
    private func load() {
        guard task == nil, !queue.isEmpty else { return }
        isLoading = true
        task = Task {
            // Hidden until it is complete, so nobody opens half a photo.
            let inbox = folder.appending(path: ".framiq-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: inbox) }
            while !queue.isEmpty {
                let file = queue.removeFirst()
                for attempt in 1...3 {
                    do {
                        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
                        try move(try await file.download(to: inbox), named: file.name)
                        break
                    } catch {
                        if attempt == 3 || state == .closed { failures.append(file.name); break }
                        try? await Task.sleep(for: .milliseconds(300 * attempt))
                    }
                }
            }
            task = nil
            isLoading = false
        }
    }

    /// Cameras start counting again at some point. An existing photo is never replaced, and RAW and JPEG keep a common name.
    private func move(_ file: URL, named original: String) throws {
        let name = (original as NSString).lastPathComponent, base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        func target(_ base: String) -> URL { folder.appending(path: ext.isEmpty ? base : "\(base).\(ext)") }
        if let known = names[base], !FileManager.default.fileExists(atPath: target(known).path) {
            try FileManager.default.moveItem(at: file, to: target(known))
            return
        }
        let used = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path).map { ($0 as NSString).deletingPathExtension.lowercased() })
        var new = base, number = 2
        while used.contains(new.lowercased()) { new = "\(base)-\(number)"; number += 1 }
        try FileManager.default.moveItem(at: file, to: target(new))
        names[base] = new
    }
}

/// Commands of the Picture Transfer Protocol that all cameras share.
enum PTP {
    static let initiateCapture: UInt16 = 0x100E, ok: UInt16 = 0x2001

    /// Length, type 1 for a command, code, transaction and parameters, all with the lowest byte first.
    static func command(_ code: UInt16, transaction: UInt32, _ parameters: [UInt32] = []) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        append(UInt32(12 + parameters.count * 4)); append(UInt16(1)); append(code); append(transaction)
        for parameter in parameters { append(parameter) }
        return data
    }

    static func code(of response: Data) -> UInt16? {
        let bytes = [UInt8](response)
        return bytes.count >= 8 ? UInt16(bytes[6]) | UInt16(bytes[7]) << 8 : nil
    }
}
