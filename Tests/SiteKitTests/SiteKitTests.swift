import Foundation
import FramIQCore
@testable import SiteKit
import Testing
import WebServer

/// A web server with PHP: started here, or a real one from `FRAMIQ_TEST_SITE`, a JSON file with `site` and `keys`.
final class TestServer: @unchecked Sendable {
    struct Real: Codable { var site: Site; var keys: SiteKeys }
    static let php = ["/opt/homebrew/bin/php", "/usr/local/bin/php", "/usr/bin/php"].first { FileManager.default.isExecutableFile(atPath: $0) }
    static let real = ProcessInfo.processInfo.environment["FRAMIQ_TEST_SITE"].flatMap { try? JSONDecoder().decode(Real.self, from: Data(contentsOf: URL(filePath: $0))) }
    static var isAvailable: Bool { php != nil || real != nil }

    let site: Site, keys: SiteKeys, folder = FileManager.default.temporaryDirectory.appending(path: "framiq-php-\(UUID().uuidString)")
    private var process: Process?
    var isReal: Bool { process == nil }

    init(settings: [String] = []) async throws {
        if let real = Self.real { (site, keys) = (real.site, real.keys); return }
        let port = Int.random(in: 20000..<50000)
        site = Site(address: URL(string: "http://127.0.0.1:\(port)/galerie/framiq.php")!)
        keys = SiteKeys()
        try FileManager.default.createDirectory(at: folder.appending(path: "galerie"), withIntermediateDirectories: true)
        try SiteFile.contents(for: site, keys: keys).write(to: folder.appending(path: "galerie/framiq.php"))
        let process = Process()
        process.executableURL = URL(filePath: Self.php!)
        process.arguments = settings.flatMap { ["-d", $0] } + ["-S", "127.0.0.1:\(port)", "-t", folder.path]
        process.environment = ProcessInfo.processInfo.environment.merging(["PHP_CLI_SERVER_WORKERS": "4"]) { $1 }
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        self.process = process
        for _ in 0..<100 {
            if (try? await SiteClient(site: site, keys: keys).hello()) != nil { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    deinit { process?.terminate(); if process != nil { try? FileManager.default.removeItem(at: folder) } }

    /// Like a browser: with its own cookies and without following redirects.
    func visitor() -> Visitor { Visitor(site) }
}

final class Visitor: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let site: Site
    private var session: URLSession!
    init(_ site: Site) {
        self.site = site
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    struct Answer { var status: Int; var data: Data; var headers: HTTPURLResponse; var text: String { String(decoding: data, as: UTF8.self) } }
    func open(_ query: String, post: [String: any Sendable]? = nil, hasHeader: Bool = true, scheme: String? = nil) async throws -> Answer {
        var parts = URLComponents(url: site.address, resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = query.isEmpty ? nil : query
        if let scheme { parts.scheme = scheme }
        var request = URLRequest(url: parts.url!, cachePolicy: .reloadIgnoringLocalCacheData)
        if let post {
            request.httpMethod = "POST"
            request.httpBody = try JSONSerialization.data(withJSONObject: post)
            if hasHeader { request.setValue("1", forHTTPHeaderField: "X-FramIQ") }
        }
        let (data, response) = try await session.data(for: request)
        return Answer(status: (response as! HTTPURLResponse).statusCode, data: data, headers: response as! HTTPURLResponse)
    }
}

@Suite(.enabled(if: TestServer.isAvailable), .serialized) struct SiteTests {
    let photos = (0..<3).map { _ in GalleryPage.Item(id: UUID().uuidString, width: 300, height: 200) }

    /// Contents are recognizable, because the server never looks into them.
    func publish(_ share: Share, to client: SiteClient) async throws {
        for photo in photos {
            for size in [SiteClient.Size.small, .large] + (share.settings.download == .off ? [] : [.download]) {
                try await client.upload(Data("\(size.rawValue) \(photo.id) <?php echo 'x'; ?>".utf8), name: SiteClient.fileName(photo.id, size), token: share.token)
            }
        }
        try await client.publish(share, photos: photos)
    }
    func share(_ change: (inout GallerySettings) -> Void = { _ in }) -> Share {
        var settings = GallerySettings()
        change(&settings)
        return Share(token: Secret.token(), pin: "111111", title: "Fest „Ü“ <b>", photoIDs: photos.map(\.id), expiresAt: .now.addingTimeInterval(3600), settings: settings)
    }

    /// The same sixteen checks as for a link through a tunnel.
    @Test func strangersSeeNothing() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), share = share { $0.logo = Data("logo".utf8) }, id = photos[0].id
        #expect(try await client.check() == false)
        try await publish(share, to: client)
        let g = "g=\(share.token)", stranger = server.visitor()
        // 1 The page opens and names neither the title nor photos.
        let page = try await stranger.open(g)
        #expect(page.status == 200 && page.text.contains("id=\"login\"") && !page.text.contains("Fest") && !page.text.contains(id))
        // 2–4 Nothing without a PIN.
        for path in ["photos", "photos/\(id)/small", "photos/\(id)/large", "logo", "photos/\(id)/download"] { let result = try await stranger.open("\(g)&p=\(path)"); #expect(result.status == 401) }
        let unsigned = try await stranger.open("\(g)&p=photos/\(id)", post: ["isLiked": true, "comment": ""]); #expect(unsigned.status == 401)
        // 5 A foreign website cannot send anything.
        let foreign = try await stranger.open("\(g)&p=login", post: ["pin": "111111"], hasHeader: false); #expect(foreign.status == 403)
        // 6–7 Unknown links and strange input.
        for token in [Secret.token(), "x", "../../etc", "..%2F..%2Fetc%2Fpasswd", String(share.token.dropLast())] { let result = try await stranger.open("g=\(token)"); #expect(result.status == 404) }
        // 8 A wrong PIN, 9 the right one.
        let wrong = try await stranger.open("\(g)&p=login", post: ["pin": "999999"]); #expect(wrong.status == 401)
        let right = try await stranger.open("\(g)&p=login", post: ["pin": " 111 111 "]); #expect(right.status == 204)
        let cookie = right.headers.value(forHTTPHeaderField: "Set-Cookie") ?? ""
        #expect(cookie.contains("HttpOnly") && cookie.contains("SameSite=Strict") && (cookie.contains("secure") || cookie.contains("Secure") || !server.isReal))
        // 10 The photos of this gallery and no others.
        let list = try JSONDecoder().decode(GalleryPage.self, from: await stranger.open("\(g)&p=photos").data)
        #expect(list.title == share.title && list.photos.map(\.id) == photos.map(\.id) && list.role == .client && list.downloads == nil)
        let small = try await stranger.open("\(g)&p=photos/\(id)/small")
        #expect(small.text == "small \(id) <?php echo 'x'; ?>" && small.headers.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
        for path in ["photos/\(UUID().uuidString)/small", "photos/..%2F\(id)/small", "photos/\(id)/original", "photos/\(id)-small/small", "nothing"] { let result = try await stranger.open("\(g)&p=\(path)"); #expect(result.status == 404) }
        // 11 Downloads are off.
        let download = try await stranger.open("\(g)&p=photos/\(id)/download"); #expect(download.status == 403)
        // 12 The PIN of one gallery does not open another one.
        let other = self.share(); try await publish(other, to: client)
        let elsewhere = try await stranger.open("g=\(other.token)&p=photos"); #expect(elsewhere.status == 401)
        // 13 Headers.
        #expect(page.headers.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("default-src 'none'") == true && page.headers.value(forHTTPHeaderField: "X-Robots-Tag") == "noindex, nofollow")
        // 14 Files in the closed folder.
        let base = server.site.address.deletingLastPathComponent().appending(path: server.site.store)
        for file in ["", "nonces.php", "\(Site.closedName(share.token))/gallery.php", "\(Site.closedName(share.token))/state.php", "\(Site.closedName(share.token))/\(id)-small.php"] {
            let (data, _) = try await URLSession.shared.data(from: base.appending(path: file)), text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains(id) && !text.contains("Fest") && !text.contains("small "))
        }
        // 15 Five wrong attempts lock the gallery, even for the right PIN, and only this gallery.
        let guesser = server.visitor()
        for number in 1...5 { let result = try await guesser.open("\(g)&p=login", post: ["pin": "00000\(number)"]); #expect(result.status == (number < 5 ? 401 : 429)) }
        let locked = try await guesser.open("\(g)&p=login", post: ["pin": "111111"]); #expect(locked.status == 429 && Int(locked.headers.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 0 > 30)
        let free = try await guesser.open("g=\(other.token)&p=login", post: ["pin": "111111"]); #expect(free.status == 204)
        // 16 An expired link ends for everyone, also for those who are signed in.
        var expired = share; expired.expiresAt = .now.addingTimeInterval(-10)
        try await client.publish(expired, photos: photos)
        for query in [g, "\(g)&p=photos", "\(g)&p=photos/\(id)/small"] { let result = try await stranger.open(query); #expect(result.status == 404) }
        if server.isReal { let plain = try await stranger.open(g, scheme: "http"); #expect((301...308).contains(plain.status)) }
        for share in [share, other] { try await client.delete(token: share.token) }
    }

    @Test func clientsChooseAndGuestsLook() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), id = photos[0].id
        let share = share { $0.guestPIN = "222222"; $0.download = .web; $0.downloadPIN = "333333"; $0.downloadLimit = 1; $0.albums = [.init(title: "Feier", photoIDs: [photos[1].id, "weg"])]; $0.people = [.init(title: "Ada", photoIDs: [photos[0].id]), .init(title: "Weg", photoIDs: ["weg"])]; $0.coverID = id; $0.accent = "b8553a"; $0.language = .english }
        try await publish(share, to: client)
        let g = "g=\(share.token)", visitor = server.visitor(), guest = server.visitor()
        let page = try await visitor.open(g); #expect(page.text.contains("<html lang=\"en\">") && page.text.contains("content=\"?g=\(share.token)&amp;p=\""))
        _ = try await visitor.open("\(g)&p=login", post: ["pin": "111111"]); _ = try await guest.open("\(g)&p=login", post: ["pin": "222222"])
        let pick = try await visitor.open("\(g)&p=photos/\(id)", post: ["isLiked": true, "comment": "  Größer? 😀 "]); #expect(pick.status == 204)
        let long = try await visitor.open("\(g)&p=photos/\(id)", post: ["isLiked": true, "comment": String(repeating: "ä", count: 501)]); #expect(long.status == 413)
        let refused = try await guest.open("\(g)&p=photos/\(id)", post: ["isLiked": false, "comment": ""]); #expect(refused.status == 403)
        let seen = try JSONDecoder().decode(GalleryPage.self, from: await visitor.open("\(g)&p=photos").data)
        #expect(seen.photos[0].isLiked && seen.photos[0].comment == "Größer? 😀" && seen.albums == [.init(title: "Feier", photoIDs: [photos[1].id])] && seen.people == [.init(title: "Ada", photoIDs: [photos[0].id])] && seen.cover == id && seen.accent == "b8553a" && seen.downloads?.needsPIN == true)
        let guestView = try JSONDecoder().decode(GalleryPage.self, from: await guest.open("\(g)&p=photos").data)
        #expect(guestView.role == .guest && !guestView.photos[0].isLiked && guestView.downloads == nil)
        // Downloads: first the PIN, then up to the limit.
        let early = try await visitor.open("\(g)&p=photos/\(id)/download"); #expect(early.status == 403)
        let wrong = try await visitor.open("\(g)&p=unlock", post: ["pin": "1"]); #expect(wrong.status == 401)
        let unlocked = try await visitor.open("\(g)&p=unlock", post: ["pin": "333333"]); #expect(unlocked.status == 204)
        for _ in 0..<2 { let first = try await visitor.open("\(g)&p=photos/\(id)/download"); #expect(first.status == 200 && first.text.hasPrefix("download ")) }
        let second = try await visitor.open("\(g)&p=photos/\(photos[1].id)/download"); #expect(second.status == 409)
        let forGuest = try await guest.open("\(g)&p=photos/\(id)/download"); #expect(forGuest.status == 403)
        // The Mac learns all of it.
        let status = try #require(try await client.status(tokens: [share.token, Secret.token()])[share.token])
        #expect(status.visits == 2 && status.downloaded == [id] && status.picks[id]?.isLiked == true && status.picks[id]?.comment == "Größer? 😀" && abs(status.lastVisit?.timeIntervalSinceNow ?? 999) < 120)
        // Choices stay when the gallery changes, guests without a PIN do not, and files that are no longer needed go.
        var changed = share; changed.title = "Neu"; changed.settings.guestPIN = nil; changed.settings.download = .off
        try await client.publish(changed, photos: Array(photos.prefix(2)))
        let after = try JSONDecoder().decode(GalleryPage.self, from: await visitor.open("\(g)&p=photos").data); #expect(after.title == "Neu" && after.photos.count == 2 && after.photos[0].isLiked)
        let gone = try await guest.open("\(g)&p=photos"); #expect(gone.status == 401)
        #expect(try await client.files(token: share.token).count == 4)
        // One page for several galleries.
        let list = server.keys.collectionToken("Projekt"), second2 = self.share(); try await publish(second2, to: client)
        try await client.collect(token: list, title: "Alle <i>", galleries: [share.token, second2.token, Secret.token()])
        let overview = try await visitor.open("c=\(list)"); #expect(overview.status == 200 && overview.text.contains("Alle &lt;i&gt;") && overview.text.contains(">Neu</a>") && overview.text.components(separatedBy: "<li>").count == 3)
        try await client.delete(token: share.token); try await client.delete(token: second2.token)
        let deleted = try await visitor.open("\(g)&p=photos/\(id)/small"); #expect(deleted.status == 404)
        let empty = try await visitor.open("c=\(list)"); #expect(empty.status == 404)
        if !server.isReal { #expect(!FileManager.default.fileExists(atPath: server.folder.appending(path: "galerie/\(server.site.store)/\(Site.closedName(share.token))").path)) }
    }

    @Test func aGuestCannotGuessThePINOfTheClient() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), share = share { $0.guestPIN = "222222" }
        try await publish(share, to: client)
        let visitor = server.visitor(), login = "g=\(share.token)&p=login"
        for number in 1...4 { let result = try await visitor.open(login, post: ["pin": "00000\(number)"]); #expect(result.status == 401) }
        let guest = try await visitor.open(login, post: ["pin": "222222"]); #expect(guest.status == 204)
        let fifth = try await visitor.open(login, post: ["pin": "000005"]); #expect(fifth.status == 429)
        try await client.delete(token: share.token)
    }

    @Test func newPINsEndOldSessions() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), id = photos[0].id
        var share = share { $0.guestPIN = "222222"; $0.download = .web; $0.downloadPIN = "333333" }
        try await publish(share, to: client)
        let g = "g=\(share.token)", visitor = server.visitor(), guest = server.visitor()
        _ = try await visitor.open("\(g)&p=login", post: ["pin": "111111"]); _ = try await guest.open("\(g)&p=login", post: ["pin": "222222"]); _ = try await visitor.open("\(g)&p=unlock", post: ["pin": "333333"])
        // The same PINs again change nothing.
        try await client.publish(share, photos: photos)
        let kept = try await visitor.open("\(g)&p=photos/\(id)/download"), looks = try await guest.open("\(g)&p=photos"); #expect(kept.status == 200 && looks.status == 200)
        share.settings.guestPIN = "444444"; share.settings.downloadPIN = "555555"
        try await client.publish(share, photos: photos)
        let locked = try await visitor.open("\(g)&p=photos/\(id)/download"), stays = try await visitor.open("\(g)&p=photos"), out = try await guest.open("\(g)&p=photos")
        #expect(locked.status == 403 && stays.status == 200 && out.status == 401)
        share.pin = "666666"
        try await client.publish(share, photos: photos)
        let ended = try await visitor.open("\(g)&p=photos"); #expect(ended.status == 401)
        try await client.delete(token: share.token)
    }

    @Test func deletedGalleriesStayDeleted() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), share = share()
        try await publish(share, to: client)
        try await client.delete(token: share.token)
        // An upload that is still running.
        await #expect(throws: SiteError.refused(410)) { try await publish(share, to: client) }
        await #expect(throws: SiteError.refused(410)) { try await client.publish(share, photos: photos) }
        #expect(try await client.files(token: share.token).isEmpty)
    }

    /// Only here, because it needs the files of the server.
    @Test(.enabled(if: TestServer.real == nil)) func damageOnTheServerLosesNoChoices() async throws {
        // Hosts switch such functions off.
        let server = try await TestServer(settings: ["disable_functions=set_time_limit,disk_free_space,ini_set"]), client = SiteClient(site: server.site, keys: server.keys), share = share(), id = photos[0].id
        #expect(try await client.check() == false)
        try await publish(share, to: client)
        let g = "g=\(share.token)", visitor = server.visitor(), state = server.folder.appending(path: "galerie/\(server.site.store)/\(Site.closedName(share.token))/state.php")
        _ = try await visitor.open("\(g)&p=login", post: ["pin": "111111"]); _ = try await visitor.open("\(g)&p=photos/\(id)", post: ["isLiked": true, "comment": "Ja"])
        let good = try Data(contentsOf: state)
        try good.prefix(good.count - 5).write(to: state)
        let refused = try await visitor.open("\(g)&p=login", post: ["pin": "111111"]); #expect(refused.status == 503)
        await #expect(throws: SiteError.refused(503)) { try await client.status(tokens: [share.token]) }
        try good.write(to: state)
        #expect(try await client.status(tokens: [share.token])[share.token]?.picks[id]?.comment == "Ja")
        let strict = try await TestServer(settings: ["disable_functions=flock"])
        await #expect(throws: SiteError.lacks("flock")) { try await SiteClient(site: strict.site, keys: strict.keys).check() }
        withExtendedLifetime(strict) {}
    }

    @Test(.enabled(if: TestServer.real == nil)) func signInWorksInFoldersWithUmlauts() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), share = share()
        try await publish(share, to: client)
        for name in ["für dich", "a,b"] {
            try FileManager.default.createSymbolicLink(at: server.folder.appending(path: name), withDestinationURL: server.folder.appending(path: "galerie"))
            var site = server.site
            site.address = URL(string: server.site.address.absoluteString.replacing("galerie", with: name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!))!
            let visitor = Visitor(site), signedIn = try await visitor.open("g=\(share.token)&p=login", post: ["pin": "111111"]), photos = try await visitor.open("g=\(share.token)&p=photos")
            #expect(signedIn.status == 204 && photos.status == 200, "\(name)")
        }
    }

