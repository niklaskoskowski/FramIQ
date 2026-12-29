import CommonCrypto
import CryptoKit
import Foundation

/// Takes a connection to another Mac, in a file that only opens with its password.
public enum SiteTransfer {
    public enum Problem: LocalizedError {
        case unreadable, wrongPassword
        public var errorDescription: String? {
            switch self {
            case .unreadable: "Das ist keine gesicherte Verbindung."
            case .wrongPassword: "Das Passwort stimmt nicht."
            }
        }
    }
    public static let fileExtension = "framiqserver"
    private struct Contents: Codable { var site: Site; var keys: SiteKeys }
    private struct File: Codable { var format = "framiq-server"; var salt: Data; var rounds: Int; var contents: Data }

    public static func pack(_ site: Site, _ keys: SiteKeys, password: String) throws -> Data {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }, rounds = 600_000
        let sealed = try AES.GCM.seal(JSONEncoder().encode(Contents(site: site, keys: keys)), using: key(password, salt, rounds)).combined!
        return try JSONEncoder().encode(File(salt: salt, rounds: rounds, contents: sealed))
    }

    public static func unpack(_ data: Data, password: String) throws -> (site: Site, keys: SiteKeys) {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.format == "framiq-server", (100_000...10_000_000).contains(file.rounds) else { throw Problem.unreadable }
        guard let opened = try? AES.GCM.open(.init(combined: file.contents), using: key(password, file.salt, file.rounds)) else { throw Problem.wrongPassword }
        guard let contents = try? JSONDecoder().decode(Contents.self, from: opened) else { throw Problem.unreadable }
        return (contents.site, contents.keys)
    }

    /// Slow on purpose, so trying out passwords takes long.
    private static func key(_ password: String, _ salt: Data, _ rounds: Int) throws -> SymmetricKey {
        var key = [UInt8](repeating: 0, count: 32)
        let text = Array(password.precomposedStringWithCanonicalMapping.utf8).map { CChar(bitPattern: $0) }
        guard CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), text, text.count, Array(salt), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &key, key.count) == kCCSuccess else { throw Problem.unreadable }
        return SymmetricKey(data: key)
    }
}
