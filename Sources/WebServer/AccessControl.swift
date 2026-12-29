import Foundation

/// Sessions and wrong attempts. Kept in memory, so stopping the server signs everyone out.
actor AccessControl {
    enum Outcome: Equatable { case granted(session: String), wrong, locked(seconds: Int) }
    private struct Attempts { var failures = 0; var lockedUntil = Date.distantPast }

    private var sessions: [String: (area: String, expires: Date)] = [:]
    private var attempts: [String: Attempts] = [:]
    private static let allowedFailures = 5
    static let sessionLength: TimeInterval = 12 * 3600

    /// Counted per area and not per address: behind a tunnel every visitor has the same address.
    func signIn(area: String, given: String, expected: String, now: Date = .now) -> Outcome {
        var own = attempts[area] ?? Attempts()
        guard own.lockedUntil <= now else { return .locked(seconds: Int(own.lockedUntil.timeIntervalSince(now).rounded(.up))) }
        guard Secret.matches(given, expected) else {
            own.failures += 1
            if own.failures >= Self.allowedFailures {
                // 1, 2, 4 … minutes, at most an hour.
                let pause = min(60 * pow(2, Double(own.failures - Self.allowedFailures)), 3600)
                own.lockedUntil = now.addingTimeInterval(pause)
            }
            attempts[area] = own
            return own.lockedUntil > now ? .locked(seconds: Int(own.lockedUntil.timeIntervalSince(now))) : .wrong
        }
        attempts[area] = nil
        sessions = sessions.filter { $0.value.expires > now }
        let session = Secret.token()
        sessions[session] = (area, now.addingTimeInterval(Self.sessionLength))
        return .granted(session: session)
    }

    func isSignedIn(_ session: String?, area: String, now: Date = .now) -> Bool {
        guard let session, let known = sessions[session] else { return false }
        return known.area == area && known.expires > now
    }
}
