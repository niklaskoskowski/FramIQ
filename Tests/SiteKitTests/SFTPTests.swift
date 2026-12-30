import Foundation
import Testing
@testable import SiteKit

@Suite(.serialized) struct SFTPTests {
    private let root: URL, hosts: URL

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "framiq-sftp-\(UUID().uuidString)")
        (root, hosts) = (folder.appending(path: "server"), folder.appending(path: "hosts"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func upload(_ text: String, to server: SSHServer, folder: String = "www/meine fotos", password: String = "pass \"wort\" $x") async throws {
        try await SiteInstaller.upload(Data(text.utf8), access: .init(kind: .sftp, host: "127.0.0.1:\(server.port)", user: "nutzer", folder: folder), password: password, knownHosts: hosts)
    }
    private func start(port: Int = 0) throws -> SSHServer { try SSHServer(folder: root, user: "nutzer", password: "pass \"wort\" $x", port: port) }

    @Test func createsTheFolderAndReplacesTheFile() async throws {
        let server = try start()
        defer { server.stop(); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let file = root.appending(path: "www/meine fotos/framiq.php")
        try await upload("eins", to: server)
        #expect(try String(contentsOf: file, encoding: .utf8) == "eins")
        let long = String(repeating: "zwei", count: 100_000)
        try await upload(long, to: server)
        #expect(try String(contentsOf: file, encoding: .utf8) == long)
    }

    @Test func explainsWhatWentWrong() async throws {
        let server = try start()
        defer { server.stop(); try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        #expect(await problem { try await upload("x", to: server, password: "falsch") } == SiteInstallerError.signIn.errorDescription)
        // A file is where the folder should be.
        try Data().write(to: root.appending(path: "datei"))
        #expect(await problem { try await upload("x", to: server, folder: "datei/fotos") } == SiteInstallerError.folder.errorDescription)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["datei"])
    }

    @Test func refusesAServerWithAnotherKey() async throws {
        defer { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
        let first = try start()
        try await upload("eins", to: first)
        first.stop()
        let second = try start(port: first.port)
        defer { second.stop() }
        #expect(await problem { try await upload("zwei", to: second) } == SiteInstallerError.hostKey.errorDescription)
        #expect(try String(contentsOf: root.appending(path: "www/meine fotos/framiq.php"), encoding: .utf8) == "eins")
    }

    private func problem(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return error.localizedDescription }
    }
}
