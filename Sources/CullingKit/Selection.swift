import Foundation
import FramIQCore

/// A flaw in a photo that is kept anyway, because there is no better one of the same moment.
public enum PhotoWarning: Sendable, Hashable {
    case eyesClosed, blurred, badExposure
    public var text: String {
        switch self {
        case .eyesClosed: "Augen zu oder Blick nach unten"
        case .blurred: "Unscharf"
        case .badExposure: "Stark über- oder unterbelichtet"
        }
    }
}

extension AutoCull {
    /// Only clear cases: a wrong warning costs a look, but many of them make people ignore the right ones.
    public static func flaw(in scores: Scores) -> PhotoWarning? {
        if scores.mainFaceCount > 0, let eyes = scores.eyesOpen, eyes < Scoring.closedEyes { return .eyesClosed }
        if let sharpness = scores.sharpness, sharpness < Scoring.blurredFace { return .blurred }
        if let exposure = scores.exposure, exposure < 0.3 { return .badExposure }
        return nil
    }

    /// Flaws of the best photo of each series. Nothing better exists there, so the user should look.
    public static func warnings(groups: [PhotoGroup], scores: [String: Scores], settings: CullSettings = CullSettings(profile: .balanced), weights: ScoreWeights? = nil) -> [String: PhotoWarning] {
        let scores = settings.judged(scores)
        return Dictionary(groups.filter { $0.kind == .burst }.compactMap { group in
            guard let best = ranking(group.photoIDs, scores: scores, weights: weights).first, let flaw = scores[best].flatMap(flaw) else { return nil }
            return (best, flaw)
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Dry run that ends with exactly `target` kept photos, if there are that many.
    /// Own decisions, brackets and panoramas stay and count. People get their photos first, as far as the target allows.
    public static func plan(target: Int, groups: [PhotoGroup], scores: [String: Scores], decisions: [String: Decision],
                            settings: CullSettings = CullSettings(profile: .balanced), weights: ScoreWeights? = nil, people: [PersonGoal] = []) -> [Proposal] {
        let scores = settings.judged(scores)
        func isOpen(_ id: String) -> Bool { !(decisions[id]?.byUser ?? false) }
        let series = groups.filter { GroupKind.series.contains($0.kind) }
        let sets = Set(series.filter(\.kind.isSet).flatMap(\.photoIDs))
        let all = series.flatMap(\.photoIDs)
        let fixed = all.filter { isOpen($0) ? sets.contains($0) : decisions[$0]?.verdict == .keep }
        let open = all.filter { isOpen($0) && !sets.contains($0) }
        let forPeople = cover(people, limit: target - fixed.count, kept: Set(fixed), from: open, series: series, scores: scores, weights: weights)
        let taken = fixed + forPeople, rest = open.filter { !forPeople.contains($0) }
        let chosen = Set(forPeople + Picker(groups: groups, scores: scores, weights: weights, taken: taken, total: target).pick(target - taken.count, from: rest))
        let keptAnyway = Set(fixed)

        return series.flatMap { group -> [Proposal] in
            let best = ranking(group.photoIDs.filter { chosen.contains($0) || keptAnyway.contains($0) }, scores: scores, weights: weights).first
            return group.photoIDs.filter(isOpen).map { id in
                func proposal(_ verdict: Verdict, _ reason: CullReason) -> Proposal { Proposal(photoID: id, groupID: group.id, verdict: verdict, reason: reason) }
                if group.kind.isSet { return proposal(.keep, group.kind == .bracket ? .bracket : .panorama) }
                guard let own = scores[id] else { return proposal(.undecided, .notAnalyzed) }
                if forPeople.contains(id), id != best { return proposal(.keep, .person) }
                if chosen.contains(id) { return proposal(.keep, id == best && group.photoIDs.count > 1 ? .best : .target) }
                return proposal(.reject, best.flatMap { scores[$0] }.map { weakness(of: own, comparedTo: $0) } ?? .overTarget)
            }
        }
    }

    /// As few photos as possible that give everyone their minimum. A photo with several people counts for all of them.
    private static func cover(_ people: [PersonGoal], limit: Int, kept: Set<String>, from open: [String], series: [PhotoGroup],
                              scores: [String: Scores], weights: ScoreWeights?) -> [String] {
        var missing = people.map { $0.minimum - $0.photoIDs.intersection(kept).count }, chosen: [String] = []
        let place = Dictionary(series.enumerated().flatMap { index, group in group.photoIDs.map { ($0, index) } }, uniquingKeysWith: { first, _ in first })
        var used: [Int: Int] = [:], waiting = open.filter { id in scores[id] != nil && people.contains { $0.photoIDs.contains(id) } }
        while chosen.count < limit, missing.contains(where: { $0 > 0 }) {
            func value(_ id: String) -> Double {
                let helps = people.indices.count { missing[$0] > 0 && people[$0].photoIDs.contains(id) }
                guard helps > 0, let own = scores[id] else { return -.infinity }
                return Double(helps) * 0.3 + Scoring.total(own, weights: weights) - (flaw(in: own) == nil ? 0 : 0.2) - 0.3 * Double(place[id].flatMap { used[$0] } ?? 0)
            }
            let values = waiting.map(value)
            guard let index = values.indices.max(by: { values[$0] < values[$1] }), values[index] > -.infinity else { break }
            let id = waiting.remove(at: index)
            chosen.append(id)
            if let place = place[id] { used[place, default: 0] += 1 }
            for person in people.indices where people[person].photoIDs.contains(id) { missing[person] -= 1 }
        }
        return chosen
    }

    /// The best photos of the whole shoot for a first look: one per motif, spread over all scenes, without flaws.
    /// Chooses among kept photos, or among everything as long as nothing is kept.
    public static func highlights(_ count: Int? = nil, groups: [PhotoGroup], scores: [String: Scores], decisions: [String: Decision], weights: ScoreWeights? = nil) -> [String] {
        let series = groups.filter { GroupKind.series.contains($0.kind) }, sets = Set(series.filter(\.kind.isSet).flatMap(\.photoIDs))
        let open = series.flatMap(\.photoIDs).filter { !sets.contains($0) && decisions[$0]?.verdict != .reject }
        let kept = open.filter { decisions[$0]?.verdict == .keep }
        let pool = kept.isEmpty ? open : kept
        let good = pool.filter { id in scores[id].map { flaw(in: $0) == nil && !$0.isUtility } ?? false }
        let count = count ?? min(max(Int((Double(pool.count) * 0.1).rounded()), 5), 30)
        return Picker(groups: groups, scores: scores, weights: weights, taken: [], total: count, allowsRepeats: false).pick(count, from: good)
    }
}

/// Picks photos one after another: good ones first, but every scene gets its share and repeats lose value.
private struct Picker {
    private struct Entry { var id: String; var order: Int; var base: Double; var series, similar, scene: Int? }
    private let totals: [String: Double]
    private let series: [String: Int], similar: [String: Int], scene: [String: Int]
    /// How many photos each scene should end up with. Scenes count by their series, so a long burst does not make a scene important.
    private let quota: [Double]
    private var inSeries: [Int], inSimilar: [Int], inScene: [Int]
    private let allowsRepeats: Bool

    init(groups: [PhotoGroup], scores: [String: Scores], weights: ScoreWeights?, taken: [String], total: Int, allowsRepeats: Bool = true) {
        self.allowsRepeats = allowsRepeats
        // A blurred photo or closed eyes only make it if there is hardly anything else.
        totals = scores.mapValues { Scoring.total($0, weights: weights) - (AutoCull.flaw(in: $0) == nil ? 0 : 0.2) }
        func places(_ kinds: Set<GroupKind>) -> (of: [String: Int], count: Int) {
            let chosen = groups.filter { kinds.contains($0.kind) }
            return (Dictionary(chosen.enumerated().flatMap { index, group in group.photoIDs.map { ($0, index) } }, uniquingKeysWith: { first, _ in first }), chosen.count)
        }
        let series = places(GroupKind.series), similar = places([.similar]), scenes = places([.scene])
        (self.series, self.similar, scene) = (series.of, similar.of, scenes.of)
        inSeries = Array(repeating: 0, count: series.count)
        inSimilar = Array(repeating: 0, count: similar.count)
        inScene = Array(repeating: 0, count: scenes.count)
        var seriesOfScene = Array(repeating: Set<Int>(), count: scenes.count)
        for (id, place) in series.of { if let scene = scenes.of[id] { seriesOfScene[scene].insert(place) } }
        let all = Double(max(seriesOfScene.reduce(0) { $0 + $1.count }, 1))
        quota = seriesOfScene.map { max(Double($0.count) / all * Double(max(total, 0)), 0.001) }
        for (order, id) in taken.enumerated() { note(entry(id, order)) }
    }

    private func entry(_ id: String, _ order: Int) -> Entry { Entry(id: id, order: order, base: totals[id] ?? 0, series: series[id], similar: similar[id], scene: scene[id]) }

    private mutating func note(_ entry: Entry) {
        if let place = entry.series { inSeries[place] += 1 }
        if let place = entry.similar { inSimilar[place] += 1 }
        if let place = entry.scene { inScene[place] += 1 }
    }

    private func value(_ entry: Entry) -> Double {
        var value = entry.base
        if let place = entry.series { value -= 0.3 * Double(inSeries[place]) }
        if let place = entry.similar { value -= 0.06 * Double(inSimilar[place]) }
        if let place = entry.scene {
            if inScene[place] == 0 { value += 0.2 }
            value += 0.15 * max(-1, 1 - Double(inScene[place]) / quota[place])
        }
        return value
    }

    private func isRepeat(_ entry: Entry) -> Bool { entry.series.map { inSeries[$0] > 0 } ?? false || entry.similar.map { inSimilar[$0] > 0 } ?? false }

    func pick(_ count: Int, from ids: [String]) -> [String] {
        var picker = self, result: [String] = []
        var waiting = ids.enumerated().filter { totals[$0.element] != nil }.map { entry($0.element, $0.offset) }
        while result.count < count, !waiting.isEmpty {
            var next = 0, best = -Double.infinity
            for index in waiting.indices {
                let value = picker.value(waiting[index])
                if value > best || (value == best && waiting[index].order < waiting[next].order) { (best, next) = (value, index) }
            }
            let entry = waiting[next]
            waiting.swapAt(next, waiting.count - 1)
            waiting.removeLast()
            if !allowsRepeats && picker.isRepeat(entry) { continue }
            result.append(entry.id)
            picker.note(entry)
        }
        return result
    }
}
