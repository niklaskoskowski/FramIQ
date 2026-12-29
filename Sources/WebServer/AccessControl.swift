import Foundation
import FramIQCore

/// Sessions and wrong attempts. Kept in memory, so stopping the server signs everyone out.
actor AccessControl {
    enum Outcome: Equatable { case granted(session: String), wrong, locked(seconds: Int) }
    private struct Attempts { var failures = 0; var lockedUntil = Date.distantPast; var last = Date.distantPast }

    struct Session: Sendable { var area: String; var role: GalleryRole; var mayDownload = false; var expires: Date }
    private var sessions: [String: Session] = [:]
    private var attempts: [String: Attempts] = [:]
    private static let allowedFailures = 5
    static let sessionLength: TimeInterval = 12 * 3600

    /// Counted per area and not per address: behind a tunnel every visitor has the same address.
    func signIn(area: String, given: String, expected: String, guest: String? = nil, now: Date = .now) -> Outcome {
        // Always compares both, so the time does not tell which one was close.
        let isClient = Secret.matches(given, expected), isGuest = guest.map { Secret.matches(given, $0) } ?? false
        if let refusal = refusal(area: area, isRight: isClient || isGuest, clears: isClient, now: now) { return refusal }
        sessions = sessions.filter { $0.value.expires > now }
        let session = Secret.token()
        sessions[session] = Session(area: area, role: isClient ? .client : .guest, expires: now.addingTimeInterval(Self.sessionLength))
        return .granted(session: session)
    }

    /// Allows downloads for a session that is already signed in.
    func unlock(_ session: String, given: String, expected: String, now: Date = .now) -> Outcome {
        guard let area = sessions[session]?.area else { return .wrong }
        if let refusal = refusal(area: "download " + area, isRight: Secret.matches(given, expected), clears: true, now: now) { return refusal }
        sessions[session]?.mayDownload = true
        return .granted(session: session)
    }

    /// Counts wrong attempts, and forgets them a day after the last one. `nil` if the attempt was right and in time.
    /// - Parameter clears: whether a right attempt starts from zero again. Otherwise a guest could sign in after every four guesses at the PIN of the client.
    private func refusal(area: String, isRight: Bool, clears: Bool, now: Date) -> Outcome? {
        var own = attempts[area] ?? Attempts()
        if own.last < now.addingTimeInterval(-86400) { own = Attempts() }
        guard own.lockedUntil <= now else { return .locked(seconds: Int(own.lockedUntil.timeIntervalSince(now).rounded(.up))) }
        guard isRight else {
            own.failures += 1
            own.last = now
            if own.failures >= Self.allowedFailures {
                // 1, 2, 4 … minutes, at most an hour.
                let pause = min(60 * pow(2, Double(own.failures - Self.allowedFailures)), 3600)
                own.lockedUntil = now.addingTimeInterval(pause)
            }
            attempts[area] = own
            return own.lockedUntil > now ? .locked(seconds: Int(own.lockedUntil.timeIntervalSince(now))) : .wrong
        }
        if clears { attempts[area] = nil }
        return nil
    }

    func session(_ session: String?, area: String, now: Date = .now) -> Session? {
        guard let session, let known = sessions[session], known.area == area, known.expires > now else { return nil }
        return known
    }
    func isSignedIn(_ session: String?, area: String, now: Date = .now) -> Bool { self.session(session, area: area, now: now) != nil }
}
