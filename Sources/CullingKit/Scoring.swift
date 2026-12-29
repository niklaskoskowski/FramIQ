import Foundation
import FramIQCore

public enum Scoring {
    /// An unmeasured value must not look good, so it counts as below average.
    static let unknown = 0.3
    /// Kept low on purpose: laughing narrows the eyes too, and a rejected good photo is the worst mistake.
    public static let closedEyes = 0.2
    public static let blurredFace = 0.35

    /// 40 % overall, 25 % aesthetics, 20 % sharpness, 15 % open eyes (start weights from Facet).
    /// Photos without main faces have no eye score; the other weights are scaled up instead.
    public static func total(_ s: Scores) -> Double {
        let overall = mean([s.sharpness, s.exposure, s.aesthetics] + (s.mainFaceCount > 0 ? [s.faceQuality] : []))
        var sum = 0.40 * overall + 0.25 * (s.aesthetics ?? unknown) + 0.20 * (s.sharpness ?? unknown)
        var weight = 0.85
        if s.mainFaceCount > 0 {
            sum += 0.15 * (s.eyesOpen ?? unknown)
            weight = 1
        }
        return sum / weight
    }

    /// The same score with weights learned from the user's own choices.
    public static func total(_ s: Scores, weights: ScoreWeights?) -> Double {
        guard let weights else { return total(s) }
        let values = ScoreWeights.values(of: s)
        let used = weights.values.indices.filter { values[$0] != nil }
        let sum = used.reduce(0) { $0 + weights.values[$1] }
        guard sum > 0 else { return total(s) }
        return used.reduce(0) { $0 + weights.values[$1] * values[$1]! } / sum
    }

    private static func mean(_ values: [Double?]) -> Double {
        values.reduce(0) { $0 + ($1 ?? unknown) } / Double(values.count)
    }

    /// Only faces at least 80 % as tall as the largest one count.
    public static func markMainFaces(_ faces: [Face]) -> [Face] {
        let tallest = faces.map(\.height).max() ?? 0
        return faces.map { var face = $0; face.isMain = face.height >= tallest * 0.8; return face }
    }

    /// One closed pair of eyes matters in a group photo, so the worst face weighs as much as the average.
    public static func eyesOpen(_ faces: [Face]) -> Double? {
        let values = faces.filter(\.isMain).map(\.eyesOpen)
        let known = values.compactMap(\.self)
        guard let worst = known.min(), known.count == values.count else { return nil }
        return (worst + known.reduce(0, +) / Double(known.count)) / 2
    }
}

/// How much each measurement counts. Never negative, sum 1.
public struct ScoreWeights: Codable, Sendable, Hashable {
    /// Aesthetics, sharpness, exposure, face quality, open eyes.
    public var values: [Double]
    public static let count = 5
    /// What the standard formula amounts to for photos with faces.
    public static let standard = ScoreWeights([0.35, 0.30, 0.10, 0.10, 0.15])

    public init(_ values: [Double]) {
        let positive = values.map { max($0, 0) }, sum = positive.reduce(0, +)
        self.values = sum > 0 ? positive.map { $0 / sum } : Self.standard.values
    }

    /// `nil` where a value does not apply: photos without main faces have no face values.
    public static func values(of s: Scores) -> [Double?] {
        let unknown = Scoring.unknown
        return [s.aesthetics ?? unknown, s.sharpness ?? unknown, s.exposure ?? unknown]
            + (s.mainFaceCount > 0 ? [s.faceQuality ?? unknown, s.eyesOpen ?? unknown] : [nil, nil])
    }
}
