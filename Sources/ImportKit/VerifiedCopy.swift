import CryptoKit
import Foundation

public enum VerifiedCopy {
    public static func checksum(_ url: URL) throws -> SHA256Digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 4 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize()
    }

    /// Copies a file and confirms the copy by checksum. Existing files are never overwritten:
    /// an identical one is reused, otherwise the copy gets a numbered name.
    @discardableResult
    public static func copy(_ source: URL, to folder: URL, name: String? = nil) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let expected = try checksum(source)
        let name = name ?? source.lastPathComponent
        var target = folder.appending(path: name)
        var number = 1
        while files.fileExists(atPath: target.path) {
            if try checksum(target) == expected { return target }
            number += 1
            let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            target = folder.appending(path: "\(base)-\(number)" + (ext.isEmpty ? "" : ".\(ext)"))
        }
        // The final name appears only after the check, so an aborted copy never looks complete.
        let partial = folder.appending(path: ".\(UUID().uuidString).partial")
        do {
            try files.copyItem(at: source, to: partial)
            guard try checksum(partial) == expected else { throw ImportError.checksumMismatch(name) }
            try files.moveItem(at: partial, to: target)
        } catch {
            try? files.removeItem(at: partial)
            throw error
        }
        return target
    }
}
