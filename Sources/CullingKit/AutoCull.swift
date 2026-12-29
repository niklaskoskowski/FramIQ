import Foundation
import FramIQCore

public enum GenreProfile: String, Codable, Sendable, CaseIterable, Identifiable {
    case wedding, balanced, concert, animals, sports
    public var id: String { rawValue }
    /// 0 keeps a lot, 100 keeps only the best.
    public var strictness: Double {
        switch self {
        case .wedding: 35
        case .balanced: 50
        case .concert: 55
        case .animals: 70
        case .sports: 85
        }
    }
    public var minimumKept: Int { self == .wedding ? 2 : 1 }
}

public struct CullSettings: Sendable, Hashable {
    public var strictness: Double
    public var minimumKept: Int
    public init(strictness: Double, minimumKept: Int) { self.strictness = strictness; self.minimumKept = minimumKept }
    public init(profile: GenreProfile) { self.init(strictness: profile.strictness, minimumKept: profile.minimumKept) }
    /// How far behind the best photo another one may be and still be kept.
    var margin: Double { (100 - min(max(strictness, 0), 100)) / 100 * 0.2 }
}

public enum CullReason: Sendable, Hashable {
    case bracket, panorama, single, notAnalyzed, target, overTarget, best, closeSecond, minimum, eyesClosed, lessSharp, badExposure, weaker

    public var text: String {
        switch self {
        case .bracket: "Teil einer Belichtungsreihe"
        case .panorama: "Teil eines Panoramas"
        case .target: "Gehört zu den besten Fotos für die Zielanzahl"
        case .overTarget: "Über der Zielanzahl"
        case .single: "Einzelbild"
        case .notAnalyzed: "Konnte nicht bewertet werden, bitte prüfen"
        case .best: "Bestes Bild der Serie"
        case .closeSecond: "Knapp hinter dem besten Bild"
        case .minimum: "Mindestanzahl der Serie"
        case .eyesClosed: "Augen zu oder Blick nach unten"
        case .lessSharp: "Unschärfer als das beste Bild"
        case .badExposure: "Schlechter belichtet als das beste Bild"
        case .weaker: "Schwächer als das beste Bild"
        }
    }
}

public struct Proposal: Sendable, Hashable, Identifiable {
    public var photoID: String
    public var groupID: String
    public var verdict: Verdict
    public var reason: CullReason
    public var id: String { photoID }
}

public enum AutoCull {
    /// Best photo first. Photos without scores come last.
    public static func ranking(_ ids: [String], scores: [String: Scores], weights: ScoreWeights? = nil) -> [String] {
        let totals = Dictionary(uniqueKeysWithValues: ids.map { id in (id, scores[id].map { Scoring.total($0, weights: weights) } ?? -1) })
        return ids.enumerated().sorted {
            (-(totals[$0.element] ?? -1), $0.offset) < (-(totals[$1.element] ?? -1), $1.offset)
        }.map(\.element)
    }

    /// Dry run. Changes nothing and never touches photos a person already decided on.
    public static func plan(groups: [PhotoGroup], scores: [String: Scores], decisions: [String: Decision],
                            settings: CullSettings, weights: ScoreWeights? = nil) -> [Proposal] {
        groups.filter { GroupKind.series.contains($0.kind) }.flatMap { group -> [Proposal] in
            func isOpen(_ id: String) -> Bool { !(decisions[id]?.byUser ?? false) }
            func proposal(_ id: String, _ verdict: Verdict, _ reason: CullReason) -> Proposal {
                Proposal(photoID: id, groupID: group.id, verdict: verdict, reason: reason)
            }
            if group.kind.isSet { return group.photoIDs.filter(isOpen).map { proposal($0, .keep, group.kind == .bracket ? .bracket : .panorama) } }
            if group.photoIDs.count == 1 {
                return group.photoIDs.filter(isOpen).map {
                    scores[$0] == nil ? proposal($0, .undecided, .notAnalyzed) : proposal($0, .keep, .single)
                }
            }

            // Photos the user rejected are out of the race; photos the user kept count toward the minimum.
            let candidates = group.photoIDs.filter { isOpen($0) || decisions[$0]?.verdict == .keep }
            let ranked = ranking(candidates, scores: scores, weights: weights)
            guard let best = ranked.first(where: { scores[$0] != nil }), let bestScores = scores[best] else {
                return candidates.filter(isOpen).map { proposal($0, .undecided, .notAnalyzed) }
            }
            let bestTotal = Scoring.total(bestScores, weights: weights)
            var kept = candidates.filter { !isOpen($0) }.count
            return ranked.filter(isOpen).map { id in
                guard let own = scores[id] else { return proposal(id, .undecided, .notAnalyzed) }
                let reason: CullReason? = if id == best { .best }
                    else if bestTotal - Scoring.total(own, weights: weights) <= settings.margin { .closeSecond }
                    else if kept < settings.minimumKept { .minimum }
                    else { nil }
                if let reason { kept += 1; return proposal(id, .keep, reason) }
                return proposal(id, .reject, weakness(of: own, comparedTo: bestScores))
            }
        }
    }

    static func weakness(of own: Scores, comparedTo best: Scores) -> CullReason {
        if own.mainFaceCount > 0, let eyes = own.eyesOpen, eyes < Scoring.closedEyes, (best.eyesOpen ?? 0) > eyes { return .eyesClosed }
        let sharpness = (best.sharpness ?? 0) - (own.sharpness ?? 0)
        let exposure = (best.exposure ?? 0) - (own.exposure ?? 0)
        if max(sharpness, exposure) < 0.1 { return .weaker }
        return sharpness >= exposure ? .lessSharp : .badExposure
    }

    /// Share of bursts whose user favorite is among the top `k` of the ranking.
    public static func hitRate(groups: [PhotoGroup], scores: [String: Scores], favorites: Set<String>, top k: Int = 2, weights: ScoreWeights? = nil) -> Double? {
        let judged = groups.filter { $0.kind == .burst && $0.photoIDs.count > k && !favorites.isDisjoint(with: $0.photoIDs) }
        guard !judged.isEmpty else { return nil }
        let hits = judged.filter { !favorites.isDisjoint(with: ranking($0.photoIDs, scores: scores, weights: weights).prefix(k)) }
        return Double(hits.count) / Double(judged.count)
    }
}
