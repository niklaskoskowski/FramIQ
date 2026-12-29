import CryptoKit
import Foundation
import FramIQCore

public enum SiteError: LocalizedError, Equatable {
    case unreachable, missing, notRunning, oldPHP(String), lacks(String), foreignKey, notWritable, isOpen, isFull, refused(Int), damaged, noPhotos, noOriginals(Int)

    public var errorDescription: String? {
        switch self {
        case .unreachable: "Der Webserver antwortet nicht. Prüfe die Adresse und die Internetverbindung."
        case .missing: "Unter dieser Adresse liegt keine \(SiteFile.name). Prüfe die Adresse und den Ordner auf dem Server."
        case .notRunning: "Der Webserver führt \(SiteFile.name) nicht aus. Schalte bei deinem Anbieter PHP 8.1 oder neuer ein."
        case .oldPHP(let version): "Auf dem Webserver läuft PHP \(version). Nötig ist PHP 8.1 oder neuer."
        case .lacks(let name): name.hasPrefix("sodium") ? "Auf dem Webserver fehlt die PHP-Erweiterung „sodium“. Schalte sie bei deinem Anbieter ein." : "Der Webserver erlaubt die PHP-Funktion „\(name)“ nicht. Frage deinen Anbieter danach."
        case .foreignKey: "Der Webserver nimmt keine Befehle von diesem Mac an. Lege die \(SiteFile.name) von diesem Mac noch einmal auf den Server."
        case .notWritable: "Der Webserver darf in dem Ordner nichts speichern. Erlaube PHP, neben \(SiteFile.name) zu schreiben."
        case .isOpen: "Der Webserver sperrt den Ordner mit den Fotos nicht. Dort veröffentlicht \(AppInfo.name) keine Galerien."
        case .isFull: "Der Webserver konnte die Datei nicht speichern. Vielleicht ist der Speicherplatz voll."
        case .refused(let status): "Der Webserver hat die Anfrage abgelehnt (Fehler \(status))."
        case .noPhotos: "Keines der Fotos ist gerade erreichbar. Schließe die Festplatte mit den Originalen an."
        case .noOriginals(let count): "\(count == 1 ? "Ein Original ist" : "\(count) Originale sind") gerade nicht erreichbar, deshalb können Kunden \(count == 1 ? "das Foto" : "die Fotos") nicht herunterladen. Schließe die Festplatte an und versuche es noch einmal. Auf dem Webserver bleibt bis dahin die bisherige Galerie."
        case .damaged: "Ein Foto kam beschädigt auf dem Webserver an. Versuche es noch einmal."
        }
    }
}

