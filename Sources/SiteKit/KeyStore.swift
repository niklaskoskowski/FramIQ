import Foundation
import Security

public enum KeyStoreError: LocalizedError, Equatable {
    /// macOS only hands the keys over after asking the user.
    case locked
    case missing
    case system(OSStatus)
    public var errorDescription: String? {
        switch self {
        case .locked: "macOS muss den Zugriff auf den Schlüsselbund noch erlauben."
        case .missing: "Die Zugangsdaten fehlen im Schlüsselbund. Trenne die Verbindung und verbinde den Webserver neu."
        case .system(let status): SecCopyErrorMessageString(status, nil) as String? ?? "Der Schlüsselbund meldet den Fehler \(status)."
        }
    }
}

/// Keys and passwords of the web servers in the keychain.
///
/// macOS ties an entry to the exact build that wrote it: a newer build can neither read nor delete it without asking.
/// So every change writes a new entry, the newest one counts, and before an update the old build passes the keys on.
public struct KeyStore: Sendable {
    private let service: String
    /// One at a time and never on the main thread, because reading may wait for the user.
    private static let queue = DispatchQueue(label: "io.github.niklaskoskowski.framiq.keys")

    public init(service: String = "io.github.niklaskoskowski.framiq.webserver") { self.service = service }

    /// - Parameter asking: Whether macOS may ask the user. Otherwise this throws `KeyStoreError.locked`.
    public func keys(_ id: String, asking: Bool) async throws -> SiteKeys {
        try await onQueue {
            guard let newest = entries(id).last else { throw KeyStoreError.missing }
            if let keys = try? read(newest, asking: false) { return keys }
            guard asking else { throw KeyStoreError.locked }
            let keys = try read(newest, asking: true)
            // From now on the entry belongs to this build.
            try? write(keys, id, label: nil)
            return keys
        }
    }

    public func save(_ keys: SiteKeys, _ id: String, name: String) async throws {
        try await onQueue { try write(keys, id, label: name) }
    }

    public func remove(_ id: String) async {
        try? await onQueue { discard(entries(id)) }
    }

    // MARK: Updates

    private struct Parcel: Codable { var id: String; var name: String; var keys: SiteKeys }
    private static let argument = "--receive-keys"

    /// Lets a newer build of this app write its own entries. Keys it does not confirm stay where they are.
    public func handOver(_ sites: [Site], to app: URL) async {
        try? await onQueue {
            let parcels = sites.compactMap { site in
                entries(site.id).last.flatMap { try? read($0, asking: false) }.map { Parcel(id: site.id, name: site.name, keys: $0) }
            }
            guard !parcels.isEmpty else { return }
            let old = parcels.flatMap { entries($0.id) }
            let receiver = Process(), input = Pipe()
            receiver.executableURL = app
            receiver.arguments = [Self.argument, service]
            receiver.standardInput = input
            receiver.standardOutput = FileHandle.nullDevice
            receiver.standardError = FileHandle.nullDevice
            let finished = DispatchSemaphore(value: 0)
            receiver.terminationHandler = { _ in finished.signal() }
            try receiver.run()
            try? input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(parcels))
            try? input.fileHandleForWriting.close()
            guard finished.wait(timeout: .now() + 15) == .success else { return receiver.terminate() }
            if receiver.terminationStatus == 0 { discard(old) }
        }
    }

    /// The other end of `handOver`. Call this first thing at launch; it ends the process if it was only started for the keys.
    public static func receiveIfAsked() {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, arguments[1] == argument else { return }
        let store = KeyStore(service: arguments[2])
        guard let data = try? FileHandle.standardInput.readToEnd(), let parcels = try? JSONDecoder().decode([Parcel].self, from: data) else { exit(1) }
        for parcel in parcels where (try? store.write(parcel.keys, parcel.id, label: parcel.name, replacing: false)) == nil { exit(1) }
        exit(0)
    }

    // MARK: Entries

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in Self.queue.async { done.resume(with: Result { try work() }) } }
    }

    private func query(_ account: String? = nil) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service]
        if let account { query[kSecAttrAccount] = account }
        return query
    }

    /// Oldest first. Reading only the names never asks the user.
    private func entries(_ id: String) -> [String] {
        var found: CFTypeRef?
        SecItemCopyMatching(query().merging([kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]) { $1 } as CFDictionary, &found)
        func age(_ account: String) -> Int { Int(account.dropFirst(id.count + 1)) ?? 0 }
        return (found as? [[CFString: Any]] ?? []).compactMap { $0[kSecAttrAccount] as? String }
            .filter { $0 == id || $0.hasPrefix(id + " ") }.sorted { age($0) < age($1) }
    }

    private func read(_ account: String, asking: Bool) throws -> SiteKeys {
        var found: CFTypeRef?
        let query = query(account).merging([kSecReturnData: true]) { $1 } as CFDictionary
        let status = asking ? SecItemCopyMatching(query, &found) : Self.quietly { SecItemCopyMatching(query, &found) }
        guard status == errSecSuccess, let data = found as? Data else { throw KeyStoreError.system(status) }
        return try JSONDecoder().decode(SiteKeys.self, from: data)
    }

    /// Adds before it removes, so the keys are never gone.
    private func write(_ keys: SiteKeys, _ id: String, label: String?, replacing: Bool = true) throws {
        let old = entries(id), account = "\(id) \(Int(Date.now.timeIntervalSince1970 * 1000))"
        var item = query(account)
        item[kSecValueData] = try JSONEncoder().encode(keys)
        item[kSecAttrLabel] = label.map { "FramIQ \($0)" } ?? "FramIQ"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyStoreError.system(status) }
        guard (try? read(account, asking: false)) == keys else { discard([account]); throw KeyStoreError.locked }
        if replacing { discard(old) }
    }

    /// An entry of another build cannot be deleted without asking, but it can be emptied.
    private func discard(_ accounts: [String]) {
        for account in accounts {
            Self.quietly {
                if SecItemDelete(query(account) as CFDictionary) != errSecSuccess {
                    SecItemUpdate(query(account) as CFDictionary, [kSecValueData: Data()] as CFDictionary)
                }
            }
        }
    }

    /// Only called on `queue`, because the switch counts for the whole process. It is deprecated, but nothing else works for this keychain.
    @discardableResult private static func quietly<T>(_ work: () -> T) -> T {
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        return work()
    }
}
