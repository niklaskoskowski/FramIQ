import CryptoKit
import Foundation
import FramIQCore
import WebServer

/// A web server that shows galleries with `framiq.php`.
public struct Site: Codable, Sendable, Hashable, Identifiable {
    /// How the file gets onto the server.
    public struct Access: Codable, Sendable, Hashable {
        public enum Kind: String, Codable, Sendable, CaseIterable { case sftp, ftps }
        public var kind: Kind
        public var host: String
        public var user: String
        /// Folder on the server, seen from the folder one lands in after signing in.
        public var folder: String
        public init(kind: Kind, host: String, user: String, folder: String) { self.kind = kind; self.host = host; self.user = user; self.folder = folder }
    }
    public var id: String
    /// Address of the file.
    public var address: URL
    /// Name of the closed folder next to the file.
    public var store: String
    /// `nil` if the user copies the file there without FramIQ.
    public var access: Access?

    public init(id: String = UUID().uuidString, address: URL, store: String = "framiq-" + Secret.token(), access: Access? = nil) {
        self.id = id; self.address = address; self.store = store; self.access = access
    }

    /// Without `https://` and the name of the file.
    public var name: String { (address.host() ?? "") + (address.port.map { ":\($0)" } ?? "") + address.deletingLastPathComponent().path().trimmingSuffix("/") }

    /// Accepts what people type: with or without `https://` and the name of the file.
    public static func address(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = text.range(of: "://") {
            // Photos and PINs never travel without HTTPS, except to this Mac.
            text = String(text[start.upperBound...])
        }
        text = String(text.prefix { $0 != "?" && $0 != "#" }).trimmingSuffix("/")
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if !text.hasSuffix(".php") { text += "/\(SiteFile.name)" }
        let isLocal = text.hasPrefix("localhost") || text.hasPrefix("127.0.0.1")
        guard let url = URL(string: (isLocal ? "http://" : "https://") + text), let host = url.host(), isLocal || host.contains(".") else { return nil }
        return url
    }

    public func link(token: String) -> String { address.absoluteString + "?g=" + token }
    public func collectionLink(token: String) -> String { address.absoluteString + "?c=" + token }
    /// Folder of a gallery on the server. The file calculates the same from the link.
    static func closedName(_ token: String) -> String { String(SHA256.hash(data: Data(token.utf8)).hex.prefix(40)) }
}

/// What must stay secret about a server. Belongs in the keychain.
public struct SiteKeys: Codable, Sendable, Equatable {
    /// Signs requests. The server only knows the public half.
    var signing: Data
    /// Encrypts project files before they leave this Mac.
    var storage: Data
    /// For SFTP or FTPS.
    public var password: String

    public init(password: String = "") {
        signing = Curve25519.Signing.PrivateKey().rawRepresentation
        storage = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        self.password = password
    }
    var signer: Curve25519.Signing.PrivateKey { get throws { try .init(rawRepresentation: signing) } }
    var publicKey: String { get throws { try signer.publicKey.rawRepresentation.hex } }

    /// The same for the same project on every Mac.
    public func collectionToken(_ project: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(("collection " + project).utf8), using: SymmetricKey(data: storage)).hex.prefix(40).description
    }
    public func seal(_ data: Data) throws -> Data { try AES.GCM.seal(data, using: SymmetricKey(data: storage)).combined! }
    public func open(_ data: Data) throws -> Data { try AES.GCM.open(.init(combined: data), using: SymmetricKey(data: storage)) }
}

/// The one file that goes onto the server.
public enum SiteFile {
    public static let name = "framiq.php"
    /// Grows with every change that needs a new file on the server.
    public static let version = 1

    public static func contents(for site: Site, keys: SiteKeys) throws -> Data {
        guard let url = Bundle.module.url(forResource: "framiq", withExtension: "php", subdirectory: "Resources") else { throw CocoaError(.fileNoSuchFile) }
        let style = String(decoding: try WebFiles.data("gallery.css"), as: UTF8.self), script = String(decoding: try WebFiles.data("client.js"), as: UTF8.self)
        // Browsers keep both files for a day, a new version gets a new address.
        let build = String(SHA256.hash(data: Data((style + script).utf8)).hex.prefix(12))
        let page = try WebFiles.clientPage(language: .automatic)
            .replacing("href=\"/static/gallery.css\"", with: "href=\"?f=gallery.css&amp;v=\(build)\"")
            .replacing("<script src=\"/static/client.js\" defer></script>", with: "<meta name=\"framiq-api\" content=\"%API%\">\n<script src=\"?f=client.js&amp;v=\(build)\" defer></script>")
        let text = try String(contentsOf: url, encoding: .utf8)
            .replacing("%KEY%", with: keys.publicKey).replacing("%STORE%", with: site.store).replacing("%BUILD%", with: build)
            .replacing("%PAGE%", with: page).replacing("%STYLE%", with: style).replacing("%SCRIPT%", with: script)
        return Data(text.utf8)
    }
}

extension Sequence where Element == UInt8 {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
extension String {
    func trimmingSuffix(_ character: Character) -> String { var text = self; while text.last == character { text.removeLast() }; return text }
}