    @Test func onlyThisMacMayChangeAnything() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), share = share()
        await #expect(throws: SiteError.foreignKey) { try await SiteClient(site: server.site, keys: SiteKeys()).delete(token: share.token) }
        // The same request a second time, and one that is too old.
        func signed(_ time: Int, _ nonce: String, _ query: String = "p=owner-check", signedQuery: String? = nil) async throws -> Int {
            var request = URLRequest(url: URL(string: server.site.address.absoluteString + "?" + query)!)
            request.httpMethod = "POST"
            let message = ["framiq", signedQuery ?? query, "\(time)", nonce, SiteClient.checksum(Data())].joined(separator: "\n")
            for (name, value) in try ["Time": "\(time)", "Nonce": nonce, "Signature": server.keys.signer.signature(for: Data(message.utf8)).hex] { request.setValue(value, forHTTPHeaderField: "X-FramIQ-\(name)") }
            return try await (URLSession.shared.data(for: request).1 as! HTTPURLResponse).statusCode
        }
        let now = Int(try await client.hello().time), nonce = String(Secret.token().prefix(32))
        #expect(try await signed(now, nonce) == 200)
        #expect(try await signed(now, nonce) == 401)
        #expect(try await signed(now - 400, String(Secret.token().prefix(32))) == 401)
        #expect(try await signed(now, String(Secret.token().prefix(32)), "p=owner-delete&gallery=\(Site.closedName(share.token))", signedQuery: "p=owner-check") == 401)
        #expect(try await server.visitor().open("p=owner-check", post: [:]).status == 401)
        #expect(try await server.visitor().open("").status == 404)
        // A gallery without its photos is not published.
        await #expect(throws: SiteError.refused(409)) { try await client.publish(share, photos: photos) }
    }

    @Test func largePhotosArriveInParts() async throws {
        let server = try await TestServer(settings: ["post_max_size=1M"]), client = SiteClient(site: server.site, keys: server.keys), share = share()
        _ = try await client.check()
        var data = Data(count: 5_300_000); data.withUnsafeMutableBytes { bytes in for i in stride(from: 0, to: bytes.count, by: 7) { bytes[i] = UInt8.random(in: .min ... .max) } }
        let name = SiteClient.fileName(photos[0].id, .large)
        // Stopped in the middle, then again from the start of the app.
        let first = Task { [data] in try await client.upload(data, name: name, token: share.token) }
        try await Task.sleep(for: .milliseconds(server.isReal ? 600 : 60)); first.cancel(); _ = try? await first.value
        try await SiteClient(site: server.site, keys: server.keys).upload(data, name: name, token: share.token)
        #expect(try await client.files(token: share.token) == [name: SiteClient.checksum(data)])
        // Several at once.
        try await withThrowingTaskGroup { group in
            for number in 0..<8 { group.addTask { [data] in try await client.upload(data.prefix(300_000 + number), name: "\(number)-small", token: share.token) } }
            try await group.waitForAll()
        }
        #expect(try await client.files(token: share.token).count == 9)
        try await client.delete(token: share.token)
        #expect(try await client.files(token: share.token).isEmpty)
    }

    @Test(.enabled(if: TestServer.real == nil)) func unfinishedProjectsLeaveNothingBehind() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), folder = server.folder.appending(path: "galerie/\(server.site.store)/projects"), id = UUID().uuidString
        try await client.store(project: id, name: "A", file: Data("1".utf8))
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix("-project.php") }).replacing(".php", with: "")
        for sum in ["a", "b"] { try Data("x".utf8).write(to: folder.appending(path: "\(name).\(String(repeating: sum, count: 64)).part.php")) }
        try await client.store(project: id, name: "A", file: Data("2".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["\(name).php"])
    }

    @Test func projectsAreEncrypted() async throws {
        let server = try await TestServer(), client = SiteClient(site: server.site, keys: server.keys), id = UUID().uuidString, file = Data("{\"name\": \"Hochzeit\"}".utf8)
        try await client.store(project: id, name: "Hochzeit", file: file)
        let found = try #require(try await client.projects().first { $0.id == id })
        #expect(found.name == "Hochzeit" && found.contents == file)
        if !server.isReal {
            let folder = server.folder.appending(path: "galerie/\(server.site.store)/projects"), stored = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            #expect(!stored.isEmpty && !stored.contains { (try? Data(contentsOf: $0))?.range(of: Data("Hochzeit".utf8)) != nil })
        }
        try await client.deleteProject(id)
        #expect(try await client.projects().contains { $0.id == id } == false)
    }

    @Test(arguments: [("9nk.de/fotos", "https://9nk.de/fotos/framiq.php"), ("http://www.example.com/", "https://www.example.com/framiq.php"), (" https://example.com/a/framiq.php?g=1 ", "https://example.com/a/framiq.php"), ("foto", nil), ("", nil), ("a b.de", nil)] as [(String, String?)])
    func addressesAreCompleted(_ text: String, _ expected: String?) { #expect(Site.address(from: text)?.absoluteString == expected) }
}
