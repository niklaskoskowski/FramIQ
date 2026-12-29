import Foundation
import ImageIO
import Synchronization

/// Connects the web server to the open project.
public final class ProjectGallery: GalleryBackend {
    private let engine: ProjectEngine
    private let onChange: @Sendable (Change) -> Void
    public enum Change: Sendable { case decision, pick, visit }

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
    public func image(_ photoID: String, isLarge: Bool, watermark: String) async throws -> Data? {
        try await engine.finishedJPEG(photoID, longEdge: isLarge ? 2048 : 480, watermark: watermark, snapshot: snapshot())
    }
    public func download(_ photoID: String, longEdge: Int?) async throws -> Data? { try await engine.deliverable(photoID, longEdge: longEdge) }
    public func activity(shareID: String) throws -> GalleryActivity { try engine.store.activity(shareID: shareID) }
    public func addVisit(shareID: String) throws { try engine.store.addVisit(shareID: shareID); onChange(.visit) }
    public func addDownload(_ photoID: String, shareID: String, limit: Int?) throws -> Bool {
        let isAllowed = try engine.store.addDownload(photoID, shareID: shareID, limit: limit)
        if isAllowed { onChange(.visit) }
        return isAllowed
    }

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
    public func writeOfflineGallery(title: String, photoIDs: [String], settings: GallerySettings = GallerySettings(), to folder: URL, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> Share {
        let files = FileManager.default, snapshot = try store.snapshot(), photos = Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0) })
        for name in ["small", "large"] { try files.createDirectory(at: folder.appending(path: name), withIntermediateDirectories: true) }
        // Nobody could check these in a folder.
        var settings = settings
        (settings.downloadPIN, settings.downloadLimit, settings.guestPIN) = (nil, nil, nil)
        let downloads = folder.appending(path: "Fotos"), hasDownloads = settings.download != .off
        if hasDownloads { try files.createDirectory(at: downloads, withIntermediateDirectories: true) }
        var items: [GalleryPage.Item] = [], names: [String: String] = [:]
        for (index, id) in photoIDs.enumerated() {
            try Task.checkCancellation()
            if let photo = photos[id], let large = try await finishedJPEG(id, longEdge: 2048, watermark: settings.watermark, snapshot: snapshot),
               let small = try await finishedJPEG(id, longEdge: 480, watermark: settings.watermark, snapshot: snapshot) {
                try large.write(to: folder.appending(path: "large/\(id).jpg"))
                try small.write(to: folder.appending(path: "small/\(id).jpg"))
                items.append(.init(id: id, width: photo.width, height: photo.height))
                if hasDownloads, let data = try await deliverable(id, longEdge: settings.download == .full ? nil : GallerySettings.Download.webEdge) {
                    let name = String(format: "%@-%03d.jpg", Self.fileName(title), items.count)
                    try data.write(to: downloads.appending(path: name))
                    names[id] = name
                }
            }
            progress(index + 1)
        }
        let share = Share(token: Secret.token(), pin: Secret.pin(), title: title, photoIDs: items.map(\.id), expiresAt: .now, isOffline: true, settings: settings)
        // JSON is valid JavaScript; "<" is escaped although the file is not part of a page.
        struct Folder: Encodable {
            var page: GalleryPage, files: [String: String]
            enum CodingKeys: CodingKey { case files }
            func encode(to encoder: any Encoder) throws {
                try page.encode(to: encoder)
                var values = encoder.container(keyedBy: CodingKeys.self)
                try values.encode(files, forKey: .files)
            }
        }
        let data = String(decoding: try JSONEncoder().encode(Folder(page: GalleryPage(share, photos: items, role: .client), files: names)), as: UTF8.self).replacing("<", with: "\\u003c")
        try settings.logo?.write(to: folder.appending(path: "logo.png"))
        try "const GALLERY = \(data);\n".write(to: folder.appending(path: "photos.js"), atomically: true, encoding: .utf8)
        let page = try WebFiles.clientPage(language: settings.language)
            .replacing("href=\"/static/gallery.css\"", with: "href=\"gallery.css\"")
            .replacing("<script src=\"/static/client.js\" defer></script>", with: "<script src=\"photos.js\"></script>\n<script src=\"client.js\" defer></script>")
        try page.write(to: folder.appending(path: settings.language == .english ? "Gallery.html" : "Galerie.html"), atomically: true, encoding: .utf8)
        for name in ["gallery.css", "client.js"] { try WebFiles.data(name).write(to: folder.appending(path: name)) }
        try store.add(share)
        return share
    }

    /// A logo as a small PNG, which keeps transparent areas.
    public static func logo(from file: URL) throws -> Data {
        guard let picture = EmbeddedPreview.load(file, maxPixel: 480) else { throw DevelopError.unsupported }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, picture, nil)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    /// A title as part of a file name.
    static func fileName(_ title: String) -> String {
        let name = title.map { "/\\:*?\"<>|".contains($0) || $0.isNewline ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces.union(.init(charactersIn: ".")))
        return name.isEmpty ? "Foto" : String(name.prefix(80))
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
