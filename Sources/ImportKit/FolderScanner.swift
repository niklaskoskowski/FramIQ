import Foundation
import FramIQCore
import UniformTypeIdentifiers

public enum FileKind: Sendable {
    case raw, image

    private static let imageExtensions: Set = ["jpg", "jpeg", "heic", "heif", "hif", "png", "tif", "tiff"]
    /// Formats macOS may not know by type; no camera list, the decoder decides later.
    private static let rawExtensions: Set = [
        "3fr", "arw", "cr2", "cr3", "crw", "dng", "erf", "fff", "gpr", "iiq", "kdc", "mos", "mrw", "nef", "nrw",
        "orf", "pef", "raf", "raw", "rw2", "rwl", "sr2", "srf", "srw", "x3f",
    ]

    public init?(url: URL) {
        let ext = url.pathExtension.lowercased()
        if Self.imageExtensions.contains(ext) { self = .image }
        else if Self.rawExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .rawImage) == true { self = .raw }
        else { return nil }
    }
}

public enum FolderScanner {
    public struct Shot: Sendable, Hashable {
        public var rawPath: String?
        public var jpegPath: String?
        public init(rawPath: String? = nil, jpegPath: String? = nil) { self.rawPath = rawPath; self.jpegPath = jpegPath }
    }

    /// Finds photos below a folder and pairs RAW and JPEG with the same name in the same folder.
    public static func shots(in folder: URL) -> [Shot] {
        let root = folder.standardizedFileURL.resolvingSymlinksInPath().path
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var shots: [String: Shot] = [:]
        for case let file as URL in files {
            guard let kind = FileKind(url: file), (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            let path = String(file.resolvingSymlinksInPath().path.dropFirst(root.count).drop { $0 == "/" })
            let key = (path as NSString).deletingPathExtension.lowercased()
            switch kind {
            case .raw: shots[key, default: Shot()].rawPath = path
            case .image:
                // With several developed files of one shot, the JPEG wins.
                let isJPEG = ["jpg", "jpeg"].contains(file.pathExtension.lowercased())
                if isJPEG || shots[key]?.jpegPath == nil { shots[key, default: Shot()].jpegPath = path }
            }
        }
        return shots.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map(\.value)
    }
}