/// Talks to `framiq.php`. Every request is signed and counts only once.
public actor SiteClient {
    public nonisolated let site: Site
    private let keys: SiteKeys
    private let session: URLSession
    /// Clock of the server minus the clock of this Mac.
    private var offset: TimeInterval?
    /// Bytes in one request. Gets smaller if the server refuses.
    private var chunk: Int?

    public init(site: Site, keys: SiteKeys) {
        self.site = site; self.keys = keys
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    // MARK: Checking

    struct Hello: Decodable { var framiq: Int; var time: TimeInterval; var php: String; var isSupported: Bool; var missing: [String] }

    /// Anyone may ask this. Finds out whether the file is there and runs.
    @discardableResult func hello() async throws -> Hello {
        let (data, status) = try await load(URLRequest(url: address([("p", "hello")])))
        guard let hello = try? JSONDecoder().decode(Hello.self, from: data) else {
            if data.starts(with: Data("<?php".utf8)) { throw SiteError.notRunning }
            throw status == 200 || status == 404 ? SiteError.missing : SiteError.refused(status)
        }
        guard hello.isSupported else { throw SiteError.oldPHP(hello.php) }
        if let missing = hello.missing.first { throw SiteError.lacks(missing) }
        offset = hello.time - Date.now.timeIntervalSince1970
        return hello
    }

    /// Everything that must be right before photos go there.
    /// - Returns: whether the file on the server is older than the one in this app.
    public func check() async throws -> Bool {
        let hello = try await hello()
        let report = try await report()
        // Without a signature and without cookies, like a stranger.
        var request = URLRequest(url: site.address.deletingLastPathComponent().appending(path: "\(site.store)/test.php"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, _) = try await load(request)
        guard data.range(of: Data(report.mark.utf8)) == nil else { throw SiteError.isOpen }
        return hello.framiq < SiteFile.version
    }

    private struct Report: Decodable { var mark: String; var chunk: Int }
    private func report() async throws -> Report {
        let report: Report = try await send("check")
        chunk = max(min(4 << 20, report.chunk), 64 << 10)
        return report
    }

    // MARK: Galleries

    public struct Status: Decodable, Sendable {
        public struct Pick: Decodable, Sendable { public var isLiked: Bool; public var comment: String }
        public var visits: Int
        public var lastVisit: Date?
        public var downloaded: [String]
        public var picks: [String: Pick]
    }
    private struct Done: Decodable { var isDone: Bool }

    /// Names of the files that are already there, with their checksums.
    public func files(token: String) async throws -> [String: String] {
        struct Answer: Decodable { var files: [String: String] }
        return try await (send("files", [("gallery", Site.closedName(token))]) as Answer).files
    }

    public enum Size: String, Sendable { case small, large, download }
    public static func fileName(_ photoID: String, _ size: Size) -> String { "\(photoID)-\(size.rawValue)" }
    public static func checksum(_ data: Data) -> String { SHA256.hash(data: data).hex }

    public func upload(_ data: Data, name: String, token: String) async throws { try await put(data, name: name, folder: Site.closedName(token)) }

    /// Makes the gallery visible, or changes it. All photos must be there already.
    public func publish(_ share: Share, photos: [GalleryPage.Item]) async throws {
        struct Gallery: Encodable { var title: String; var pin: String; var expires: Int; var photos: [Item]; var settings: GallerySettings }
        struct Item: Encodable { var id: String; var width: Int; var height: Int }
        let gallery = Gallery(title: share.title, pin: share.pin, expires: Int(share.expiresAt.timeIntervalSince1970), photos: photos.map { .init(id: $0.id, width: $0.width, height: $0.height) }, settings: share.settings)
        let _: Done = try await send("publish", [("gallery", Site.closedName(share.token))], body: JSONEncoder().encode(gallery))
    }

    /// What happened in the galleries, by link.
    public func status(tokens: [String]) async throws -> [String: Status] {
        struct Answer: Decodable { var galleries: [String: Status] }
        let names = Dictionary(tokens.map { (Site.closedName($0), $0) }, uniquingKeysWith: { first, _ in first })
        let answer: Answer = try await send("status", body: JSONEncoder().encode(["galleries": Array(names.keys)]))
        return Dictionary(uniqueKeysWithValues: answer.galleries.compactMap { name, status in names[name].map { ($0, status) } })
    }

    /// Removes the gallery with all its photos from the server.
    public func delete(token: String) async throws { let _: Done = try await send("delete", [("gallery", Site.closedName(token))]) }

    /// One page with links to several galleries.
    public func collect(token: String, title: String, galleries: [String]) async throws {
        struct Collection: Encodable { var title: String; var galleries: [String] }
        let _: Done = try await send("collect", [("list", Site.closedName(token))], body: JSONEncoder().encode(Collection(title: title, galleries: galleries)))
    }

    // MARK: Projects

    public struct StoredProject: Codable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var savedAt: Date
        var file: Data
        /// The project file as it was saved.
        public var contents: Data { file }
    }

    /// The server only gets an encrypted file.
    public func store(project id: String, name: String, file: Data) async throws {
        let packed = try JSONEncoder().encode(StoredProject(id: id, name: name, savedAt: .now, file: (file as NSData).compressed(using: .lzfse) as Data))
        try await put(keys.seal(packed), name: Self.projectName(id), folder: "projects")
    }
    public func projects() async throws -> [StoredProject] {
        struct Answer: Decodable { var files: [String: String] }
        let names = try await (send("files", [("gallery", "projects")]) as Answer).files.keys.sorted()
        var found: [StoredProject] = []
        for name in names {
            let (data, _) = try await raw("get", [("gallery", "projects"), ("name", name)])
            guard let opened = try? keys.open(data), var project = try? JSONDecoder().decode(StoredProject.self, from: opened), let file = try? (project.file as NSData).decompressed(using: .lzfse) as Data else { continue }
            project.file = file
            found.append(project)
        }
        return found.sorted { $0.savedAt > $1.savedAt }
    }
    public func deleteProject(_ id: String) async throws { let _: Done = try await send("delete", [("gallery", "projects"), ("name", Self.projectName(id))]) }
    private static func projectName(_ id: String) -> String { String(SHA256.hash(data: Data(id.utf8)).hex.prefix(32)) + "-project" }

    // MARK: Requests

    /// In parts below the limit of the server. Continues where an earlier attempt stopped.
    private func put(_ data: Data, name: String, folder: String) async throws {
        struct Answer: Decodable { var size: Int; var isDone: Bool }
        let sum = Self.checksum(data)
        var position = 0, failures = 0
        while true {
            try Task.checkCancellation()
            if chunk == nil { _ = try await report() }
            let used = chunk ?? 1 << 20, part = data[(data.startIndex + position)..<min(data.startIndex + position + used, data.endIndex)]
            do {
                let answer: Answer = try await send("put", [("gallery", folder), ("name", name), ("offset", "\(position)"), ("total", "\(data.count)"), ("sum", sum)], body: Data(part))
                if answer.isDone { return }
                guard answer.size <= data.count, answer.size != position || failures < 3 else { throw SiteError.damaged }
                if answer.size == position { failures += 1 }
                position = answer.size
            } catch SiteError.refused(413) where used > 64 << 10 {
                chunk = min(chunk ?? used, max(used / 2, 64 << 10))
            } catch let error as SiteError where failures < 3 && [.unreachable, .damaged, .refused(500), .refused(502), .refused(503), .refused(504), .refused(520), .refused(522), .refused(524)].contains(error) {
                failures += 1
                // The part may have arrived although the answer did not. The server says where to go on.
                if error == .damaged { position = 0 }
                try await Task.sleep(for: .seconds(Double(1 << failures)))
            }
        }
    }

    private func send<Answer: Decodable>(_ action: String, _ parameters: [(String, String)] = [], body: Data = Data()) async throws -> Answer {
        let (data, status) = try await raw(action, parameters, body: body)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let answer = try? decoder.decode(Answer.self, from: data) else { throw SiteError.refused(status) }
        return answer
    }

    private func raw(_ action: String, _ parameters: [(String, String)] = [], body: Data = Data()) async throws -> (Data, Int) {
        if offset == nil { try await hello() }
        let url = address([("p", "owner-" + action)] + parameters), nonce = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) }).hex
        let time = "\(Int(Date.now.timeIntervalSince1970 + (offset ?? 0)))"
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(time, forHTTPHeaderField: "X-FramIQ-Time")
        request.setValue(nonce, forHTTPHeaderField: "X-FramIQ-Nonce")
        let message = ["framiq", url.query(percentEncoded: true) ?? "", time, nonce, Self.checksum(body)].joined(separator: "\n")
        request.setValue(try keys.signer.signature(for: Data(message.utf8)).hex, forHTTPHeaderField: "X-FramIQ-Signature")
        let (data, status) = try await load(request)
        switch status {
        case 200: return (data, status)
        case 401: throw SiteError.foreignKey
        case 422: throw SiteError.damaged
        case 507: throw data.range(of: Data("\"write\"".utf8)) == nil ? SiteError.isFull : SiteError.notWritable
        default: throw SiteError.refused(status)
        }
    }

    private func address(_ parameters: [(String, String)]) -> URL { site.address.appending(queryItems: parameters.map { URLQueryItem(name: $0.0, value: $0.1) }) }

    private func load(_ request: URLRequest) async throws -> (Data, Int) {
        do {
            // A redirect would drop the signature, and could lead to another server.
            let (data, response) = try await session.data(for: request, delegate: NoRedirects())
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch let error as URLError where error.code == .cancelled { throw CancellationError() } catch is URLError { throw SiteError.unreachable }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}
