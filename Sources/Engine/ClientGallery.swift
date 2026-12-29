import Foundation
import Synchronization

/// Connects the web server to the open project.
public final class ProjectGallery: GalleryBackend {
    private let engine: ProjectEngine
    private let onChange: @Sendable (Change) -> Void
    public enum Change: Sendable { case decision, pick }

    /// - Parameter onChange: called after something was changed from a browser.
    public init(engine: ProjectEngine, onChange: @escaping @Sendable (Change) -> Void = { _ in }) { self.engine = engine; self.onChange = onChange }

    public func photos() throws -> [GalleryPhoto] {
        let snapshot = try snapshot()
        return snapshot.photos.filter { snapshot.scores[$0.id] != nil }.map { photo in
            let decision = snapshot.decisions[photo.id]
            return GalleryPhoto(id: photo.id, width: photo.width, height: photo.height, verdict: decision?.verdict ?? .undecided, stars: decision?.stars ?? 0)
        }
    }

    public func decide(_ photoID: String, verdict: Verdict?, stars: Int?) throws {
        var decision = try engine.store.snapshot().decisions[photoID] ?? Decision(photoID: photoID)
        if let verdict { (decision.verdict, decision.byUser, decision.reason) = (verdict, verdict != .undecided, nil) }
        if let stars { decision.stars = stars }
        try engine.store.apply("Auswahl im Browser", decisions: [decision])
        recent.withLock { $0 = nil }
        onChange(.decision)
    }

    public func share(token: String) throws -> Share? { try engine.store.share(token: token) }
    public func picks(shareID: String) throws -> [ClientPick] { try engine.store.picks(shareID: shareID) }
    public func save(_ pick: ClientPick) throws { try engine.store.save(pick); onChange(.pick) }
    public func image(_ photoID: String, isLarge: Bool) async throws -> Data? { try await engine.finishedJPEG(photoID, longEdge: isLarge ? 2048 : 480, snapshot: snapshot()) }

    /// A page asks for hundreds of pictures at once, so the project is read at most once a second.
    private let recent = Mutex<(time: ContinuousClock.Instant, snapshot: ProjectStore.Snapshot)?>(nil)
    private func snapshot() throws -> ProjectStore.Snapshot {
        try recent.withLock { recent in
            if let recent, recent.time.duration(to: .now) < .seconds(1) { return recent.snapshot }
            let fresh = try engine.store.snapshot()
            recent = (.now, fresh)
            return fresh
        }
    }
}

public enum OfflineGalleryError: LocalizedError {
    case unreadable, unknownGallery
    public var errorDescription: String? {
        switch self {
        case .unreadable: "Das ist keine Auswahl aus einer Offline-Galerie."
        case .unknownGallery: "Diese Auswahl gehört zu einer Galerie, die nicht in diesem Projekt ist."
        }
    }
}

extension ProjectEngine {
    /// Writes a folder with a web page that works without any server. The client sends their choice back as a file.
    public func writeOfflineGallery(title: String, photoIDs: [String], to folder: URL, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> Share {
        let files = FileManager.default, snapshot = try store.snapshot(), photos = Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0) })
        for name in ["small", "large"] { try files.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        struct Item: Encodable { var id: String; var width: Int; var height: Int }
        struct Page: Encodable { var id: String; var title: String; var photos: [Item] }
        var items: [Item] = []
        for (index, id) in photoIDs.enumerated() {
            try Task.checkCancellation()
            if let photo = photos[id], let large = try await finishedJPEG(id, longEdge: 2048, snapshot: snapshot), let small = try await finishedJPEG(id, longEdge: 480, snapshot: snapshot) {
                try large.write(to: folder.appending(path: "large/\(id).jpg"))
                try small.write(to: folder.appending(path: "small/\(id).jpg"))
                items.append(Item(id: id, width: photo.width, height: photo.height))
            }
            progress(index + 1)
        }
        let share = Share(token: Secret.token(), pin: Secret.pin(), title: title, photoIDs: items.map(\.id), expiresAt: .now, isOffline: true)
        // JSON is valid JavaScript; "<" is escaped although the file is not part of a page.
        let data = String(decoding: try JSONEncoder().encode(Page(id: share.id, title: title, photos: items)), as: UTF8.self).replacing("<", with: "\\u003c")
        try "const GALLERY = \(data);\n".write(to: folder.appending(path: "photos.js"), atomically: true, encoding: .utf8)
        let page = String(decoding: try WebFiles.data("client.html"), as: UTF8.self)
            .replacing("href=\"/static/gallery.css\"", with: "href=\"gallery.css\"")
            .replacing("<script src=\"/static/client.js\" defer></script>", with: "<script src=\"photos.js\"></script>\n<script src=\"client.js\" defer></script>")
        try page.write(to: folder.appending(path: "Galerie.html"), atomically: true, encoding: .utf8)
        for name in ["gallery.css", "client.js"] { try WebFiles.data(name).write(to: folder.appending(path: name)) }
        try store.add(share)
        return share
    }

    /// Reads the file a client sent back.
    public func importPicks(from file: URL) throws -> Share {
        struct Answer: Decodable {
            struct Pick: Decodable { var id: String; var isLiked: Bool; var comment: String }
            var gallery: String
            var picks: [Pick]
        }
        guard let data = try? Data(contentsOf: file), let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw OfflineGalleryError.unreadable }
        guard let share = try store.snapshot().shares.first(where: { $0.id == answer.gallery }) else { throw OfflineGalleryError.unknownGallery }
        for pick in answer.picks where share.photoIDs.contains(pick.id) {
            try store.save(ClientPick(shareID: share.id, photoID: pick.id, isLiked: pick.isLiked, comment: String(pick.comment.prefix(500))))
        }
        return share
    }
}
