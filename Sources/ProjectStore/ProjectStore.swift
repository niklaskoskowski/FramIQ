import Foundation
import FramIQCore
import GRDB

/// One project: a folder with a database, previews and LUTs. Originals are only referenced.
public final class ProjectStore: Sendable {
    public let url: URL
    private let db: DatabaseQueue

    public var previewsURL: URL { url.appending(path: "previews", directoryHint: .isDirectory) }
    public var lutsURL: URL { url.appending(path: "luts", directoryHint: .isDirectory) }
    private var lockURL: URL { url.appending(path: "project.lock") }

    public static func create(at url: URL) throws -> ProjectStore {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return try ProjectStore(url: url, force: false)
    }

    /// `force` takes over a project that another Mac left locked.
    public static func open(at url: URL, force: Bool = false) throws -> ProjectStore {
        guard FileManager.default.fileExists(atPath: url.appending(path: "project.sqlite").path) else { throw ProjectError.notAProject }
        return try ProjectStore(url: url, force: force)
    }

    private init(url: URL, force: Bool) throws {
        self.url = url
        try ProjectLock.acquire(at: url.appending(path: "project.lock"), force: force)
        do {
            let file = url.appending(path: "project.sqlite")
            let isNew = !FileManager.default.fileExists(atPath: file.path)
            db = try DatabaseQueue(path: file.path)
            for folder in ["previews", "luts", "backups"] {
                try FileManager.default.createDirectory(at: url.appending(path: folder), withIntermediateDirectories: true)
            }
            if !isNew { try Self.backUp(db, to: url.appending(path: "backups")) }
            try Self.migrator.migrate(db)
        } catch {
            ProjectLock.release(at: url.appending(path: "project.lock"))
            throw error
        }
    }

    deinit { ProjectLock.release(at: lockURL) }

