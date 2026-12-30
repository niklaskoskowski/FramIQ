import Foundation

public enum SiteInstallerError: LocalizedError {
    case signIn, unreachable, certificate, hostKey, folder, other(String)
    public var errorDescription: String? {
        switch self {
        case .signIn: "Der Server hat Benutzername oder Passwort nicht angenommen."
        case .unreachable: "Der Server ist nicht erreichbar. Prüfe den Namen des Servers und die Art des Zugangs."
        case .certificate: "Das Zertifikat des Servers passt nicht zu seinem Namen. Trage den Servernamen ein, den dein Anbieter für FTP nennt."
        case .hostKey: "Der Server hat einen anderen Schlüssel als beim letzten Mal. Frage deinen Anbieter, bevor du dich wieder verbindest."
        case .folder: "Der Ordner auf dem Server lässt sich nicht öffnen oder anlegen."
        case .other(let text): text.isEmpty ? "Die Datei konnte nicht hochgeladen werden." : text
        }
    }
}

/// Copies one file to a server with the tools of macOS, always encrypted.
public enum SiteInstaller {
    public static func upload(_ data: Data, named name: String = SiteFile.name, access: Site.Access, password: String) async throws {
        try await upload(data, named: name, access: access, password: password, knownHosts: nil)
    }

    /// - Parameter knownHosts: Tests keep their servers out of the user's own list.
    static func upload(_ data: Data, named name: String = SiteFile.name, access: Site.Access, password: String, knownHosts: URL?) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "framiq-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: name)
        try data.write(to: file)
        // Line breaks would add commands of their own.
        guard ![access.host, access.user, access.folder, password].contains(where: { $0.contains(where: \.isNewline) }), !access.host.isEmpty, !access.host.hasPrefix("-") else { throw SiteInstallerError.unreachable }
        switch access.kind {
        case .ftps: try await ftps(file, access, password)
        case .sftp: try await sftp(file, access, password, folder, knownHosts)
        }
    }

    private static func ftps(_ file: URL, _ access: Site.Access, _ password: String) async throws {
        // The configuration goes in through a pipe, so the password never shows up in the list of processes.
        func quoted(_ text: String) -> String { "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
        let parts = access.folder.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "" }
        let configuration = """
        url = \(quoted("ftp://" + access.host + "/" + (parts + [file.lastPathComponent]).joined(separator: "/")))
        user = \(quoted(access.user + ":" + password))
        upload-file = \(quoted(file.path))
        ssl-reqd
        ftp-create-dirs
        silent
        show-error
        connect-timeout = 20
        max-time = 120

        """
        let result = try await run("/usr/bin/curl", ["-q", "-K", "-"], input: configuration)
        switch result.status {
        case 0: return
        case 67: throw SiteInstallerError.signIn
        case 6, 7, 28, 35, 64: throw SiteInstallerError.unreachable
        case 51, 60: throw SiteInstallerError.certificate
        case 9, 25: throw SiteInstallerError.folder
        default: throw SiteInstallerError.other(result.errors.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private static func sftp(_ file: URL, _ access: Site.Access, _ password: String, _ folder: URL, _ knownHosts: URL?) async throws {
        // ssh asks this little program for the password. The password itself is only in its environment.
        let helper = folder.appending(path: "answer.sh")
        try "#!/bin/sh\nprintf '%s\\n' \"$FRAMIQ_ANSWER\"\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        func quoted(_ text: String) -> String { "\"" + text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"") + "\"" }
        var commands = "", path = access.folder.hasPrefix("/") ? "/" : ""
        for part in access.folder.split(separator: "/") {
            path += (path.isEmpty || path.hasSuffix("/") ? "" : "/") + part
            // The minus lets it go on if the folder is already there.
            commands += "-mkdir \(quoted(path))\n"
        }
        if !path.isEmpty { commands += "cd \(quoted(path))\n" }
        commands += "put \(quoted(file.path)) \(quoted(file.lastPathComponent))\n"
        let host = access.host.split(separator: ":", maxSplits: 1).map(String.init), port = host.count == 2 ? host[1] : "22"
        let options = ["BatchMode=no", "StrictHostKeyChecking=accept-new", "NumberOfPasswordPrompts=1", "PreferredAuthentications=password,keyboard-interactive", "PubkeyAuthentication=no", "ConnectTimeout=20", "User=\(access.user)"]
            + (knownHosts.map { ["UserKnownHostsFile=\($0.path)"] } ?? [])
        let result = try await run("/usr/bin/sftp", options.flatMap { ["-o", $0] } + ["-P", port, "-b", "-", host[0]], input: commands,
                                   environment: ["SSH_ASKPASS": helper.path, "SSH_ASKPASS_REQUIRE": "force", "FRAMIQ_ANSWER": password, "DISPLAY": ":0"])
        guard result.status != 0 else { return }
        let errors = result.errors.lowercased()
        if errors.contains("permission denied (") || errors.contains("too many authentication") { throw SiteInstallerError.signIn }
        if errors.contains("identification has changed") || errors.contains("host key verification failed") { throw SiteInstallerError.hostKey }
        if errors.contains("could not resolve") || errors.contains("connection refused") || errors.contains("timed out") || errors.contains("connection closed") { throw SiteInstallerError.unreachable }
        if errors.contains("no such file") || errors.contains("permission denied") || errors.contains("couldn't") { throw SiteInstallerError.folder }
        throw SiteInstallerError.other(result.errors.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @concurrent private static func run(_ tool: String, _ arguments: [String], input: String, environment: [String: String] = [:]) async throws -> (status: Int32, errors: String) {
        let process = Process(), stdin = Pipe(), stderr = Pipe()
        process.executableURL = URL(filePath: tool)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        (process.standardInput, process.standardOutput, process.standardError) = (stdin, FileHandle.nullDevice, stderr)
        try process.run()
        try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try? stdin.fileHandleForWriting.close()
        let errors = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, errors)
    }
}
