import Foundation

public enum ProjectFileError: LocalizedError {
    case unreadable, tooNew, noPhotosHere
    public var errorDescription: String? {
        switch self {
        case .unreadable: "Die Projektdatei ist beschädigt."
        case .tooNew: "Die Projektdatei stammt aus einer neueren Version. Aktualisiere zuerst \(AppInfo.name)."
        case .noPhotosHere: "In diesem Ordner liegt keines der Fotos."
        }
    }
}

/// The portable project file: JSON with the project details, the photo list, all decisions and all edits.
/// With it and the photos the project can be rebuilt anywhere. Names and face data are left out on purpose.
public struct ProjectFile: Codable, Sendable {
    public struct Folder: Codable, Sendable {
        public var id: String
        public var path: String
        /// Relative to the project file, for when both move together.
        public var relativePath: String?
    }
    public struct Item: Codable, Sendable {
        public var photo: Photo
        public var decision: Decision?
        public var edit: Edit?
        public var caption: Caption?
    }
    public struct LUT: Codable, Sendable {
        public var record: LUTRecord
        public var cube: String
    }

    static let currentFormat = "framiq-project"
    static let currentVersion = 1

    public var format = currentFormat
    public var version = currentVersion
    public var name: String
    public var savedAt: Date
    public var projectPath: String
    public var info: ProjectInfo
    public var folders: [Folder]
    public var photos: [Item]
    public var luts: [LUT]
    /// Pictures for behind the subject, by file name.
    public var backdrops: [String: Data]?
}

// MARK: Reading and writing

extension ProjectFile {
    public init(contentsOf url: URL) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = try? Self.dates.parse(text) else { throw ProjectFileError.unreadable }
            return date
        }
        guard let data = try? Data(contentsOf: url) else { throw ProjectFileError.unreadable }
        struct Header: Decodable { var format: String; var version: Int }
        guard let header = try? decoder.decode(Header.self, from: data), header.format == Self.currentFormat else { throw ProjectFileError.unreadable }
        guard header.version <= Self.currentVersion else { throw ProjectFileError.tooNew }
        guard let file = try? decoder.decode(ProjectFile.self, from: data), file.isSafe else { throw ProjectFileError.unreadable }
        self = file
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            // The format cuts off instead of rounding.
            try container.encode(Self.dates.format(date.addingTimeInterval(0.0005)))
        }
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Fractions of a second matter: series are found by time.
    private static let dates = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// The file may come from someone else. IDs become file names and paths lead to files that can be trashed,
    /// so neither may point outside the project.
    private var isSafe: Bool {
        func isInside(_ path: String) -> Bool { !path.isEmpty && !path.hasPrefix("/") && !path.split(separator: "/").contains("..") }
        let folderIDs = Set(folders.map(\.id)), photoIDs = Set(photos.map(\.photo.id))
        let originals = Set(photos.filter { $0.photo.copyOf == nil }.map(\.photo.id))
        guard (backdrops ?? [:]).keys.allSatisfy(ProjectEngine.isBackdropName) else { return false }
        guard photos.allSatisfy({ $0.photo.copyOf.map(originals.contains) ?? true }) else { return false }
        return folderIDs.count == folders.count && photoIDs.count == photos.count && photos.allSatisfy { item in
            UUID(uuidString: item.photo.id) != nil && folderIDs.contains(item.photo.sourceID)
                && [item.photo.rawPath, item.photo.jpegPath].compactMap(\.self).allSatisfy(isInside) && !item.photo.primaryPath.isEmpty
                && item.decision.map { $0.photoID == item.photo.id } ?? true && item.edit.map { $0.photoID == item.photo.id } ?? true
                && item.caption.map { $0.photoID == item.photo.id } ?? true
        }
    }
}

extension ProjectEngine {
    public func projectFile(savedTo url: URL) throws -> ProjectFile {
        let snapshot = try store.snapshot()
        var info = snapshot.info
        info.recognizesPeople = false
        info.filePath = nil
        let names = snapshot.people.values.compactMap(\.name)
        /// Captions that mention someone stay in the project, because this file never contains names.
        func caption(_ id: String) -> Caption? {
            snapshot.captions[id].flatMap { $0.mentions(names) ? nil : $0 }
        }
        let used = Set(snapshot.edits.values.compactMap(\.adjustments.backdrop?.image)).filter(Self.isBackdropName)
        let backdrops = Dictionary(uniqueKeysWithValues: used.compactMap { name in (try? Data(contentsOf: store.backdropsURL.appending(path: name))).map { (name, $0) } })
        return ProjectFile(
            name: store.url.deletingPathExtension().lastPathComponent, savedAt: .now, projectPath: store.url.path, info: info,
            folders: snapshot.sources.values.sorted { $0.path < $1.path }.map {
                .init(id: $0.id, path: $0.path, relativePath: Self.relativePath(from: url.deletingLastPathComponent(), to: $0.url))
            },
            photos: snapshot.photos.map { .init(photo: $0, decision: snapshot.decisions[$0.id], edit: snapshot.edits[$0.id], caption: caption($0.id)) },
            luts: snapshot.luts.compactMap { record in
                (try? String(contentsOf: store.lutsURL.appending(path: record.fileName), encoding: .utf8)).map { .init(record: record, cube: $0) }
            },
            backdrops: backdrops.isEmpty ? nil : backdrops)
    }

