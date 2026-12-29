import Foundation
import FramIQCore
import GRDB

extension Source: FetchableRecord, PersistableRecord { public static let databaseTableName = "sources" }
extension Photo: FetchableRecord, PersistableRecord { public static let databaseTableName = "photos" }
extension Face: FetchableRecord, PersistableRecord { public static let databaseTableName = "faces" }
extension Scores: FetchableRecord, PersistableRecord { public static let databaseTableName = "scores" }
extension Embedding: FetchableRecord, PersistableRecord { public static let databaseTableName = "embeddings" }
extension Decision: FetchableRecord, PersistableRecord { public static let databaseTableName = "decisions" }
extension PhotoGroup: FetchableRecord, PersistableRecord { public static let databaseTableName = "groups" }
extension Edit: FetchableRecord, PersistableRecord { public static let databaseTableName = "edits" }
extension LUTRecord: FetchableRecord, PersistableRecord { public static let databaseTableName = "luts" }
extension Person: FetchableRecord, PersistableRecord { public static let databaseTableName = "people" }
extension PhotoContent: FetchableRecord, PersistableRecord { public static let databaseTableName = "contents" }
extension Caption: FetchableRecord, PersistableRecord { public static let databaseTableName = "captions" }
extension Share: FetchableRecord, PersistableRecord { public static let databaseTableName = "shares" }
extension GalleryActivity: FetchableRecord, PersistableRecord { public static let databaseTableName = "galleryActivity" }
extension ClientPick: FetchableRecord, PersistableRecord { public static let databaseTableName = "clientPicks" }
extension ProjectInfo: FetchableRecord, PersistableRecord { public static let databaseTableName = "project" }

/// Numbers that describe a face. Kept apart, so they can be deleted completely.
public struct Faceprint: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "faceprints"
    public var faceID: String
    /// Empty if the face could not be measured.
    public var vector: Data
    public init(faceID: String, values: [Float]) { self.faceID = faceID; vector = values.withUnsafeBytes { Data($0) } }
    public var values: [Float] {
        [Float](unsafeUninitializedCapacity: vector.count / 4) { buffer, count in count = vector.copyBytes(to: buffer) / 4 }
    }
}

public enum JobKind: String, Codable, Sendable { case preview, analysis, content }
public enum JobState: String, Codable, Sendable { case done, failed }

/// Progress of one step for one photo. Without a row the step is still open, which is what makes jobs resumable.
public struct JobRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "jobs"
    public var photoID: String
    public var kind: JobKind
    public var state: JobState
    public var message: String?
    public init(photoID: String, kind: JobKind, state: JobState, message: String? = nil) {
        self.photoID = photoID; self.kind = kind; self.state = state; self.message = message
    }
}

/// Before and after of one user action, however many photos it touched.
struct HistoryRecord: Codable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "history"
    struct Change<Value: Codable>: Codable { var before: Value; var after: Value }
    var id: Int64?
    var label: String
    var undone = false
    var decisions: [Change<Decision>] = []
    var edits: [Change<Edit>] = []
    var people: [Change<Person>] = []
    var tags: [Change<PersonTag>] = []
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}
