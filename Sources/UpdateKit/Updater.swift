import CryptoKit
import Foundation
import Security

/// A build that CI published for a commit on `main`.
public struct AvailableUpdate: Sendable, Equatable {
    public var build: Int
    public var notes: String
    public var download: URL
    public var sha256: String
}

public enum UpdateError: LocalizedError, Equatable {
    case unreachable, damaged, notReplaceable
    public var errorDescription: String? {
        switch self {
        case .unreachable: "GitHub ist nicht erreichbar."
        case .damaged: "Die geladene Version ist beschädigt oder stammt nicht aus der richtigen Quelle. Es wurde nichts geändert."
        case .notReplaceable: "Bewege die App in den Ordner „Programme“ und versuche es erneut."
        }
    }
}

public enum Updater {
    static let latest = URL(string: "https://api.github.com/repos/niklaskoskowski/FramIQ/releases/latest")!
    static let asset = "FramIQ.zip"

    private struct Release: Decodable {
        struct Asset: Decodable { var name: String; var browser_download_url: URL; var digest: String? }
        var tag_name: String
        var body: String?
        var assets: [Asset]
    }

    /// Asks GitHub for the newest build. Sends nothing about the user or the photos.
    public static func check(currentBuild: Int) async throws -> AvailableUpdate? {
        var request = URLRequest(url: latest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { throw UpdateError.unreachable }
        // No release yet
        if status == 404 { return nil }
        guard status == 200 else { throw UpdateError.unreachable }
        return try update(from: data, currentBuild: currentBuild)
    }

    static func update(from data: Data, currentBuild: Int) throws -> AvailableUpdate? {
        guard let release = try? JSONDecoder().decode(Release.self, from: data) else { throw UpdateError.unreachable }
        guard release.tag_name.hasPrefix("build-"), let build = Int(release.tag_name.dropFirst(6)), build > currentBuild else { return nil }
        // Without a checksum from GitHub there is no way to trust the file.
        guard let file = release.assets.first(where: { $0.name == asset }), let digest = file.digest, digest.hasPrefix("sha256:"),
              file.browser_download_url.scheme == "https", file.browser_download_url.host() == "github.com" else { throw UpdateError.damaged }
        return AvailableUpdate(build: build, notes: release.body ?? "", download: file.browser_download_url, sha256: String(digest.dropFirst(7)).lowercased())
    }

    /// Downloads, checks and swaps the app. The old app stays in place unless every check passes.
    public static func install(_ update: AvailableUpdate, replacing app: URL) async throws {
        let files = FileManager.default
        // macOS runs apps from a read-only copy until they have been moved once.
        guard !app.path.contains("/AppTranslocation/"), files.isWritableFile(atPath: app.deletingLastPathComponent().path),
              let folder = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true) else {
            throw UpdateError.notReplaceable
        }
        defer { try? files.removeItem(at: folder) }

        guard let (download, _) = try? await URLSession(configuration: .ephemeral).download(from: update.download) else { throw UpdateError.unreachable }
        let archive = folder.appending(path: asset)
        try files.moveItem(at: download, to: archive)
        let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
        guard digest == update.sha256 else { throw UpdateError.damaged }

        let unpacked = folder.appending(path: "unpacked")
        try await unpack(archive, to: unpacked)
        guard let new = try files.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }),
              isValid(new, build: update.build, identifier: Bundle(url: app)?.bundleIdentifier) else { throw UpdateError.damaged }
        do { _ = try files.replaceItemAt(app, withItemAt: new) } catch { throw UpdateError.notReplaceable }
    }

    private static func unpack(_ archive: URL, to folder: URL) async throws {
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, folder.path]
        ditto.standardError = FileHandle.nullDevice
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            ditto.terminationHandler = { $0.terminationStatus == 0 ? done.resume() : done.resume(throwing: UpdateError.damaged) }
            do { try ditto.run() } catch { ditto.terminationHandler = nil; done.resume(throwing: error) }
        }
    }

    private static func isValid(_ app: URL, build: Int, identifier: String?) -> Bool {
        // Read directly: `Bundle` caches by path.
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier, info["CFBundleIdentifier"] as? String == identifier, info["CFBundleVersion"] as? String == String(build) else { return false }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode), nil) == errSecSuccess
    }

    /// Opens the app again as soon as this process has ended.
    public static func relaunchAfterExit(_ app: URL) throws {
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$2""#, "sh", String(getpid()), app.path]
        try shell.run()
    }
}
