import Foundation
import FramIQCore
import GRDB

/// One project: a folder with a database, previews and LUTs. Originals are only referenced.
public final class ProjectStore: Sendable {
    public let url: URL
    private let db: DatabaseQueue

    public var previewsURL: URL { url.appending(path: "previews", directoryHint: .isDirectory) }
    public var lutsURL: URL { url.appending(path: "luts", directoryHint: .isDirectory) }
    public var masksURL: URL { url.appending(path: "masks", directoryHint: .isDirectory) }
    public var backdropsURL: URL { url.appending(path: "backdrops", directoryHint: .isDirectory) }
    private var backupsURL: URL { url.appending(path: "backups", directoryHint: .isDirectory) }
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

    /// Reads which project a folder contains, without opening or changing it.
    public static func projectID(at url: URL) -> String? {
        let file = url.appending(path: "project.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var configuration = Configuration()
        configuration.readonly = true
        return try? DatabaseQueue(path: file.path, configuration: configuration).read { db in try String.fetchOne(db, sql: "SELECT id FROM project") }
    }

    private init(url: URL, force: Bool) throws {
        self.url = url
        try ProjectLock.acquire(at: url.appending(path: "project.lock"), force: force)
        do {
            let file = url.appending(path: "project.sqlite")
            let isNew = !FileManager.default.fileExists(atPath: file.path)
            db = try DatabaseQueue(path: file.path)
            for folder in ["previews", "luts", "masks", "backups"] {
                try FileManager.default.createDirectory(at: url.appending(path: folder), withIntermediateDirectories: true)
            }
            if !isNew { try Self.backUp(db, to: url.appending(path: "backups")) }
            try Self.migrator.migrate(db)
            try db.write { db in if try ProjectInfo.fetchCount(db) == 0 { try ProjectInfo().insert(db) } }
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
        migrator.registerMigration("2") { db in
            try db.create(table: "project") { t in
                t.primaryKey("id", .text)
                t.column("createdAt", .datetime).notNull()
                for name in ["client", "location", "notes"] { t.column(name, .text).notNull() }
                t.column("recognizesPeople", .boolean).notNull()
                t.column("filePath", .text)
            }
            try db.create(table: "people") { t in
                t.primaryKey("id", .text)
                t.column("name", .text)
                t.column("isHidden", .boolean).notNull()
            }
            try db.alter(table: "faces") { t in t.add(column: "personID", .text).references("people", onDelete: .setNull) }
            try db.create(table: "faceprints") { t in
                t.primaryKey("faceID", .text).references("faces", onDelete: .cascade)
                t.column("vector", .blob).notNull()
            }
            try db.create(table: "contents") { t in
                t.primaryKey("photoID", .text).references("photos", onDelete: .cascade)
                t.column("modelVersion", .text).notNull()
                t.column("labels", .jsonText).notNull()
                t.column("text", .text).notNull()
            }
            try db.alter(table: "history") { t in
                t.add(column: "people", .jsonText).notNull().defaults(to: "[]")
                t.add(column: "tags", .jsonText).notNull().defaults(to: "[]")
            }
        }
        migrator.registerMigration("3") { db in
            try db.alter(table: "people") { t in t.add(column: "retouch", .double) }
            try db.create(table: "captions") { t in
                t.primaryKey("photoID", .text).references("photos", onDelete: .cascade)
                t.column("text", .text).notNull()
                t.column("keywords", .jsonText).notNull()
                t.column("byUser", .boolean).notNull()
            }
            try db.create(table: "shares") { t in
                t.primaryKey("id", .text)
                t.column("token", .text).notNull().unique()
                t.column("pin", .text).notNull()
                t.column("title", .text).notNull()
                t.column("photoIDs", .jsonText).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("expiresAt", .datetime).notNull()
                t.column("isOffline", .boolean).notNull()
            }
            try db.create(table: "clientPicks") { t in
                t.column("shareID", .text).notNull().references("shares", onDelete: .cascade)
                t.column("photoID", .text).notNull().references("photos", onDelete: .cascade)
                t.column("isLiked", .boolean).notNull()
                t.column("comment", .text).notNull()
                t.primaryKey(["shareID", "photoID"])
            }
        }
        // Panoramas are new. Groups hold nothing the user entered and are built again when the project is processed.
        migrator.registerMigration("4") { db in try db.execute(sql: "DELETE FROM groups") }
        migrator.registerMigration("5") { db in
            try db.alter(table: "decisions") { t in t.add(column: "color", .text) }
            try db.alter(table: "people") { t in t.add(column: "minimumKept", .integer) }
        }
        migrator.registerMigration("6") { db in
            try db.alter(table: "photos") { t in t.add(column: "copyOf", .text).references("photos", onDelete: .cascade) }
        }
        migrator.registerMigration("7") { db in
            try db.alter(table: "shares") { t in t.add(column: "settings", .jsonText).notNull().defaults(to: "{}") }
            try db.create(table: "galleryActivity") { t in
                t.primaryKey("shareID", .text).references("shares", onDelete: .cascade)
                t.column("visits", .integer).notNull()
                t.column("lastVisit", .datetime)
                t.column("downloaded", .jsonText).notNull()
            }
        }
        migrator.registerMigration("8") { db in
            try db.alter(table: "shares") { t in
                t.add(column: "siteID", .text)
                t.add(column: "publishedAt", .datetime)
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
        public var info = ProjectInfo()
        public var people: [String: Person] = [:]
        public var contents: [String: PhotoContent] = [:]
        public var captions: [String: Caption] = [:]
        public var shares: [Share] = []
        public var picks: [ClientPick] = []
        public var activity: [String: GalleryActivity] = [:]
        public var undoLabel: String?
        public var redoLabel: String?
        public init() {}

        /// Groups without virtual copies: a copy is a choice already made and says nothing about a series.
        public var ownGroups: [PhotoGroup] {
            let copies = Set(photos.lazy.filter { $0.copyOf != nil }.map(\.id))
            guard !copies.isEmpty else { return groups }
            return groups.compactMap { group in
                var group = group
                group.photoIDs.removeAll(where: copies.contains)
                return group.photoIDs.isEmpty ? nil : group
            }
        }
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
            s.info = try ProjectInfo.fetchOne(db) ?? s.info
            s.people = Dictionary(uniqueKeysWithValues: try Person.fetchAll(db).map { ($0.id, $0) })
            s.contents = Dictionary(uniqueKeysWithValues: try PhotoContent.fetchAll(db).map { ($0.photoID, $0) })
            s.captions = Dictionary(uniqueKeysWithValues: try Caption.fetchAll(db).map { ($0.photoID, $0) })
            s.shares = try Share.order(Column("createdAt").desc).fetchAll(db)
            s.picks = try ClientPick.fetchAll(db)
            s.activity = Dictionary(uniqueKeysWithValues: try GalleryActivity.fetchAll(db).map { ($0.shareID, $0) })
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
            for photo in try Photo.filter(Column("copyOf") == nil).fetchAll(db) { known[key(photo)] = photo }
            var added = 0
            for photo in photos {
                if var existing = known[key(photo)] {
                    guard (existing.rawPath, existing.jpegPath) != (photo.rawPath, photo.jpegPath) else { continue }
                    existing.rawPath = photo.rawPath ?? existing.rawPath
                    existing.jpegPath = photo.jpegPath ?? existing.jpegPath
                    try existing.update(db)
                    for var copy in try Photo.filter(Column("copyOf") == existing.id).fetchAll(db) {
                        (copy.rawPath, copy.jpegPath) = (existing.rawPath, existing.jpegPath)
                        try copy.update(db)
                    }
                } else {
                    try photo.insert(db)
                    added += 1
                }
            }
            return added
        }
    }

    /// Adds a second version of each photo with its own edit, and everything already known about the photo.
    public func addCopies(of photoIDs: [String]) throws -> [Photo] {
        try db.write { db in
            var copies: [Photo] = []
            for id in photoIDs {
                guard var copy = try Photo.fetchOne(db, key: id) else { continue }
                copy.id = UUID().uuidString
                // A copy of a copy belongs to the original as well.
                copy.copyOf = copy.copyOf ?? id
                try copy.insert(db)
                if var scores = try Scores.fetchOne(db, key: id) { scores.photoID = copy.id; try scores.insert(db) }
                if var embedding = try Embedding.fetchOne(db, key: id) { embedding.photoID = copy.id; try embedding.insert(db) }
                if var content = try PhotoContent.fetchOne(db, key: id) { content.photoID = copy.id; try content.insert(db) }
                if var caption = try Caption.fetchOne(db, key: id) { caption.photoID = copy.id; try caption.insert(db) }
                if var edit = try Edit.fetchOne(db, key: id) { edit.photoID = copy.id; try edit.insert(db) }
                for var job in try JobRecord.filter(Column("photoID") == id).fetchAll(db) { job.photoID = copy.id; try job.insert(db) }
                for var face in try Face.filter(Column("photoID") == id).fetchAll(db) {
                    let print = try Faceprint.fetchOne(db, key: face.id)
                    (face.id, face.photoID) = (UUID().uuidString, copy.id)
                    try face.insert(db)
                    if var print { print.faceID = face.id; try print.insert(db) }
                }
                var decision = try Decision.fetchOne(db, key: id) ?? Decision(photoID: id)
                (decision.photoID, decision.verdict, decision.byUser, decision.reason) = (copy.id, .keep, true, nil)
                try decision.insert(db)
                for var group in try PhotoGroup.fetchAll(db) {
                    guard let place = group.photoIDs.firstIndex(of: id) else { continue }
                    group.photoIDs.insert(copy.id, at: place + 1)
                    try group.update(db)
                }
                copies.append(copy)
            }
            return copies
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
            // A face found again keeps its person, so names survive a new analysis.
            var known = try Face.filter(Column("photoID") == scores.photoID).fetchAll(db)
            _ = try Face.filter(Column("photoID") == scores.photoID).deleteAll(db)
            for var face in faces {
                let overlap = known.map { $0.rect.intersectionOverUnion(face.rect) }
                if let best = overlap.indices.max(by: { overlap[$0] < overlap[$1] }), overlap[best] > 0.5 {
                    let old = known.remove(at: best)
                    (face.id, face.personID) = (old.id, old.personID)
                }
                try face.insert(db)
            }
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

    // MARK: Contents

    public func save(_ content: PhotoContent) throws {
        try db.write { db in
            try content.save(db)
            try JobRecord(photoID: content.photoID, kind: .content, state: .done).save(db)
        }
    }

    public func discardContents(notMatching version: String) throws {
        try db.write { db in
            let outdated = try String.fetchAll(db, PhotoContent.filter(Column("modelVersion") != version).select(Column("photoID")))
            _ = try JobRecord.filter(outdated.contains(Column("photoID")) && Column("kind") == JobKind.content.rawValue).deleteAll(db)
        }
    }

    // MARK: Captions

    /// Suggestions never replace what a person wrote.
    public func save(_ captions: [Caption]) throws {
        try db.write { db in
            for caption in captions where try Photo.exists(db, key: caption.photoID) {
                if !caption.byUser, try Caption.fetchOne(db, key: caption.photoID)?.byUser == true { continue }
                if caption.isEmpty { _ = try Caption.deleteOne(db, key: caption.photoID) } else { try caption.save(db) }
            }
        }
    }

    // MARK: Client galleries

    public func add(_ share: Share) throws { try db.write { db in try share.insert(db) } }
    public func update(_ share: Share) throws { try db.write { db in try share.update(db) } }
    /// Also deletes what the client chose.
    public func removeShare(_ id: String) throws { try db.write { db in _ = try Share.deleteOne(db, key: id) } }
    public func share(token: String) throws -> Share? { try db.read { db in try Share.filter(Column("token") == token).fetchOne(db) } }
    public func picks(shareID: String) throws -> [ClientPick] { try db.read { db in try ClientPick.filter(Column("shareID") == shareID).fetchAll(db) } }
    public func save(_ pick: ClientPick) throws { try db.write { db in try pick.save(db) } }

    public func activity(shareID: String) throws -> GalleryActivity { try db.read { db in try GalleryActivity.fetchOne(db, key: shareID) } ?? GalleryActivity(shareID: shareID) }
    public func save(_ activity: GalleryActivity) throws { try db.write { db in try activity.save(db) } }

    /// Takes over what a web server collected. Never removes anything: a server that lost its data must not take the choices here with it.
    /// - Returns: whether anything is new.
    public func receive(_ picks: [ClientPick], _ activity: GalleryActivity) throws -> Bool {
        try db.write { db in
            let known = Set(try ClientPick.filter(Column("shareID") == activity.shareID).fetchAll(db)), before = try GalleryActivity.fetchOne(db, key: activity.shareID)
            var activity = activity
            if let before {
                activity.visits = max(activity.visits, before.visits)
                activity.lastVisit = [activity.lastVisit, before.lastVisit].compactMap(\.self).max()
                activity.downloaded = before.downloaded + activity.downloaded.filter { !before.downloaded.contains($0) }
            }
            let new = picks.filter { !known.contains($0) }
            guard !new.isEmpty || activity != before else { return false }
            for pick in new { try pick.save(db) }
            try activity.save(db)
            return true
        }
    }

    public func addVisit(shareID: String) throws {
        try db.write { db in
            var activity = try GalleryActivity.fetchOne(db, key: shareID) ?? GalleryActivity(shareID: shareID)
            activity.visits += 1; activity.lastVisit = .now
            try activity.save(db)
        }
    }

    /// Counts a download in one step, so parallel requests cannot get past the limit.
    /// - Returns: `false` if the limit is reached.
    public func addDownload(_ photoID: String, shareID: String, limit: Int?) throws -> Bool {
        try db.write { db in
            var activity = try GalleryActivity.fetchOne(db, key: shareID) ?? GalleryActivity(shareID: shareID)
            if activity.downloaded.contains(photoID) { return true }
            if let limit, activity.downloaded.count >= limit { return false }
            activity.downloaded.append(photoID)
            try activity.save(db)
            return true
        }
    }

    // MARK: Project details

    public func update(_ info: ProjectInfo) throws { try db.write { db in try info.update(db) } }

    /// Fills an empty project from a portable project file.
    public func restore(info: ProjectInfo, sources: [Source], photos: [Photo], decisions: [Decision], edits: [Edit], luts: [LUTRecord]) throws {
        try db.write { db in
            _ = try ProjectInfo.deleteAll(db)
            try info.insert(db)
            for source in sources { try source.insert(db) }
            for photo in photos.sorted(by: { $0.copyOf == nil && $1.copyOf != nil }) { try photo.insert(db) }
            for decision in decisions { try decision.insert(db) }
            for edit in edits { try edit.insert(db) }
            for lut in luts { try lut.insert(db) }
        }
    }

    // MARK: People

    public func faceprints() throws -> [String: [Float]] {
        try db.read { db in Dictionary(uniqueKeysWithValues: try Faceprint.fetchAll(db).map { ($0.faceID, $0.values) }) }
    }

    /// Skips faces that disappeared in the meantime.
    public func save(_ prints: [Faceprint]) throws {
        try db.write { db in for print in prints where try Face.exists(db, key: print.faceID) { try print.save(db) } }
    }

    /// Sorting by the app itself. Not undoable, unlike corrections by the user.
    public func assign(_ tags: [PersonTag], newPeople: [Person]) throws {
        try db.write { db in
            for person in newPeople { try person.insert(db) }
            for tag in tags { try Self.save(tag, db) }
        }
    }

    private static func save(_ tag: PersonTag, _ db: Database) throws {
        _ = try Face.filter(Column("id") == tag.faceID).updateAll(db, Column("personID").set(to: tag.personID))
    }

    /// Deletes names and face data for good, also from the backups.
    public func deletePeople() throws {
        try Self.deletePeople(in: db)
        for file in try FileManager.default.contentsOfDirectory(at: backupsURL, includingPropertiesForKeys: nil) where file.pathExtension == "sqlite" {
            try Self.deletePeople(in: DatabaseQueue(path: file.path))
        }
    }

    private static func deletePeople(in db: DatabaseQueue) throws {
        let hasPeople = try db.write { db in
            guard try db.tableExists("faceprints") else { return false }
            try db.execute(sql: """
                UPDATE faces SET personID = NULL;
                DELETE FROM faceprints;
                DELETE FROM people;
                UPDATE history SET people = '[]', tags = '[]';
                DELETE FROM history WHERE decisions = '[]' AND edits = '[]';
                UPDATE project SET recognizesPeople = 0;
                """)
            return true
        }
        // Without this the deleted data would stay readable in the file.
        if hasPeople { try db.vacuum() }
    }

    // MARK: Groups and photos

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
            let gone = Set(photoIDs)
            for var record in try HistoryRecord.fetchAll(db) {
                let count = record.decisions.count + record.edits.count
                record.decisions.removeAll { gone.contains($0.before.photoID) }
                record.edits.removeAll { gone.contains($0.before.photoID) }
                guard count != record.decisions.count + record.edits.count else { continue }
                if record.decisions.isEmpty && record.edits.isEmpty && record.people.isEmpty && record.tags.isEmpty { try record.delete(db) } else { try record.update(db) }
            }
        }
    }

    // MARK: Undoable actions

    public func apply(_ label: String, decisions: [Decision] = [], edits: [Edit] = [], people: [Person] = [], tags: [PersonTag] = []) throws {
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
            for new in people {
                guard let old = try Person.fetchOne(db, key: new.id) else { try new.insert(db); continue }
                if old != new { record.people.append(.init(before: old, after: new)); try new.update(db) }
            }
            for new in tags {
                guard let face = try Face.fetchOne(db, key: new.faceID), face.personID != new.personID else { continue }
                record.tags.append(.init(before: PersonTag(faceID: face.id, personID: face.personID), after: new))
                try Self.save(new, db)
            }
            guard !(record.decisions.isEmpty && record.edits.isEmpty && record.people.isEmpty && record.tags.isEmpty) else { return }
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
            for change in record.people { try change.before.save(db) }
            for change in record.tags { try Self.save(change.before, db) }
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
            for change in record.people { try change.after.save(db) }
            for change in record.tags { try Self.save(change.after, db) }
            record.undone = false
            try record.update(db)
            return record.decisions.map(\.after.photoID) + record.edits.map(\.after.photoID)
        }
    }
}
