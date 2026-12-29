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
