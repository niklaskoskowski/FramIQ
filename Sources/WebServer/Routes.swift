import Foundation
import FramIQCore
import Hummingbird
import HTTPTypes

struct Routes: Sendable {
    let backend: any GalleryBackend
    let code: String
    let access: AccessControl
    let configuration: GalleryServer.Configuration
    private static let ownerCookie = "framiq"
    private static let ownerArea = "owner"

    func add(to router: Router<GalleryContext>) {
        // Photographer
        router.get("/") { _, context in try owner(context); return try Self.file("owner.html") }
        router.get("static/{name}") { _, context in
            let name = try context.parameters.require("name")
            guard ["gallery.css", "owner.js", "client.js"].contains(name) else { throw HTTPError(.notFound) }
            return try Self.file(name)
        }
        router.post("api/login") { request, context in
            try owner(context)
            struct Body: Decodable { var code: String }
            let body: Body = try await Self.body(request)
            // Typed on a phone, so upper case and spaces do not matter.
            let given = body.code.lowercased().filter { !$0.isWhitespace }
            return try await signIn(area: Self.ownerArea, given: given, expected: code, cookie: Self.ownerCookie, path: "/", isSecure: false)
        }
        router.get("api/photos") { request, context in
            try await requireOwner(request, context)
            return try Self.json(backend.photos())
        }
        router.get("api/photos/{id}/{size}") { request, context in
            try await requireOwner(request, context)
            let id = try context.parameters.require("id")
            guard try backend.photos().contains(where: { $0.id == id }) else { throw HTTPError(.notFound) }
            return try await image(id, context)
        }
        router.post("api/photos/{id}") { request, context in
            try await requireOwner(request, context)
            struct Body: Decodable { var verdict: Verdict?; var stars: Int? }
            let id = try context.parameters.require("id"), body: Body = try await Self.body(request)
            guard body.stars.map({ (0...5).contains($0) }) ?? true else { throw HTTPError(.badRequest) }
            guard try backend.photos().contains(where: { $0.id == id }) else { throw HTTPError(.notFound) }
            try backend.decide(id, verdict: body.verdict, stars: body.stars)
            return Response(status: .noContent)
        }

        // Client
        router.get("g/{token}") { _, context in
            // The same page says that the link is not valid any more.
            do { return try Self.html(WebFiles.clientPage(language: share(context).settings.language)) } catch let error as HTTPError where error.status == .notFound {
                var page = try Self.html(WebFiles.clientPage(language: .automatic))
                page.status = .notFound
                return page
            }
        }
        router.post("g/{token}/api/login") { request, context in
            struct Body: Decodable { var pin: String }
            let share = try share(context), body: Body = try await Self.body(request)
            return try await signIn(area: share.id, given: body.pin.filter { !$0.isWhitespace }, expected: share.pin, guest: share.settings.guestPIN, cookie: Self.cookie(share),
                                    path: "/g/\(share.token)", isSecure: context.isPublic) { try backend.addVisit(shareID: share.id) }
        }
        router.get("g/{token}/api/photos") { request, context in
            let (share, session) = try await requireVisitor(request, context)
            let picks = Dictionary(try backend.picks(shareID: share.id).map { ($0.photoID, $0) }, uniquingKeysWith: { first, _ in first })
            let sizes = Dictionary(uniqueKeysWithValues: try backend.photos().map { ($0.id, $0) })
            let photos = share.photoIDs.compactMap { id in
                sizes[id].map { GalleryPage.Item(id: id, width: $0.width, height: $0.height, isLiked: picks[id]?.isLiked ?? false, comment: picks[id]?.comment ?? "") }
            }
            return try Self.json(GalleryPage(share, photos: photos, role: session.role, isUnlocked: session.mayDownload, used: backend.activity(shareID: share.id).downloaded.count))
        }
        router.get("g/{token}/api/logo") { request, context in
            guard let logo = try await requireVisitor(request, context).share.settings.logo else { throw HTTPError(.notFound) }
            return Response(status: .ok, headers: [.contentType: "image/png", .cacheControl: "private, max-age=300"], body: .init(byteBuffer: ByteBuffer(bytes: logo)))
        }
        router.post("g/{token}/api/unlock") { request, context in
            struct Body: Decodable { var pin: String }
            let (share, session) = try await requireVisitor(request, context), body: Body = try await Self.body(request)
            guard share.mayDownload(session.role), let expected = share.settings.downloadPIN, let id = request.cookies[Self.cookie(share)]?.value else { throw HTTPError(.forbidden) }
            return Self.answer(await access.unlock(id, given: body.pin.filter { !$0.isWhitespace }, expected: expected)) { _ in Response(status: .noContent) }
        }
        router.get("g/{token}/api/photos/{id}/download") { request, context in
            let (share, session) = try await requireVisitor(request, context), id = try context.parameters.require("id"), settings = share.settings
            guard share.photoIDs.contains(id) else { throw HTTPError(.notFound) }
            guard share.mayDownload(session.role), settings.downloadPIN == nil || session.mayDownload else { throw HTTPError(.forbidden) }
            guard let data = try await backend.download(id, longEdge: settings.download == .full ? nil : GallerySettings.Download.webEdge) else { throw HTTPError(.notFound) }
            guard try backend.addDownload(id, shareID: share.id, limit: settings.downloadLimit) else { throw HTTPError(.conflict) }
            return Response(status: .ok, headers: [.contentType: "image/jpeg", .contentDisposition: "attachment"], body: .init(byteBuffer: ByteBuffer(bytes: data)))
        }
        router.get("g/{token}/api/photos/{id}/{size}") { request, context in
            let share = try await requireVisitor(request, context).share, id = try context.parameters.require("id")
            guard share.photoIDs.contains(id) else { throw HTTPError(.notFound) }
            return try await image(id, context, watermark: share.settings.watermark)
        }
        router.post("g/{token}/api/photos/{id}") { request, context in
            let (share, session) = try await requireVisitor(request, context), id = try context.parameters.require("id")
            guard session.role == .client else { throw HTTPError(.forbidden) }
            guard share.photoIDs.contains(id) else { throw HTTPError(.notFound) }
            struct Body: Decodable { var isLiked: Bool; var comment: String }
            let body: Body = try await Self.body(request)
            guard body.comment.count <= 500 else { throw HTTPError(.contentTooLarge) }
            try backend.save(ClientPick(shareID: share.id, photoID: id, isLiked: body.isLiked, comment: body.comment.trimmingCharacters(in: .whitespacesAndNewlines)))
            return Response(status: .noContent)
        }
    }

