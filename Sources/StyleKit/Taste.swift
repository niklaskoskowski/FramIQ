import CullingKit
import Foundation
import FramIQCore

/// Learns from the user's own choices which measurements matter to them.
public struct Taste: Codable, Sendable {
    /// One series the user decided on. Holds measurements only, no photos and no names.
    public struct Series: Codable, Sendable, Hashable {
        public struct Item: Codable, Sendable, Hashable {
            var values: [Double?]
            /// Higher is better: rejected 0, kept 1, plus stars.
            var grade: Int
        }
        public var id: String
        var items: [Item]

        /// `nil` if the user made no difference between the photos.
        public init?(id: String, photos: [(scores: Scores, decision: Decision)]) {
            let own = photos.filter { $0.decision.byUser && $0.decision.verdict != .undecided || $0.decision.stars > 0 }
            items = own.map { Item(values: ScoreWeights.values(of: $0.scores), grade: ($0.decision.verdict == .keep ? 1 : 0) + $0.decision.stars) }
            guard Set(items.map(\.grade)).count > 1 else { return nil }
            self.id = id
        }
    }

    public struct Result: Codable, Sendable, Hashable {
        /// Share of pairs put into the user's order, measured on series that were not used for learning.
        public var accuracy: Double
        public var standardAccuracy: Double
        /// `nil` until the learned weights are clearly better than the standard formula.
        public var weights: ScoreWeights?
    }

    public private(set) var series: [String: Series] = [:]
    public private(set) var result: Result?
    /// Fewer series would only teach coincidences.
    public static let minimumSeries = 15

    public init() {}

    /// Replaces what is known about a project and learns again.
    public mutating func update(project: String, with new: [Series]) {
        series = series.filter { !$0.key.hasPrefix(project + "/") }
        for item in new { series[project + "/" + item.id] = item }
        learn()
    }

    mutating func learn() {
        let all = series.sorted { $0.key < $1.key }.map(\.value)
        guard all.count >= Self.minimumSeries else { result = nil; return }
        var learned = 0.0, standard = 0.0
        let folds = 5
        for fold in 0..<folds {
            let test = all.enumerated().filter { $0.offset % folds == fold }.map(\.element)
            let weights = Self.fit(all.enumerated().filter { $0.offset % folds != fold }.map(\.element))
            learned += test.reduce(0) { $0 + Self.agreement($1, weights) }
            standard += test.reduce(0) { $0 + Self.agreement($1, .standard) }
        }
        let count = Double(all.count)
        (learned, standard) = (learned / count, standard / count)
        // Small gains may be luck; the bar is lower the more series there are.
        let isBetter = learned - standard > max(0.02, 0.35 / count.squareRoot())
        result = Result(accuracy: learned, standardAccuracy: standard, weights: isBetter ? Self.fit(all) : nil)
    }

    private static func pairs(_ series: Series) -> [(better: [Double?], worse: [Double?])] {
        series.items.flatMap { a in series.items.filter { a.grade > $0.grade }.map { (a.values, $0.values) } }
    }
    private static func difference(_ pair: (better: [Double?], worse: [Double?])) -> [Double] {
        zip(pair.better, pair.worse).map { a, b in a.flatMap { a in b.map { a - $0 } } ?? 0 }
    }

    /// Share of the pairs of one series that `weights` puts in the right order.
    static func agreement(_ series: Series, _ weights: ScoreWeights) -> Double {
        let pairs = pairs(series).map(difference)
        let right = pairs.reduce(0.0) { sum, d in
            let margin = zip(d, weights.values).reduce(0) { $0 + $1.0 * $1.1 }
            return sum + (margin > 1e-9 ? 1 : margin < -1e-9 ? 0 : 0.5)
        }
        return right / Double(pairs.count)
    }

    /// Logistic regression on pairs. Starts at the standard formula and is held close to it while there is little data.
    static func fit(_ all: [Series]) -> ScoreWeights {
        let sharpness = 12.0, anchor = ScoreWeights.standard.values
        var weights = anchor
        for step in 0..<400 {
            var gradient = [Double](repeating: 0, count: ScoreWeights.count)
            for series in all {
                let pairs = pairs(series).map(difference)
                // Every series counts the same, however many photos it has.
                for d in pairs {
                    let margin = zip(d, weights).reduce(0) { $0 + $1.0 * $1.1 } * sharpness
                    let push = sharpness / (1 + exp(margin)) / Double(pairs.count)
                    for i in gradient.indices { gradient[i] += push * d[i] }
                }
            }
            let rate = 0.02 / (1 + Double(step) / 100)
            for i in weights.indices { weights[i] += rate * (gradient[i] / Double(all.count) - (weights[i] - anchor[i]) * 10 / Double(all.count)) }
            weights = ScoreWeights(weights).values
        }
        return ScoreWeights(weights)
    }
}
