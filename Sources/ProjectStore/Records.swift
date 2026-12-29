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

public enum JobKind: String, Codable, Sendable { case preview, analysis }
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
    mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}
