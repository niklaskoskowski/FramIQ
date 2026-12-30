import CryptoKit
import Foundation

/// Just enough of an SSH server for one login with a password. Behind it runs the real `sftp-server` of macOS.
final class SSHServer: @unchecked Sendable {
    let port: Int
    private let listener: Int32, folder: URL, user: String, password: String, identity: Curve25519.Signing.PrivateKey

    init(folder: URL, user: String, password: String, port: Int = 0) throws {
        (self.folder, self.user, self.password) = (folder, user, password)
        identity = Curve25519.Signing.PrivateKey()
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
            Darwin.bind(listener, pointer, size) == 0 && listen(listener, 4) == 0 && getsockname(listener, pointer, &size) == 0
        } }
        guard bound else { throw POSIXError(.EADDRINUSE) }
        self.listener = listener
        self.port = Int(in_port_t(bigEndian: address.sin_port))
        Thread.detachNewThread { [listener, folder, user, password, identity] in
            while case let client = accept(listener, nil, nil), client >= 0 {
                Thread.detachNewThread { try? Session(client, folder, user, password, identity).serve() }
            }
        }
    }
    func stop() { shutdown(listener, SHUT_RDWR); close(listener) }

    private final class Session: @unchecked Sendable {
        private struct Ended: Error {}
        private struct Direction { var key: SymmetricKey, nonce: Data }
        private let socket: Int32, folder: URL, user: String, password: String, identity: Curve25519.Signing.PrivateKey
        private let lock = NSLock()
        private var incoming: Direction?, outgoing: Direction?, channel: UInt32 = 0

        init(_ socket: Int32, _ folder: URL, _ user: String, _ password: String, _ identity: Curve25519.Signing.PrivateKey) {
            (self.socket, self.folder, self.user, self.password, self.identity) = (socket, folder, user, password, identity)
            var yes: Int32 = 1
            setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        }

        func serve() throws {
            defer { close(socket) }
            let ours = "SSH-2.0-FramIQTest"
            try write(Data((ours + "\r\n").utf8))
            var line = Data()
            while !line.hasSuffix("\n") { line += try read(1) }
            let theirs = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .newlines)
            let hello = Data([20]) + Data(repeating: 7, count: 16)
                + ["curve25519-sha256", "ssh-ed25519", "aes256-gcm@openssh.com", "aes256-gcm@openssh.com", "hmac-sha2-256", "hmac-sha2-256", "none", "none", "", ""].map(string).joined()
                + Data(count: 5)
            try send(hello)
            let clientHello = try receive()
            var request = Reader(try receive())
            guard try request.byte() == 30 else { throw Ended() }
            let theirPoint = try request.string(), secret = Curve25519.KeyAgreement.PrivateKey()
            let shared = number(try secret.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirPoint)).withUnsafeBytes { Data($0) })
            let hostKey = string("ssh-ed25519") + string(identity.publicKey.rawRepresentation), point = secret.publicKey.rawRepresentation
            let transcript = string(theirs) + string(ours) + string(clientHello) + string(hello) + string(hostKey) + string(theirPoint) + string(point) + shared
            let hash = Data(SHA256.hash(data: transcript))
            try send(Data([31]) + string(hostKey) + string(point) + string(string("ssh-ed25519") + string(try identity.signature(for: hash))))
            try send(Data([21]))
            func derived(_ letter: String) -> Data { Data(SHA256.hash(data: shared + hash + Data(letter.utf8) + hash)) }
            outgoing = Direction(key: SymmetricKey(data: derived("D")), nonce: derived("B").prefix(12))
            guard try receive().first == 21 else { throw Ended() }
            incoming = Direction(key: SymmetricKey(data: derived("C")), nonce: derived("A").prefix(12))

            let sftp = Process(), input = Pipe(), output = Pipe()
            sftp.executableURL = URL(filePath: "/usr/libexec/sftp-server")
            sftp.arguments = ["-d", folder.path]
            (sftp.standardInput, sftp.standardOutput, sftp.standardError) = (input, output, FileHandle.nullDevice)
            defer { if sftp.isRunning { sftp.terminate() } }
            var isSignedIn = false
            while true {
                var message = Reader(try receive())
                switch try message.byte() {
                case 1: return
                case 5: try send(Data([6]) + string(try message.string()))
                case 50:
                    let name = try message.string()
                    _ = try message.string()
                    let method = try message.string()
                    if method == Data("password".utf8) {
                        _ = try message.byte()
                        isSignedIn = try name == Data(user.utf8) && message.string() == Data(password.utf8)
                    }
                    try send(isSignedIn ? Data([52]) : Data([51]) + string("password") + Data([0]))
                case 80: try send(Data([82]))
                case 90 where isSignedIn:
                    _ = try message.string()
                    channel = try message.number()
                    try send(Data([91]) + number(channel) + number(0) + number(0x7fff_0000) + number(32768))
                case 94: _ = try message.number(); try input.fileHandleForWriting.write(contentsOf: message.string())
                case 96: try input.fileHandleForWriting.close()
                case 97: return
                case 98:
                    _ = try message.number()
                    let kind = try message.string(), wantsReply = try message.byte() == 1
                    guard kind == Data("subsystem".utf8) else { if wantsReply { try send(Data([100]) + number(channel)) }; continue }
                    try sftp.run()
                    try send(Data([99]) + number(channel))
                    Thread.detachNewThread { [self] in
                        while case let data = output.fileHandleForReading.availableData, !data.isEmpty {
                            for start in stride(from: 0, to: data.count, by: 16000) { try? send(Data([94]) + number(channel) + string(data.dropFirst(start).prefix(16000))) }
                        }
                        sftp.waitUntilExit()
                        try? send(Data([98]) + number(channel) + string("exit-status") + Data([0]) + number(UInt32(sftp.terminationStatus)))
                        try? send(Data([97]) + number(channel))
                    }
                default: break
                }
            }
        }

        // MARK: Packets

        private func send(_ payload: Data) throws {
            lock.lock(); defer { lock.unlock() }
            let block = outgoing == nil ? 8 : 16, extra = outgoing == nil ? 5 : 1
            var padding = block - (payload.count + extra) % block
            if padding < 4 { padding += block }
            let length = number(UInt32(payload.count + padding + 1)), body = Data([UInt8(padding)]) + payload + Data(count: padding)
            guard let direction = outgoing else { return try write(length + body) }
            let box = try AES.GCM.seal(body, using: direction.key, nonce: .init(data: direction.nonce), authenticating: length)
            advance(&outgoing!.nonce)
            try write(length + box.ciphertext + box.tag)
        }

        private func receive() throws -> Data {
            let length = try read(4), count = Int(length.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard count < 300_000 else { throw Ended() }
            var body = try read(count)
            if let direction = incoming {
                body = try AES.GCM.open(.init(nonce: .init(data: direction.nonce), ciphertext: body, tag: read(16)), using: direction.key, authenticating: length)
                advance(&incoming!.nonce)
            }
            return Data(body.dropFirst().dropLast(Int(body[body.startIndex])))
        }

        /// The last eight bytes count the packets.
        private func advance(_ nonce: inout Data) {
            var bytes = [UInt8](nonce), index = 11
            while index > 3 { bytes[index] &+= 1; if bytes[index] != 0 { break }; index -= 1 }
            nonce = Data(bytes)
        }

        private func read(_ count: Int) throws -> Data {
            var bytes = [UInt8](repeating: 0, count: count), done = 0
            while done < count {
                let part = bytes.withUnsafeMutableBytes { recv(socket, $0.baseAddress! + done, count - done, 0) }
                guard part > 0 else { throw Ended() }
                done += part
            }
            return Data(bytes)
        }
        private func write(_ data: Data) throws {
            var done = 0
            while done < data.count {
                let part = data.withUnsafeBytes { Darwin.send(socket, $0.baseAddress! + done, data.count - done, 0) }
                guard part > 0 else { throw Ended() }
                done += part
            }
        }

        private func number(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
        /// A large positive number, without leading zeros.
        private func number(_ bytes: Data) -> Data {
            let short = bytes.drop { $0 == 0 }
            return string((short.first ?? 0) >= 128 ? Data([0]) + short : Data(short))
        }
        private func string(_ data: Data) -> Data { number(UInt32(data.count)) + data }
        private func string(_ text: String) -> Data { string(Data(text.utf8)) }

        private struct Reader {
            var rest: Data
            init(_ data: Data) { rest = data }
            mutating func take(_ count: Int) throws -> Data {
                guard rest.count >= count else { throw Ended() }
                defer { rest = Data(rest.dropFirst(count)) }
                return Data(rest.prefix(count))
            }
            mutating func byte() throws -> UInt8 { try take(1)[0] }
            mutating func number() throws -> UInt32 { try take(4).reduce(0) { $0 << 8 | UInt32($1) } }
            mutating func string() throws -> Data { try take(Int(number())) }
        }
    }
}

private extension Data {
    func hasSuffix(_ text: String) -> Bool { suffix(text.utf8.count) == Data(text.utf8) }
}
