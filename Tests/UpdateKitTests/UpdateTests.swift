import CryptoKit
import Foundation
import Testing
@testable import UpdateKit

struct ReleaseTests {
    private func release(tag: String = "build-7", url: String = "https://github.com/niklaskoskowski/FramIQ/releases/download/build-7/FramIQ.zip", digest: String? = "sha256:AB") -> Data {
        let digest = digest.map { "\"\($0)\"" } ?? "null"
        return Data(#"{"tag_name":"\#(tag)","body":"Neu","assets":[{"name":"FramIQ.zip","browser_download_url":"\#(url)","digest":\#(digest)}]}"#.utf8)
    }

    @Test func offersOnlyNewerBuilds() throws {
        #expect(try Updater.update(from: release(), currentBuild: 6)?.sha256 == "ab")
        #expect(try Updater.update(from: release(), currentBuild: 7) == nil)
        #expect(try Updater.update(from: release(tag: "v2.0"), currentBuild: 6) == nil)
    }

    @Test func refusesFilesItCannotTrust() {
        #expect(throws: UpdateError.damaged) { try Updater.update(from: release(digest: nil), currentBuild: 1) }
        #expect(throws: UpdateError.damaged) { try Updater.update(from: release(url: "https://example.com/FramIQ.zip"), currentBuild: 1) }
        #expect(throws: UpdateError.damaged) { try Updater.update(from: release(url: "http://github.com/FramIQ.zip"), currentBuild: 1) }
    }
}

final class InstallTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "FramIQUpdate-\(UUID().uuidString)")
    private var installed: URL { folder.appending(path: "Installed/Test.app") }
    deinit { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    private func run(_ tool: String, _ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func makeApp(at url: URL, build: Int, identifier: String = "test.app") throws {
        let binary = url.appending(path: "Contents/MacOS/Test")
        try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: binary)
        let info = ["CFBundleIdentifier": identifier, "CFBundleVersion": String(build), "CFBundleExecutable": "Test", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appending(path: "Contents/Info.plist"))
        #expect(try run("/usr/bin/codesign", "--force", "--sign", "-", url.path) == 0)
    }

    private func update(build: Int, identifier: String = "test.app", tamper: Bool = false) throws -> AvailableUpdate {
        try makeApp(at: installed, build: 1)
        let new = folder.appending(path: "New/Test.app"), archive = folder.appending(path: "FramIQ.zip")
        try makeApp(at: new, build: build, identifier: identifier)
        if tamper { try Data("changed".utf8).write(to: new.appending(path: "Contents/MacOS/Test")) }
        #expect(try run("/usr/bin/ditto", "-c", "-k", "--keepParent", new.path, archive.path) == 0)
        let digest = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        return AvailableUpdate(build: 2, notes: "", download: archive, sha256: digest)
    }

    private var installedBuild: String? { NSDictionary(contentsOf: installed.appending(path: "Contents/Info.plist"))?["CFBundleVersion"] as? String }

    @Test func replacesTheApp() async throws {
        try await Updater.install(try update(build: 2), replacing: installed)
        #expect(installedBuild == "2")
        #expect(try run("/usr/bin/codesign", "--verify", "--strict", installed.path) == 0)
    }

    @Test func keepsTheOldAppWhenAnythingIsWrong() async throws {
        var wrong = try update(build: 2)
        wrong.sha256 = String(repeating: "0", count: 64)
        await #expect(throws: UpdateError.damaged) { try await Updater.install(wrong, replacing: self.installed) }
        #expect(installedBuild == "1")
    }

    @Test func refusesAnotherApp() async throws {
        let update = try update(build: 2, identifier: "other.app")
        await #expect(throws: UpdateError.damaged) { try await Updater.install(update, replacing: self.installed) }
        #expect(installedBuild == "1")
    }

    @Test func refusesAWrongBuildNumber() async throws {
        let update = try update(build: 9)
        await #expect(throws: UpdateError.damaged) { try await Updater.install(update, replacing: self.installed) }
        #expect(installedBuild == "1")
    }

    @Test func refusesABrokenSignature() async throws {
        let update = try update(build: 2, tamper: true)
        await #expect(throws: UpdateError.damaged) { try await Updater.install(update, replacing: self.installed) }
        #expect(installedBuild == "1")
    }
}