    /// Copies the database before anything changes and keeps the five newest copies.
    private static func backUp(_ db: DatabaseQueue, to folder: URL) throws {
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)", timeZone: .gmt, calendar: .init(identifier: .gregorian)))
        let target = folder.appending(path: "\(stamp).sqlite")
        if !FileManager.default.fileExists(atPath: target.path) {
            try db.backup(to: DatabaseQueue(path: target.path))
        }
        let old = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sqlite" }.sorted { $0.lastPathComponent > $1.lastPathComponent }.dropFirst(5)
        for file in old { try FileManager.default.removeItem(at: file) }
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1") { db in
            try db.create(table: "sources") { t in
                t.primaryKey("id", .text)
                t.column("path", .text).notNull().unique()
            }
            try db.create(table: "photos") { t in
                t.primaryKey("id", .text)
                t.belongsTo("source", inTable: "sources", onDelete: .cascade).notNull()
                t.column("rawPath", .text)
                t.column("jpegPath", .text)
                t.column("capturedAt", .datetime).indexed()
                for name in ["cameraMake", "cameraModel", "lens", "rawDecoder"] { t.column(name, .text) }
                for name in ["iso", "aperture", "shutter", "focalLength"] { t.column(name, .double) }
                t.column("width", .integer).notNull()
                t.column("height", .integer).notNull()
            }
            func perPhoto(_ name: String, _ body: (TableDefinition) -> Void) throws {
                try db.create(table: name) { t in
                    t.primaryKey("photoID", .text).references("photos", onDelete: .cascade)
                    body(t)
                }
            }
            try perPhoto("scores") { t in
                t.column("modelVersion", .text).notNull()
                for name in ["aesthetics", "sharpness", "exposure", "faceQuality", "eyesOpen"] { t.column(name, .double) }
                t.column("mainFaceCount", .integer).notNull()
                for name in ["clippedHighlights", "clippedShadows", "focusX", "focusY"] { t.column(name, .double).notNull() }
                t.column("isUtility", .boolean).notNull()
                t.column("imageHash", .integer)
            }
            try perPhoto("embeddings") { t in
                t.column("modelVersion", .text).notNull()
                t.column("vector", .blob).notNull()
            }
            try perPhoto("decisions") { t in
                t.column("verdict", .text).notNull()
                t.column("stars", .integer).notNull()
                t.column("byUser", .boolean).notNull()
                t.column("reason", .text)
            }
            try perPhoto("edits") { t in
                t.column("adjustments", .jsonText).notNull()
                t.column("finished", .boolean).notNull()
            }
            try db.create(table: "faces") { t in
                t.primaryKey("id", .text)
                t.column("photoID", .text).notNull().indexed().references("photos", onDelete: .cascade)
                for name in ["x", "y", "width", "height"] { t.column(name, .double).notNull() }
                for name in ["captureQuality", "eyesOpen", "sharpness"] { t.column(name, .double) }
                t.column("isMain", .boolean).notNull()
            }
            try db.create(table: "groups") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("photoIDs", .jsonText).notNull()
            }
            try db.create(table: "luts") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("fileName", .text).notNull()
                t.column("input", .text).notNull()
            }
            try db.create(table: "jobs") { t in
                t.column("photoID", .text).notNull().references("photos", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("state", .text).notNull()
                t.column("message", .text)
                t.primaryKey(["photoID", "kind"])
            }
            try db.create(table: "history") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("label", .text).notNull()
                t.column("undone", .boolean).notNull()
                t.column("decisions", .jsonText).notNull()
                t.column("edits", .jsonText).notNull()
            }
        }
        return migrator
    }

    // MARK: Reading

    /// Everything the interface needs, read in one consistent snapshot.
    public struct Snapshot: Sendable {
        public var sources: [String: Source] = [:]
        public var photos: [Photo] = []
        public var scores: [String: Scores] = [:]
        public var faces: [String: [Face]] = [:]
        public var decisions: [String: Decision] = [:]
        public var edits: [String: Edit] = [:]
        public var groups: [PhotoGroup] = []
        public var luts: [LUTRecord] = []
        public var failures: [JobRecord] = []
        public var undoLabel: String?
        public var redoLabel: String?
        public init() {}
    }

    public func snapshot() throws -> Snapshot {
        try db.read { db in
            var s = Snapshot()
            s.sources = Dictionary(uniqueKeysWithValues: try Source.fetchAll(db).map { ($0.id, $0) })
            s.photos = try Photo.order(Column("capturedAt").ascNullsLast, Column("id")).fetchAll(db)
            s.scores = Dictionary(uniqueKeysWithValues: try Scores.fetchAll(db).map { ($0.photoID, $0) })
            s.faces = Dictionary(grouping: try Face.order(Column("x")).fetchAll(db), by: \.photoID)
            s.decisions = Dictionary(uniqueKeysWithValues: try Decision.fetchAll(db).map { ($0.photoID, $0) })
            s.edits = Dictionary(uniqueKeysWithValues: try Edit.fetchAll(db).map { ($0.photoID, $0) })
            s.groups = try PhotoGroup.order(Column.rowID).fetchAll(db)
            s.luts = try LUTRecord.order(Column("name")).fetchAll(db)
            s.failures = try JobRecord.filter(Column("state") == JobState.failed.rawValue).fetchAll(db)
            s.undoLabel = try Self.undoable.fetchOne(db)?.label
            s.redoLabel = try Self.redoable.fetchOne(db)?.label
            return s
        }
    }

    public func embeddings() throws -> [String: Embedding] {
        try db.read { db in Dictionary(uniqueKeysWithValues: try Embedding.fetchAll(db).map { ($0.photoID, $0) }) }
    }

    /// Photos for which a step has neither succeeded nor failed yet.
    public func openPhotos(for kind: JobKind) throws -> [Photo] {
        try db.read { db in
            let handled = try String.fetchSet(db, JobRecord.filter(Column("kind") == kind.rawValue).select(Column("photoID")))
            return try Photo.order(Column("capturedAt").ascNullsLast, Column("id")).fetchAll(db).filter { !handled.contains($0.id) }
        }
    }

    // MARK: Import and analysis

    public func source(for folder: URL) throws -> Source {
        try db.write { db in
            let path = folder.standardizedFileURL.path
            if let known = try Source.filter(Column("path") == path).fetchOne(db) { return known }
            let source = Source(path: path)
            try source.insert(db)
            return source
        }
    }

    public func relink(_ sourceID: String, to folder: URL) throws {
        try db.write { db in try Source(id: sourceID, path: folder.standardizedFileURL.path).update(db) }
    }

    /// Adds photos that are not in the project yet, and attaches a RAW or JPEG that arrived later.
    public func add(_ photos: [Photo]) throws -> Int {
        try db.write { db in
            var known: [String: Photo] = [:]
            func key(_ p: Photo) -> String { p.sourceID + "/" + (p.primaryPath as NSString).deletingPathExtension.lowercased() }
            for photo in try Photo.fetchAll(db) { known[key(photo)] = photo }
            var added = 0
            for photo in photos {
                if var existing = known[key(photo)] {
                    guard (existing.rawPath, existing.jpegPath) != (photo.rawPath, photo.jpegPath) else { continue }
                    existing.rawPath = photo.rawPath ?? existing.rawPath
                    existing.jpegPath = photo.jpegPath ?? existing.jpegPath
                    try existing.update(db)
                } else {
                    try photo.insert(db)
                    added += 1
                }
            }
            return added
        }
    }

    public func setDecoder(_ decoder: String, for photoID: String) throws {
        try db.write { db in
            _ = try Photo.filter(Column("id") == photoID && Column("rawDecoder") == nil)
                .updateAll(db, Column("rawDecoder").set(to: decoder))
        }
    }

    public func finish(_ kind: JobKind, photoID: String, error: String? = nil) throws {
        try db.write { db in
            try JobRecord(photoID: photoID, kind: kind, state: error == nil ? .done : .failed, message: error).save(db)
        }
    }

    public func save(scores: Scores, faces: [Face], embedding: Embedding?) throws {
        try db.write { db in
            try scores.save(db)
            _ = try Face.filter(Column("photoID") == scores.photoID).deleteAll(db)
            for face in faces { try face.insert(db) }
            try embedding?.save(db)
            try JobRecord(photoID: scores.photoID, kind: .analysis, state: .done).save(db)
        }
    }

    public func retryFailures() throws {
        try db.write { db in _ = try JobRecord.filter(Column("state") == JobState.failed.rawValue).deleteAll(db) }
    }

    /// After a model update only outdated analyses run again.
    public func discardAnalyses(notMatching version: String) throws {
        try db.write { db in
            let outdated = try String.fetchAll(db, Scores.filter(Column("modelVersion") != version).select(Column("photoID")))
            _ = try JobRecord.filter(outdated.contains(Column("photoID")) && Column("kind") == JobKind.analysis.rawValue).deleteAll(db)
        }
    }

    public func replaceGroups(_ groups: [PhotoGroup]) throws {
        try db.write { db in
            _ = try PhotoGroup.deleteAll(db)
            for group in groups { try group.insert(db) }
        }
    }

    public func add(_ lut: LUTRecord) throws { try db.write { db in try lut.insert(db) } }

    public func remove(photoIDs: [String]) throws {
        try db.write { db in
            _ = try Photo.deleteAll(db, keys: photoIDs)
            for var group in try PhotoGroup.fetchAll(db) {
                let remaining = group.photoIDs.filter { !photoIDs.contains($0) }
                if remaining.isEmpty { try group.delete(db) }
                else if remaining != group.photoIDs { group.photoIDs = remaining; try group.update(db) }
            }
            // Undoing actions on photos that no longer exist is impossible.
            _ = try HistoryRecord.deleteAll(db)
        }
    }

    // MARK: Undoable actions

    public func apply(_ label: String, decisions: [Decision] = [], edits: [Edit] = []) throws {
        try db.write { db in
            var record = HistoryRecord(label: label)
            for new in decisions {
                let old = try Decision.fetchOne(db, key: new.photoID) ?? Decision(photoID: new.photoID)
                if old != new { record.decisions.append(.init(before: old, after: new)); try new.save(db) }
            }
            for new in edits {
                let old = try Edit.fetchOne(db, key: new.photoID) ?? Edit(photoID: new.photoID)
                if old != new { record.edits.append(.init(before: old, after: new)); try new.save(db) }
            }
            guard !record.decisions.isEmpty || !record.edits.isEmpty else { return }
            _ = try HistoryRecord.filter(Column("undone") == true).deleteAll(db)
            try record.insert(db)
        }
    }

    private static var undoable: QueryInterfaceRequest<HistoryRecord> {
        HistoryRecord.filter(Column("undone") == false).order(Column("id").desc)
    }
    private static var redoable: QueryInterfaceRequest<HistoryRecord> {
        HistoryRecord.filter(Column("undone") == true).order(Column("id"))
    }

    /// Returns the photos that changed.
    public func undo() throws -> [String] {
        try db.write { db in
            guard var record = try Self.undoable.fetchOne(db) else { return [] }
            for change in record.decisions { try change.before.save(db) }
            for change in record.edits { try change.before.save(db) }
            record.undone = true
            try record.update(db)
            return record.decisions.map(\.before.photoID) + record.edits.map(\.before.photoID)
        }
    }

    public func redo() throws -> [String] {
        try db.write { db in
            guard var record = try Self.redoable.fetchOne(db) else { return [] }
            for change in record.decisions { try change.after.save(db) }
            for change in record.edits { try change.after.save(db) }
            record.undone = false
            try record.update(db)
            return record.decisions.map(\.after.photoID) + record.edits.map(\.after.photoID)
        }
    }
}