    /// Writes the project file and remembers where it is.
    public func saveProjectFile(to url: URL) throws {
        try projectFile(savedTo: url).write(to: url)
        var info = try store.snapshot().info
        if info.filePath != url.path { info.filePath = url.path; try store.update(info) }
    }

    /// Rebuilds a project from its file. Folders that are not found have to be relinked.
    public static func restore(_ file: ProjectFile, from url: URL, to project: URL) throws -> ProjectEngine {
        guard !FileManager.default.fileExists(atPath: project.appending(path: "project.sqlite").path) else { throw CocoaError(.fileWriteFileExists) }
        let store = try ProjectStore.create(at: project), base = url.deletingLastPathComponent()
        var info = file.info
        info.filePath = url.path
        info.recognizesPeople = false
        let sources = file.folders.map { folder in
            let candidates = [URL(filePath: folder.path, directoryHint: .isDirectory)] + [folder.relativePath.map { base.appending(path: $0) }].compactMap(\.self)
            let paths = file.photos.filter { $0.photo.sourceID == folder.id }.map(\.photo.primaryPath)
            let match = candidates.first { candidate in paths.contains { FileManager.default.fileExists(atPath: candidate.appending(path: $0).path) } }
            return Source(id: folder.id, path: (match ?? candidates[0]).standardizedFileURL.path)
        }
        let luts = try file.luts.map { lut in
            var record = lut.record
            record.fileName = "\(UUID().uuidString).cube"
            let target = store.lutsURL.appending(path: record.fileName)
            try lut.cube.write(to: target, atomically: true, encoding: .utf8)
            _ = try ColorCube(contentsOf: target)
            return record
        }
        if let backdrops = file.backdrops, !backdrops.isEmpty {
            try FileManager.default.createDirectory(at: store.backdropsURL, withIntermediateDirectories: true)
            for (name, data) in backdrops { try data.write(to: store.backdropsURL.appending(path: name)) }
        }
        try store.restore(info: info, sources: sources, photos: file.photos.map(\.photo), decisions: file.photos.compactMap(\.decision),
                          edits: file.photos.compactMap(\.edit), luts: luts)
        try store.save(file.photos.compactMap(\.caption))
        return ProjectEngine(store: store)
    }

    static func relativePath(from folder: URL, to target: URL) -> String {
        let from = folder.standardizedFileURL.pathComponents, to = target.standardizedFileURL.pathComponents
        let shared = zip(from, to).prefix { $0 == $1 }.count
        return ([String](repeating: "..", count: from.count - shared) + to.dropFirst(shared)).joined(separator: "/")
    }

    // MARK: Finding moved photos

    public struct SourceStatus: Sendable, Identifiable, Hashable {
        public var source: Source
        public var total: Int
        public var found: Int
        public var id: String { source.id }
    }

    /// How many photos of each folder are where they should be.
    public func sourceStatus() throws -> [SourceStatus] {
        let snapshot = try store.snapshot(), photos = Dictionary(grouping: snapshot.photos, by: \.sourceID)
        return snapshot.sources.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }.map { source in
            let own = photos[source.id] ?? []
            return SourceStatus(source: source, total: own.count, found: own.count { FileManager.default.fileExists(atPath: source.url.appending(path: $0.primaryPath).path) })
        }
    }

    /// Points a folder to its new place. The chosen folder may also be a parent or a subfolder of the right one.
    @discardableResult
    public func relink(_ source: Source, near folder: URL) throws -> SourceStatus {
        let paths = try store.snapshot().photos.filter { $0.sourceID == source.id }.map(\.primaryPath)
        guard let match = SourceFinder.locate(paths, near: folder) else { throw ProjectFileError.noPhotosHere }
        try store.relink(source.id, to: match.folder)
        return SourceStatus(source: Source(id: source.id, path: match.folder.path), total: paths.count, found: match.found)
    }
}
