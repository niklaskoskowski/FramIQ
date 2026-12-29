import Foundation
import Synchronization

extension ProjectEngine {
    /// Brings a gallery onto a web server. Photos that are already there in the same version are not sent again, so this also continues after an interruption.
    /// - Returns: how many photos are missing because their originals cannot be reached.
    @discardableResult
    public func publish(_ share: Share, to client: SiteClient, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> Int {
        let snapshot = try store.snapshot(), photos = Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0) })
        let known = try await client.files(token: share.token), settings = share.settings
        let sizes: [SiteClient.Size] = [.small, .large] + (settings.download == .off ? [] : [.download])

        /// Photos of the gallery that visitors see now but could not download.
        let incomplete = Mutex(0)
        @Sendable func send(_ id: String) async throws -> GalleryPage.Item? {
            guard let photo = photos[id] else { return nil }
            let item = GalleryPage.Item(id: id, width: photo.width, height: photo.height)
            for size in sizes {
                let name = SiteClient.fileName(id, size)
                let data: Data?
                do {
                    data = switch size {
                    case .small: try await finishedJPEG(id, longEdge: 480, watermark: settings.watermark, snapshot: snapshot)
                    case .large: try await finishedJPEG(id, longEdge: 2048, watermark: settings.watermark, snapshot: snapshot)
                    case .download: try await deliverable(id, longEdge: settings.download == .full ? nil : GallerySettings.Download.webEdge)
                    }
                } catch is CancellationError { throw CancellationError() } catch { data = nil }
                // Without its original a photo stays as it is on the server.
                guard let data else {
                    if known[name] != nil { continue }
                    if size == .download, known[SiteClient.fileName(id, .small)] != nil { incomplete.withLock { $0 += 1 } }
                    return nil
                }
                if known[name] != SiteClient.checksum(data) { try await client.upload(data, name: name, token: share.token) }
            }
            return item
        }

        var items: [String: GalleryPage.Item] = [:], done = 0
        try await withThrowingTaskGroup(of: (String, GalleryPage.Item?).self) { group in
            // Full size photos need a lot of memory.
            let atOnce = settings.download == .full ? 2 : 3
            var waiting = share.photoIDs.makeIterator()
            func next() { if let id = waiting.next() { group.addTask { try await (id, send(id)) } } }
            for _ in 0..<atOnce { next() }
            while let (id, item) = try await group.next() {
                items[id] = item
                done += 1
                progress(done)
                next()
            }
        }
        guard !items.isEmpty else { throw SiteError.noPhotos }
        // Publishing now would remove photos that clients can already see.
        let count = incomplete.withLock { $0 }
        guard count == 0 else { throw SiteError.noOriginals(count) }
        try await client.publish(share, photos: share.photoIDs.compactMap { items[$0] })
        var share = share
        share.publishedAt = .now
        try store.update(share)
        return share.photoIDs.count - items.count
    }

    /// Fetches choices, comments, visits and downloads.
    /// - Returns: whether anything is new.
    public func receive(from client: SiteClient) async throws -> Bool {
        let shares = try store.snapshot().shares.filter { $0.siteID == client.site.id && $0.publishedAt != nil }
        guard !shares.isEmpty else { return false }
        let status = try await client.status(tokens: shares.map(\.token))
        var isNew = false
        for share in shares {
            guard let own = status[share.token] else { continue }
            var activity = GalleryActivity(shareID: share.id)
            (activity.visits, activity.lastVisit, activity.downloaded) = (own.visits, own.lastVisit, own.downloaded)
            let ids = Set(share.photoIDs), picks = own.picks.filter { ids.contains($0.key) }.map { ClientPick(shareID: share.id, photoID: $0.key, isLiked: $0.value.isLiked, comment: String($0.value.comment.prefix(500))) }
            isNew = try store.receive(picks, activity) || isNew
        }
        return isNew
    }

    /// Saves the project file on the server, encrypted before it leaves this Mac.
    public func store(on client: SiteClient) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).iq")
        defer { try? FileManager.default.removeItem(at: file) }
        let project = try projectFile(savedTo: file)
        try project.write(to: file)
        try await client.store(project: project.info.id, name: project.name, file: Data(contentsOf: file))
    }
}
