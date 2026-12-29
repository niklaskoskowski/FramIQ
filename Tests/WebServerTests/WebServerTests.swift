import Foundation
import FramIQCore
import Testing
@testable import WebServer

private final class FakeBackend: GalleryBackend, @unchecked Sendable {
    let lock = NSLock()
    var items = (1...3).map { GalleryPhoto(id: "p\($0)", width: 30, height: 20, verdict: .undecided, stars: 0) }
    var shares: [Share] = []
    var chosen: [ClientPick] = []
    func photos() -> [GalleryPhoto] { lock.withLock { items } }
    func decide(_ id: String, verdict: Verdict?, stars: Int?) {
        lock.withLock {
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            items[i].verdict = verdict ?? items[i].verdict; items[i].stars = stars ?? items[i].stars
        }
    }
    func share(token: String) -> Share? { shares.first { $0.token == token } }
    func picks(shareID: String) -> [ClientPick] { lock.withLock { chosen.filter { $0.shareID == shareID } } }
    func save(_ pick: ClientPick) { lock.withLock { chosen.removeAll { $0.photoID == pick.photoID && $0.shareID == pick.shareID }; chosen.append(pick) } }
    var log = GalleryActivity(shareID: "")
    func image(_ id: String, isLarge: Bool, watermark: String) -> Data? { Data([0xFF, 0xD8, 0xFF] + Array(watermark.utf8)) }
    func download(_ id: String, longEdge: Int?) -> Data? { Data("\(id) \(longEdge ?? 0)".utf8) }
    func activity(shareID: String) -> GalleryActivity { lock.withLock { log } }
    func addVisit(shareID: String) { lock.withLock { log.visits += 1 } }
    func addDownload(_ id: String, shareID: String, limit: Int?) -> Bool {
        lock.withLock {
            if log.downloaded.contains(id) { return true }
            if let limit, log.downloaded.count >= limit { return false }
            log.downloaded.append(id)
            return true
        }
    }
}

/// The security test from the plan: every wrong way in has to fail.
struct WebServerTests {
    private let backend = FakeBackend()
    private let share = Share(token: Secret.token(), pin: "123456", title: "Hochzeit", photoIDs: ["p1", "p2"], expiresAt: .now.addingTimeInterval(3600))

    private func run(_ configuration: GalleryServer.Configuration = .init(port: 0, publicHost: "mac.example.ts.net"), _ body: @escaping @Sendable (Client) async throws -> Void) async throws {
        let server = GalleryServer(backend: backend, code: "geheim22")
        var configuration = configuration
        configuration.port = Int.random(in: 20000..<60000)
        try await server.start(configuration)
        do { try await body(Client(port: configuration.port)) } catch { await server.stop(); throw error }
        await server.stop()
    }

    /// Real requests, because the host name matters here and test clients replace it.
    private struct Client {
        let port: Int
        struct Answer { var status: Int; var headers: [AnyHashable: Any]; var text: String }

