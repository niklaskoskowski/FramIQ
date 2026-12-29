import Foundation
import FramIQCore

public enum GenreProfile: String, Codable, Sendable, CaseIterable, Identifiable {
    case balanced, wedding, portrait, family, newborn, boudoir, school, concert, sports, animals
    public var id: String { rawValue }
    /// 0 keeps a lot, 100 keeps only the best.
    public var strictness: Double {
        switch self {
        case .wedding, .family: 35
        case .newborn, .boudoir: 45
        case .portrait: 60
        case .school: 75
        case .balanced: 50
        case .concert: 55
        case .animals: 70
        case .sports: 85
        }
    }
    public var minimumKept: Int { self == .wedding || self == .family ? 2 : 1 }
    /// Sleeping babies and closed eyes on purpose are no mistakes.
    public var checksEyes: Bool { self != .newborn && self != .boudoir }
}

public struct CullSettings: Codable, Sendable, Hashable {
    public var strictness: Double
    public var minimumKept: Int
    /// Without these, closed eyes or blur neither count against a photo nor lead to a warning.
    public var checksEyes = true
    public var checksSharpness = true
    /// Keeps only the best of several nearly identical photos, even if they are not from the same series.
    public var rejectsDuplicates = true
    /// Photos kept at least of everyone in the project. 0 turns this off.
    public var minimumPerPerson = 0
    public init(strictness: Double, minimumKept: Int) { self.strictness = strictness; self.minimumKept = minimumKept }
    public init(profile: GenreProfile) {
        self.init(strictness: profile.strictness, minimumKept: profile.minimumKept)
        checksEyes = profile.checksEyes
    }
    /// Another kind of shoot, with the choices that do not depend on it.
    public func changed(to profile: GenreProfile) -> CullSettings {
        var new = CullSettings(profile: profile)
        (new.checksSharpness, new.rejectsDuplicates, new.minimumPerPerson) = (checksSharpness, rejectsDuplicates, minimumPerPerson)
        return new
    }
    /// What is not checked is the same for every photo, so it cannot decide anything.
    func judged(_ scores: [String: Scores]) -> [String: Scores] {
        guard !checksEyes || !checksSharpness else { return scores }
        return scores.mapValues {
            var own = $0
            if !checksEyes { own.eyesOpen = 1 }
            if !checksSharpness { own.sharpness = 1 }
            return own
        }
    }
    /// How far behind the best photo another one may be and still be kept.
    var margin: Double { (100 - min(max(strictness, 0), 100)) / 100 * 0.2 }
}

public enum CullReason: Sendable, Hashable {
    case bracket, panorama, single, notAnalyzed, target, overTarget, best, closeSecond, minimum, person, duplicate, eyesClosed, lessSharp, badExposure, weaker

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
        case .person: "Mindestanzahl der Person"
        case .duplicate: "Doppelt vorhanden"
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

/// How many photos of someone should be kept at least.
public struct PersonGoal: Sendable, Hashable {
    public var photoIDs: Set<String>
    public var minimum: Int
    public init(photoIDs: Set<String>, minimum: Int) { self.photoIDs = photoIDs; self.minimum = minimum }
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
                            settings: CullSettings, weights: ScoreWeights? = nil, people: [PersonGoal] = []) -> [Proposal] {
        let scores = settings.judged(scores)
        var plan = seriesPlan(groups: groups, scores: scores, decisions: decisions, settings: settings, weights: weights)
        guard settings.rejectsDuplicates || !people.isEmpty else { return plan }
        let place = Dictionary(uniqueKeysWithValues: plan.enumerated().map { ($1.photoID, $0) })
        func isKept(_ id: String) -> Bool { place[id].map { plan[$0].verdict == .keep } ?? (decisions[id]?.verdict == .keep) }
        let sets = Set(groups.filter(\.kind.isSet).flatMap(\.photoIDs))
        if settings.rejectsDuplicates {
            for group in groups where group.kind == .duplicate {
                let kept = group.photoIDs.filter(isKept)
                // A photo the user kept wins, then the best one.
                let first = kept.first { place[$0] == nil } ?? ranking(kept, scores: scores, weights: weights).first
                for id in kept where id != first && !sets.contains(id) {
                    if let index = place[id] { (plan[index].verdict, plan[index].reason) = (.reject, .duplicate) }
                }
            }
        }
        for goal in people {
            var missing = goal.minimum - goal.photoIDs.count(where: isKept)
            guard missing > 0 else { continue }
            let spare = goal.photoIDs.filter { id in place[id].map { plan[$0].verdict == .reject && plan[$0].reason != .duplicate } ?? false }
            for id in ranking(spare.sorted(), scores: scores, weights: weights) where missing > 0 {
                let index = place[id]!
                (plan[index].verdict, plan[index].reason) = (.keep, .person)
                missing -= 1
            }
        }
        return plan
    }

    private static func seriesPlan(groups: [PhotoGroup], scores: [String: Scores], decisions: [String: Decision],
                                   settings: CullSettings, weights: ScoreWeights?) -> [Proposal] {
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
