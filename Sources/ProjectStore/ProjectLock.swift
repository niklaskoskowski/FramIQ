import Foundation
import SystemConfiguration

/// A project may be open in one place at a time. The lock names the Mac and process holding it.
struct ProjectLock: Codable {
    /// Hardware ID. The network name is no use here, it changes with the network.
    var machine: String
    var name: String
    var process: Int32

    private static var own: ProjectLock {
        var id = [UInt8](repeating: 0, count: 16), timeout = timespec(tv_sec: 1, tv_nsec: 0)
        gethostuuid(&id, &timeout)
        return ProjectLock(machine: id.map { String(format: "%02x", $0) }.joined(),
                           name: SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac", process: getpid())
    }

    static func acquire(at url: URL, force: Bool) throws {
        let own = own
        if !force, let data = try? Data(contentsOf: url), let other = try? JSONDecoder().decode(ProjectLock.self, from: data) {
            let sameMac = other.machine == own.machine
            let alive = !sameMac || (other.process != own.process && kill(other.process, 0) == 0)
            if alive { throw ProjectError.locked(host: other.name) }
        }
        try JSONEncoder().encode(own).write(to: url, options: .atomic)
    }

    static func release(at url: URL) {
        guard let data = try? Data(contentsOf: url), let lock = try? JSONDecoder().decode(ProjectLock.self, from: data),
              lock.process == getpid(), lock.machine == own.machine else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

public enum ProjectError: LocalizedError, Equatable {
    case locked(host: String)
    case notAProject
    public var errorDescription: String? {
        switch self {
        case .locked(let host): "Das Projekt ist bereits auf „\(host)“ geöffnet."
        case .notAProject: "Dieser Ordner ist kein Projekt."
        }
    }
}