        func send(_ path: String, _ method: String = "GET", host: String = "localhost", cookie: String? = nil, body: String? = nil, more: [String: String] = ["X-FramIQ": "1"]) async throws -> Answer {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            request.httpMethod = method
            request.setValue(host, forHTTPHeaderField: "Host")
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
            request.httpBody = body.map { Data($0.utf8) }
            request.httpShouldHandleCookies = false
            for (name, value) in more { request.setValue(value, forHTTPHeaderField: name) }
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request), http = response as! HTTPURLResponse
            return Answer(status: http.statusCode, headers: http.allHeaderFields, text: String(decoding: data, as: UTF8.self))
        }
        func status(_ path: String, _ method: String = "GET", host: String = "localhost", cookie: String? = nil, body: String? = nil) async throws -> Int {
            try await send(path, method, host: host, cookie: cookie, body: body).status
        }
        func signIn(_ path: String, _ body: String, host: String = "localhost") async throws -> String {
            let answer = try await send(path, "POST", host: host, body: body), cookie = try #require(answer.headers["Set-Cookie"] as? String)
            #expect(answer.status == 204 && cookie.contains("HttpOnly") && cookie.contains("SameSite=Strict"))
            return String(cookie.prefix { $0 != ";" })
        }
    }

    @Test func photographerDecidesWithCode() async throws {
        try await run { client in
            #expect(try await client.status("/") == 200)
            #expect(try await client.status("/api/photos") == 401)
            #expect(try await client.status("/api/photos/p1/large") == 401)
            #expect(try await client.status("/api/photos/p1", "POST", body: #"{"verdict":"keep"}"#) == 401)
            #expect(try await client.status("/api/login", "POST", body: #"{"code":"falsch"}"#) == 401)
            let cookie = try await client.signIn("/api/login", #"{"code":"GEHEIM 22"}"#)
            #expect(try await client.status("/api/photos", cookie: cookie) == 200)
            #expect(try await client.status("/api/photos/p1/large", cookie: cookie) == 200)
            #expect(try await client.status("/api/photos/p1", "POST", cookie: cookie, body: #"{"verdict":"keep","stars":4}"#) == 204)
            #expect(try await client.status("/api/photos/p1", "POST", cookie: cookie, body: #"{"stars":9}"#) == 400)
            #expect(try await client.status("/api/photos/fremd", "POST", cookie: cookie, body: #"{"stars":1}"#) == 404)
            #expect(try await client.status("/api/photos/p1", "POST", cookie: cookie, body: String(repeating: "x", count: 20000)) == 413)
        }
        #expect(backend.items[0].verdict == .keep && backend.items[0].stars == 4)
    }

    @Test func clientSeesOnlyReleasedPhotos() async throws {
        backend.shares = [share]
        let path = "/g/\(share.token)", host = "mac.example.ts.net"
        try await run { client in
            #expect(try await client.status(path, host: host) == 200)
            #expect(try await client.status(path + "/api/photos", host: host) == 401)
            let cookie = try await client.signIn(path + "/api/login", #"{"pin":"123456"}"#, host: host)
            let list = try await client.send(path + "/api/photos", host: host, cookie: cookie)
            #expect(list.text.contains("p1") && list.text.contains("p2") && !list.text.contains("p3"))
            #expect((list.headers["Content-Security-Policy"] as? String)?.contains("default-src 'none'") == true)
            #expect(try await client.status(path + "/api/photos/p3/small", host: host, cookie: cookie) == 404)
            #expect(try await client.status(path + "/api/photos/p1/small", host: host, cookie: cookie) == 200)
            #expect(try await client.status(path + "/api/photos/p1", "POST", host: host, cookie: cookie, body: #"{"isLiked":true,"comment":"Schön"}"#) == 204)
            #expect(try await client.status(path + "/api/photos/p3", "POST", host: host, cookie: cookie, body: #"{"isLiked":true,"comment":""}"#) == 404)
            // A client never gets into the photographer's area, not even with the session under the other name.
            #expect(try await client.status("/", host: host, cookie: cookie) == 404)
            #expect(try await client.status("/api/photos", host: host, cookie: cookie) == 404)
            let session = cookie.split(separator: "=")[1]
            #expect(try await client.status("/api/photos", cookie: "framiq=\(session)") == 401)
        }
        #expect(backend.chosen == [ClientPick(shareID: share.id, photoID: "p1", isLiked: true, comment: "Schön")])
        #expect(backend.items.allSatisfy { $0.verdict == .undecided })
    }

    @Test func guestsOnlyLook() async throws {
        var share = share
        share.settings.guestPIN = "654321"; share.settings.watermark = "Probe"
        backend.shares = [share]
        backend.chosen = [ClientPick(shareID: share.id, photoID: "p1", isLiked: true, comment: "Geheim")]
        let path = "/g/\(share.token)", host = "mac.example.ts.net"
        try await run { client in
            let guest = try await client.signIn(path + "/api/login", #"{"pin":"654321"}"#, host: host)
            let page = try await client.send(path + "/api/photos", host: host, cookie: guest)
            #expect(page.status == 200 && page.text.contains("guest") && !page.text.contains("Geheim") && !page.text.contains("true"))
            #expect(!page.text.contains("654321") && !page.text.contains("123456"))
            #expect(try await client.send(path + "/api/photos/p1/large", host: host, cookie: guest).status == 200)
            #expect(try await client.status(path + "/api/photos/p1", "POST", host: host, cookie: guest, body: #"{"isLiked":false,"comment":""}"#) == 403)
            #expect(try await client.status(path + "/api/photos/p1/download", host: host, cookie: guest) == 403)
        }
        #expect(backend.chosen.count == 1 && backend.log.visits == 1)
    }

    @Test func downloadsNeedPermissionPINAndRoom() async throws {
        let path = "/g/\(share.token)", host = "mac.example.ts.net"
        backend.shares = [share]
        try await run { client in
            let cookie = try await client.signIn(path + "/api/login", #"{"pin":"123456"}"#, host: host)
            #expect(try await client.status(path + "/api/photos/p1/download", host: host, cookie: cookie) == 403)
        }
        var share = share
        share.settings.download = .web; share.settings.downloadPIN = "777777"; share.settings.downloadLimit = 1
        backend.shares = [share]
        try await run { client in
            #expect(try await client.status(path + "/api/photos/p1/download", host: host) == 401)
            #expect(try await client.status(path + "/api/unlock", "POST", host: host, body: #"{"pin":"777777"}"#) == 401)
            let cookie = try await client.signIn(path + "/api/login", #"{"pin":"123456"}"#, host: host)
            #expect(try await client.status(path + "/api/photos/p1/download", host: host, cookie: cookie) == 403)
            for _ in 0..<4 {
                let result = try await client.status(path + "/api/unlock", "POST", host: host, cookie: cookie, body: #"{"pin":"123456"}"#)
                #expect(result == 401)
            }
            #expect(try await client.status(path + "/api/unlock", "POST", host: host, cookie: cookie, body: #"{"pin":"777777"}"#) == 204)
            let first = try await client.send(path + "/api/photos/p1/download", host: host, cookie: cookie)
            #expect(first.status == 200 && first.text == "p1 2048")
            // The same photo again is free, another one is too much.
            #expect(try await client.status(path + "/api/photos/p1/download", host: host, cookie: cookie) == 200)
            #expect(try await client.status(path + "/api/photos/p2/download", host: host, cookie: cookie) == 409)
            #expect(try await client.status(path + "/api/photos/p3/download", host: host, cookie: cookie) == 404)
            // Another session has to enter the PIN again.
            let other = try await client.signIn(path + "/api/login", #"{"pin":"123456"}"#, host: host)
            #expect(try await client.status(path + "/api/photos/p1/download", host: host, cookie: other) == 403)
        }
    }

    @Test func pageSpeaksTheChosenLanguage() async throws {
        var share = share
        share.settings.language = .english
        backend.shares = [share]
        let token = share.token
        try await run { client async throws in
            #expect(try await client.send("/g/\(token)").text.contains("<html lang=\"en\">"))
            #expect(try await client.send("/g/\(Secret.token())").text.contains("<html lang=\"\">"))
        }
    }

    @Test func wrongLinksFail() async throws {
        var expired = Share(token: Secret.token(), pin: "1", title: "", photoIDs: ["p1"], expiresAt: .now.addingTimeInterval(-1)), offline = expired
        (offline.token, offline.isOffline, offline.expiresAt) = (Secret.token(), true, .now.addingTimeInterval(3600))
        expired.title = "Sommerball"
        backend.shares = [expired, offline]
        let tokens = [expired.token, offline.token, Secret.token(), "kurz", "..%2f..%2fetc%2fpasswd"]
        try await run { client in
            for token in tokens {
                let result = try await client.status("/g/\(token)")
                #expect(result == 404)
            }
            // The page explains it, without telling what the gallery was called.
            let page = try await client.send("/g/\(tokens[0])")
            #expect(page.text.contains("id=\"problem\"") && !page.text.contains("Sommerball"))
            for path in ["/static/..%2f..%2fPackage.swift", "/static/owner.html", "/../project.sqlite", "/api/photos/..%2f..%2fproject.sqlite/large"] {
                let result = try await client.status(path)
                #expect([404, 401, 400].contains(result), "\(path)")
            }
        }
    }

    @Test func manyWrongPINsLockTheGallery() async throws {
        backend.shares = [share]
        let path = "/g/\(share.token)/api/login"
        try await run { client in
            for _ in 0..<4 {
                let result = try await client.status(path, "POST", body: #"{"pin":"000000"}"#)
                #expect(result == 401)
            }
            #expect(try await client.status(path, "POST", body: #"{"pin":"000000"}"#) == 429)
            // Even the right PIN has to wait now.
            #expect(try await client.status(path, "POST", body: #"{"pin":"123456"}"#) == 429)
        }
        let access = AccessControl(), now = Date.now
        for _ in 0..<5 { _ = await access.signIn(area: "a", given: "x", expected: "y", now: now) }
        guard case .granted(let session) = await access.signIn(area: "a", given: "y", expected: "y", now: now.addingTimeInterval(61)) else { Issue.record("still locked"); return }
        #expect(await access.isSignedIn(session, area: "a", now: now.addingTimeInterval(100)))
        #expect(await !access.isSignedIn(session, area: "b", now: now.addingTimeInterval(100)))
        #expect(await !access.isSignedIn(session, area: "a", now: now.addingTimeInterval(13 * 3600)))
    }

    @Test func aGuestCannotGuessThePINOfTheClient() async {
        let access = AccessControl(), now = Date.now
        for _ in 0..<4 { _ = await access.signIn(area: "a", given: "x", expected: "client", guest: "guest", now: now) }
        guard case .granted = await access.signIn(area: "a", given: "guest", expected: "client", guest: "guest", now: now) else { Issue.record("guest refused"); return }
        guard case .locked = await access.signIn(area: "a", given: "x", expected: "client", guest: "guest", now: now) else { Issue.record("not locked"); return }
        // Forgotten a day later.
        guard case .wrong = await access.signIn(area: "a", given: "x", expected: "client", guest: "guest", now: now.addingTimeInterval(90000)) else { Issue.record("still locked"); return }
    }

    @Test func foreignOriginsAreRefused() async throws {
        backend.shares = [share]
        let token = share.token
        try await run { client async throws in
            // DNS rebinding: a foreign domain that points to this Mac.
            #expect(try await client.status("/", host: "evil.example") == 421)
            // A tunnel that hides its own name must not look like this Mac.
            #expect(try await client.send("/", more: ["X-Forwarded-For": "203.0.113.5"]).status == 421)
            // Forms on foreign websites cannot send the marker.
            #expect(try await client.send("/api/login", "POST", body: #"{"code":"geheim22"}"#, more: [:]).status == 403)
        }
        guard let address = GalleryServer.localAddresses().first else { return }
        // The network is closed until it is opened, and client links never work without HTTPS.
        try await run { client async throws in #expect(try await client.status("/", host: address) == 421) }
        try await run(.init(port: 0, allowsNetwork: true)) { client async throws in
            #expect(try await client.status("/", host: address) == 200)
            #expect(try await client.status("/g/\(token)", host: address) == 403)
        }
    }

    @Test func startsAndStops() async throws {
        let server = GalleryServer(backend: backend), port = Int.random(in: 20000..<60000)
        try await server.start(.init(port: port))
        let url = URL(string: "http://127.0.0.1:\(port)/")!
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: url)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let second = GalleryServer(backend: backend)
        await #expect(throws: GalleryServerError.self) { try await second.start(.init(port: port)) }
        await server.stop()
        await #expect(throws: URLError.self) { try await URLSession(configuration: .ephemeral).data(from: url) }
    }
}
