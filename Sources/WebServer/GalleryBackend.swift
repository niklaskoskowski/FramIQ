import Foundation
import FramIQCore

/// What the server may do with the open project. Everything else in the project is out of its reach.
public protocol GalleryBackend: Sendable {
    func photos() throws -> [GalleryPhoto]
    func decide(_ photoID: String, verdict: Verdict?, stars: Int?) throws
    func share(token: String) throws -> Share?
    func picks(shareID: String) throws -> [ClientPick]
    func save(_ pick: ClientPick) throws
    /// A finished, reduced JPEG without metadata.
    func image(_ photoID: String, isLarge: Bool, watermark: String) async throws -> Data?
    /// A finished JPEG to keep, without metadata.
    func download(_ photoID: String, longEdge: Int?) async throws -> Data?
    func activity(shareID: String) throws -> GalleryActivity
    func addVisit(shareID: String) throws
    /// `false` if the limit is reached.
    func addDownload(_ photoID: String, shareID: String, limit: Int?) throws -> Bool
}

/// Deliberately without file names, paths, people and captions.
public struct GalleryPhoto: Codable, Sendable, Hashable {
    public var id: String
    public var width: Int
    public var height: Int
    public var verdict: Verdict
    public var stars: Int
    public init(id: String, width: Int, height: Int, verdict: Verdict, stars: Int) {
        self.id = id; self.width = width; self.height = height; self.verdict = verdict; self.stars = stars
    }
}

public enum Secret {
    /// Without characters that are easily confused.
    private static let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
    /// `SystemRandomNumberGenerator` is cryptographically secure on Apple platforms.
    public static func code(_ length: Int = 8) -> String { String((0..<length).map { _ in letters.randomElement()! }) }
    public static func pin() -> String { String(format: "%06d", Int.random(in: 0..<1_000_000)) }
    /// A PIN that is not used yet, because the PIN decides who someone is.
    public static func pin(besides used: [String?]) -> String { while true { let new = pin(); if !used.contains(new) { return new } } }
    /// 160 bits, impossible to guess.
    public static func token() -> String { (0..<20).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined() }

    /// Takes the same time wherever the texts differ.
    static func matches(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
