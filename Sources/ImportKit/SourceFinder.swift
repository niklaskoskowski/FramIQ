import Foundation

/// Finds the photos of a project again after their folder was moved or renamed.
public enum SourceFinder {
    public struct Match: Sendable, Equatable {
        public var folder: URL
        public var found: Int
    }

    /// - Parameter paths: file paths relative to the folder being looked for.
    /// - Returns: the folder that contains the most of them. `folder` may also be a parent or a subfolder of it.
    public static func locate(_ paths: [String], near folder: URL) -> Match? {
        guard !paths.isEmpty else { return nil }
        func count(_ root: URL) -> Int { paths.count { FileManager.default.fileExists(atPath: root.appending(path: $0).path) } }
        var candidates = [folder]
        // The user may have picked a subfolder …
        for _ in 0..<3 { candidates.append(candidates.last!.deletingLastPathComponent()) }
        // … or a folder further up.
        let direct = count(folder)
        if direct < paths.count { candidates += roots(of: paths, below: folder) }

        var best = Match(folder: folder, found: direct)
        for candidate in candidates.dropFirst() where best.found < paths.count {
            let found = count(candidate)
            if found > best.found { best = Match(folder: candidate.standardizedFileURL, found: found) }
        }
        return best.found > 0 ? best : nil
    }

    private static func roots(of paths: [String], below folder: URL) -> [URL] {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let wanted = Dictionary(grouping: paths) { ($0 as NSString).lastPathComponent }
        var votes: [String: Int] = [:]
        for case let file as URL in files {
            for path in wanted[file.lastPathComponent] ?? [] where file.path.hasSuffix("/" + path) {
                votes[String(file.path.dropLast(path.count + 1)), default: 0] += 1
            }
        }
        return votes.sorted { $0.value > $1.value }.prefix(5).map { URL(filePath: $0.key, directoryHint: .isDirectory) }
    }
}