    // MARK: Access

    /// The photographer's area is never reachable through the public address.
    private func owner(_ context: GalleryContext) throws { if context.isPublic { throw HTTPError(.notFound) } }

    private func requireOwner(_ request: Request, _ context: GalleryContext) async throws {
        try owner(context)
        guard await access.isSignedIn(request.cookies[Self.ownerCookie]?.value, area: Self.ownerArea) else { throw HTTPError(.unauthorized) }
    }

    /// Client links work only with HTTPS through the public address, or on this Mac for a look.
    private func share(_ context: GalleryContext) throws -> Share {
        guard context.isPublic || context.isLocal else { throw HTTPError(.forbidden) }
        let token = try context.parameters.require("token")
        guard token.count == 40, let share = try backend.share(token: token), !share.isExpired, !share.isOffline, share.siteID == nil else { throw HTTPError(.notFound) }
        return share
    }

    private func requireVisitor(_ request: Request, _ context: GalleryContext) async throws -> (share: Share, session: AccessControl.Session) {
        let share = try share(context)
        guard let session = await access.session(request.cookies[Self.cookie(share)]?.value, area: share.id) else { throw HTTPError(.unauthorized) }
        // Guests may have been excluded after they signed in.
        guard session.role == .client || share.settings.guestPIN != nil else { throw HTTPError(.unauthorized) }
        return (share, session)
    }

    private static func cookie(_ share: Share) -> String { "framiq-\(share.token.prefix(8))" }

    private func signIn(area: String, given: String, expected: String, guest: String? = nil, cookie: String, path: String, isSecure: Bool, onSuccess: () throws -> Void = {}) async throws -> Response {
        let outcome = await access.signIn(area: area, given: given, expected: expected, guest: guest)
        if case .granted = outcome { try onSuccess() }
        return Self.answer(outcome) { session in
            var response = Response(status: .noContent)
            response.setCookie(Cookie(name: cookie, value: session, maxAge: Int(AccessControl.sessionLength), path: path, secure: isSecure, httpOnly: true, sameSite: .strict))
            return response
        }
    }

    private static func answer(_ outcome: AccessControl.Outcome, granted: (String) -> Response) -> Response {
        switch outcome {
        case .granted(let session): return granted(session)
        case .wrong: return Response(status: .unauthorized)
        case .locked(let seconds):
            var response = Response(status: .tooManyRequests)
            response.headers[.retryAfter] = "\(seconds)"
            return response
        }
    }

    // MARK: Answers

    private func image(_ id: String, _ context: GalleryContext, watermark: String = "") async throws -> Response {
        let size = try context.parameters.require("size")
        guard ["small", "large"].contains(size) else { throw HTTPError(.notFound) }
        guard let data = try await backend.image(id, isLarge: size == "large", watermark: watermark) else { throw HTTPError(.notFound) }
        return Response(status: .ok, headers: [.contentType: "image/jpeg", .cacheControl: "private, max-age=300"], body: .init(byteBuffer: ByteBuffer(bytes: data)))
    }

    private static func body<Value: Decodable>(_ request: Request) async throws -> Value {
        var request = request
        let buffer: ByteBuffer
        do { buffer = try await request.collectBody(upTo: 8192) } catch { throw HTTPError(.contentTooLarge) }
        guard let value = try? JSONDecoder().decode(Value.self, from: Data(buffer.readableBytesView)) else { throw HTTPError(.badRequest) }
        return value
    }

    private static func json(_ value: some Encodable) throws -> Response {
        Response(status: .ok, headers: [.contentType: "application/json"], body: .init(byteBuffer: ByteBuffer(bytes: try JSONEncoder().encode(value))))
    }

    private static func html(_ text: String) -> Response {
        Response(status: .ok, headers: [.contentType: "text/html; charset=utf-8"], body: .init(byteBuffer: ByteBuffer(string: text)))
    }

    private static func file(_ name: String) throws -> Response {
        let types = ["html": "text/html; charset=utf-8", "css": "text/css; charset=utf-8", "js": "text/javascript; charset=utf-8"]
        return Response(status: .ok, headers: [.contentType: types[(name as NSString).pathExtension] ?? "text/plain"], body: .init(byteBuffer: ByteBuffer(bytes: try WebFiles.data(name))))
    }
}

/// The pages of the gallery, shared by the server and the offline gallery.
public enum WebFiles {
    /// The page of a gallery. It shows the language even before the PIN is entered.
    public static func clientPage(language: GallerySettings.Language) throws -> String {
        let code = switch language { case .automatic: ""; case .german: "de"; case .english: "en" }
        return String(decoding: try data("client.html"), as: UTF8.self).replacing("<html lang=\"\">", with: "<html lang=\"\(code)\">")
    }

    public static func data(_ name: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources") else { throw CocoaError(.fileNoSuchFile) }
        return try Data(contentsOf: url)
    }
}
