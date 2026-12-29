import Foundation
import FramIQCore
import Hummingbird
import HTTPTypes
import Logging
import NIOCore
import ServiceLifecycle

/// Shows the open project in a browser: to the photographer with a code, to clients with a link and a PIN.
public actor GalleryServer {
    public struct Configuration: Sendable, Equatable {
        public var port: Int
        /// Otherwise only this Mac can connect.
        public var allowsNetwork: Bool
        /// Name under which a tunnel such as Tailscale reaches this server with HTTPS.
        public var publicHost: String?
        public init(port: Int = 8787, allowsNetwork: Bool = false, publicHost: String? = nil) {
            self.port = port; self.allowsNetwork = allowsNetwork; self.publicHost = publicHost
        }
    }

    public nonisolated let code: String
    private let backend: any GalleryBackend
    private var service: (group: ServiceGroup, task: Task<Void, any Error>)?

    public init(backend: any GalleryBackend, code: String = Secret.code()) { self.backend = backend; self.code = code }

    /// Returns once the server accepts connections.
    public func start(_ configuration: Configuration) async throws {
        await stop()
        let (started, signal) = AsyncThrowingStream<Void, any Error>.makeStream()
        let app = Self.application(backend: backend, code: code, configuration: configuration) { signal.yield(); signal.finish() }
        var logger = Logger(label: "FramIQ.WebServer")
        logger.logLevel = .error
        let group = ServiceGroup(configuration: .init(services: [app], gracefulShutdownSignals: [], logger: logger))
        let task = Task {
            do { try await group.run() } catch { signal.finish(throwing: error); throw error }
        }
        service = (group, task)
        do { for try await _ in started { break } } catch {
            service = nil
            throw GalleryServerError.portInUse(configuration.port)
        }
    }

    public func stop() async {
        guard let service else { return }
        self.service = nil
        // Ends open connections as well, a closed project must not stay visible.
        service.task.cancel()
        _ = try? await service.task.value
    }

    static func application(backend: any GalleryBackend, code: String, configuration: Configuration, onStart: @escaping @Sendable () -> Void = {}) -> some ApplicationProtocol {
        let router = Router(context: GalleryContext.self)
        router.add(middleware: Gate(configuration: configuration))
        Routes(backend: backend, code: code, access: AccessControl(), configuration: configuration).add(to: router)
        var logger = Logger(label: "FramIQ.WebServer")
        logger.logLevel = .error
        return Application(router: router, configuration: .init(address: .hostname(configuration.allowsNetwork ? "0.0.0.0" : "127.0.0.1", port: configuration.port), serverName: nil),
                           onServerRunning: { _ in onStart() }, logger: logger)
    }

    /// Addresses under which other devices in the same network reach this Mac.
    public static func localAddresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found: [(name: String, address: String)] = []
        var next = first
        while let current = next?.pointee {
            next = current.ifa_next
            guard let address = current.ifa_addr, address.pointee.sa_family == UInt8(AF_INET), current.ifa_flags & UInt32(IFF_LOOPBACK) == 0, current.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            found.append((String(cString: current.ifa_name), String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)))
        }
        // Wi-Fi and Ethernet are called en0, en1 …; tunnels come last.
        return found.filter { !$0.address.hasPrefix("169.254.") }.sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name) }.map(\.address)
    }
}

public enum GalleryServerError: LocalizedError {
    case portInUse(Int)
    public var errorDescription: String? { switch self { case .portInUse(let port): "Port \(port) wird schon von einem anderen Programm benutzt." } }
}

struct GalleryContext: RequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?
    /// Set by `Gate`.
    var isPublic = false
    var isLocal = false
    init(source: ApplicationRequestContextSource) {
        coreContext = .init(source: source)
        remoteAddress = source.channel.remoteAddress
    }
}

/// Runs before every request: checks where it comes from and adds the security headers to every answer.
struct Gate: RouterMiddleware {
    let configuration: GalleryServer.Configuration

    func handle(_ request: Request, context: GalleryContext, next: (Request, GalleryContext) async throws -> Response) async throws -> Response {
        var context = context
        let host = Self.host(request.head.authority ?? "")
        let isLoopback = context.remoteAddress.map(Self.isLoopback) ?? true
        context.isPublic = configuration.publicHost.map { host == Self.host($0) } ?? false
        // A tunnel that hides the public name would otherwise look like this Mac.
        let isForwarded = ["x-forwarded-for", "x-forwarded-host", "forwarded", "x-real-ip"].contains { request.headers[HTTPField.Name($0)!] != nil }
        context.isLocal = isLoopback && !isForwarded && ["localhost", "127.0.0.1"].contains(host)

        var response: Response
        // Only known names are answered. Otherwise a foreign website could reach the server through its own domain.
        let isKnown = context.isLocal || (context.isPublic && isLoopback) || (configuration.allowsNetwork && !isForwarded && !context.isPublic && GalleryServer.localAddresses().contains(host))
        if !isKnown { response = Response(status: .misdirectedRequest) }
        // Browsers send this header only from the own page, because it is not a simple one.
        else if request.method != .get, request.headers[HTTPField.Name("x-framiq")!] == nil { response = Response(status: .forbidden) }
        else {
            do { response = try await next(request, context) } catch let error as HTTPError { response = Response(status: error.status) } catch { response = Response(status: .internalServerError) }
        }
        response.headers[.contentSecurityPolicy] = "default-src 'none'; img-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"
        response.headers[.xContentTypeOptions] = "nosniff"
        response.headers[HTTPField.Name("referrer-policy")!] = "no-referrer"
        response.headers[HTTPField.Name("x-robots-tag")!] = "noindex, nofollow"
        response.headers[HTTPField.Name("cross-origin-resource-policy")!] = "same-origin"
        if response.headers[.cacheControl] == nil { response.headers[.cacheControl] = "no-store" }
        return response
    }

    /// Without the port and in lower case.
    static func host(_ text: String) -> String { String(text.lowercased().prefix { $0 != ":" }) }
    static func isLoopback(_ address: SocketAddress) -> Bool {
        switch address {
        case .v4(let v4): withUnsafeBytes(of: v4.address.sin_addr) { $0[0] == 127 }
        case .v6: address.ipAddress == "::1"
        default: false
        }
    }
}
