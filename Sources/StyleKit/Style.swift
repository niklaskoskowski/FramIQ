import Foundation
import FramIQCore

/// Learns the user's own editing style from photos they marked as finished.
public struct Style: Codable, Sendable {
    /// One finished photo as numbers. The photo itself cannot be restored from them.
    public struct Example: Codable, Sendable, Hashable {
        /// Photos of one shoot resemble each other, so they are never split between learning and testing.
        public var shoot: String
        public var embedding: [Float]
        /// Sliders minus automatic correction.
        var change: [Double]
        public init(shoot: String, embedding: [Float], final: Adjustments, auto: Adjustments) {
            self.shoot = shoot
            let length = embedding.reduce(0) { $0 + $1 * $1 }.squareRoot()
            self.embedding = length > 0 ? embedding.map { $0 / length } : embedding
            change = zip(Style.sliders(final), Style.sliders(auto)).map { $0 - $1 }
        }
    }

    public enum Method: String, Codable, Sendable, CaseIterable {
        /// The same change for every photo.
        case preset
        /// The mix of the most similar own photos.
        case similar
        /// A small model of its own.
        case model
        var minimum: Int { switch self { case .preset: 10; case .similar: 100; case .model: 500 } }
    }

    public struct Result: Codable, Sendable, Hashable {
        public var method: Method?
        /// Average distance to the user's own sliders in shoots that were not used for learning.
        public var error: Double
        /// The same for automatic correction alone.
        public var autoError: Double
    }

    public private(set) var examples: [String: Example] = [:]
    public private(set) var result: Result?
    private var model: Regression?

    public init() {}
    public var isUsable: Bool { result?.method != nil }

    /// Replaces the examples of a project and learns again.
    public mutating func update(project: String, with new: [String: Example]) {
        examples = examples.filter { !$0.key.hasPrefix(project + "/") }
        for (id, example) in new { examples[project + "/" + id] = example }
        learn()
    }

    /// Adds the examples of a style file, for example from another Mac.
    public mutating func merge(_ other: Style) {
        examples.merge(other.examples) { own, _ in own }
        learn()
    }

    public func apply(to auto: Adjustments, embedding: [Float]) -> Adjustments {
        guard let method = result?.method else { return auto }
        let example = Example(shoot: "", embedding: embedding, final: auto, auto: auto)
        return Self.adjustments(auto, adding: Self.predict(example.embedding, method, sorted, model))
    }

    private var sorted: [Example] { examples.sorted { $0.key < $1.key }.map(\.value) }

    mutating func learn() {
        // Files from other versions may not fit.
        let length = examples.values.map(\.embedding.count).max() ?? 0
        examples = examples.compactMapValues { example in
            var example = example
            example.change = Self.completed(example.change)
            return example.embedding.count == length && example.change.count == Self.sliderCount ? example : nil
        }
        let all = sorted
        (model, result) = (nil, nil)
        let shoots = Set(all.map(\.shoot)).sorted()
        // With a single shoot there is nothing to test on.
        guard all.count >= Method.preset.minimum, shoots.count > 1 else { return }
        var error = 0.0, errors: [Method: Double] = [:]
        let methods = Method.allCases.filter { all.count >= $0.minimum }
        let folds = min(shoots.count, 5)
        for fold in 0..<folds {
            let held = Set(shoots.enumerated().filter { $0.offset % folds == fold }.map(\.element))
            let training = all.filter { !held.contains($0.shoot) }, test = all.filter { held.contains($0.shoot) }
            guard !training.isEmpty else { continue }
            let regression = methods.contains(.model) ? Regression(training) : nil
            for example in test {
                error += Self.size(example.change)
                for method in methods {
                    let guess = Self.predict(example.embedding, method, training, regression)
                    errors[method, default: 0] += Self.size(zip(example.change, guess).map { $0 - $1 })
                }
            }
        }
        let count = Double(all.count), best = errors.min { $0.value < $1.value }
        // Has to beat automatic correction clearly, otherwise it stays off.
        let method = best.flatMap { $0.value < error * 0.95 ? $0.key : nil }
        result = Result(method: method, error: (best?.value ?? error) / count, autoError: error / count)
        if method == .model { model = Regression(all) }
    }

    private static func predict(_ embedding: [Float], _ method: Method, _ examples: [Example], _ model: Regression?) -> [Double] {
        switch method {
        case .preset: return mean(examples.map { ($0.change, 1) })
        case .similar:
            let near = examples.map { (example: $0, closeness: Double(zip($0.embedding, embedding).reduce(0) { $0 + $1.0 * $1.1 })) }
                .sorted { $0.closeness > $1.closeness }.prefix(12)
            guard let top = near.first?.closeness else { return [] }
            return mean(near.map { ($0.example.change, exp(($0.closeness - top) * 20)) })
        case .model: return model?.predict(embedding) ?? mean(examples.map { ($0.change, 1) })
        }
    }

    private static func mean(_ items: [([Double], Double)]) -> [Double] {
        var sum = [Double](repeating: 0, count: items.first?.0.count ?? 0), weight = 0.0
        for (values, w) in items { for i in sum.indices { sum[i] += values[i] * w }; weight += w }
        return sum.map { $0 / max(weight, 1e-9) }
    }

    // MARK: Sliders as numbers

    /// Range of each slider, so one stop of exposure counts like a large move of any other slider.
    private static var paths: [(path: WritableKeyPath<Adjustments, Double>, scale: Double, limit: ClosedRange<Double>)] {
        [(\.exposure, 1, -4...4), (\.temperature, 40, -100...100), (\.tint, 40, -100...100), (\.contrast, 50, -100...100), (\.highlights, 50, -100...100),
         (\.shadows, 50, -100...100), (\.saturation, 50, -100...100), (\.grain, 60, 0...100), (\.vignette, 60, -100...100)]
    }
    private static let curveCount = Adjustments.linearCurve.count
    private static let bandCount = HueBand.allCases.count * 3
    private static var firstSliderCount: Int { paths.count + curveCount + bandCount }
    /// Came later and therefore stand at the end.
    private static var newerPaths: [(path: WritableKeyPath<Adjustments, Double>, scale: Double, limit: ClosedRange<Double>)] {
        [(\.whites, 50, -100...100), (\.blacks, 50, -100...100), (\.vibrance, 50, -100...100), (\.sharpening, 60, 0...100), (\.noiseReduction, 60, 0...100)]
    }
    private static var tones: [WritableKeyPath<Grading, ToneColor>] { [\.shadows, \.midtones, \.highlights] }
    private static var sliderCount: Int { firstSliderCount + newerPaths.count + tones.count * 3 }
    /// What was learned before the newer sliders existed did not use them.
    private static func completed(_ change: [Double]) -> [Double] {
        change.count == firstSliderCount ? change + [Double](repeating: 0, count: sliderCount - firstSliderCount) : change
    }

    private static func sliders(_ a: Adjustments) -> [Double] {
        paths.map { a[keyPath: $0.path] / $0.scale } + zip(a.curve, Adjustments.linearCurve).map { ($0 - $1) / 0.15 }
            + a.bands.flatMap { [$0.hue / 60, $0.saturation / 60, $0.luminance / 60] } + newerPaths.map { a[keyPath: $0.path] / $0.scale }
            // A hue is a direction. As two numbers, 359° and 1° are close to each other.
            + tones.flatMap { path -> [Double] in
                let tone = a.grading[keyPath: path], angle = tone.hue * .pi / 180
                return [tone.strength / 60 * cos(angle), tone.strength / 60 * sin(angle), tone.luminance / 60]
            }
    }

    static func adjustments(_ base: Adjustments, adding change: [Double]) -> Adjustments {
        let change = completed(change)
        guard change.count == sliderCount else { return base }
        var result = base
        func limited(_ value: Double, _ range: ClosedRange<Double>) -> Double { min(max(value, range.lowerBound), range.upperBound) }
        for (i, slider) in paths.enumerated() {
            let value = limited(base[keyPath: slider.path] + change[i] * slider.scale, slider.limit)
            result[keyPath: slider.path] = i == 0 ? (value * 20).rounded() / 20 : value.rounded()
        }
        for i in 0..<curveCount {
            let neutral = Adjustments.linearCurve[i]
            result.curve[i] = limited(base.curve[i] + change[paths.count + i] * 0.15, max(0, neutral - 0.25)...min(1, neutral + 0.25))
        }
        for i in result.bands.indices {
            let start = paths.count + curveCount + i * 3
            result.bands[i].hue = limited(base.bands[i].hue + change[start] * 60, -100...100).rounded()
            result.bands[i].saturation = limited(base.bands[i].saturation + change[start + 1] * 60, -100...100).rounded()
            result.bands[i].luminance = limited(base.bands[i].luminance + change[start + 2] * 60, -100...100).rounded()
        }
        for (i, slider) in newerPaths.enumerated() {
            result[keyPath: slider.path] = limited(base[keyPath: slider.path] + change[firstSliderCount + i] * slider.scale, slider.limit).rounded()
        }
        for (i, path) in tones.enumerated() {
            let start = firstSliderCount + newerPaths.count + i * 3, x = change[start], y = change[start + 1], strength = limited(hypot(x, y) * 60, 0...100).rounded()
            guard strength > 0 || abs(change[start + 2]) > 0.01 else { continue }
            let hue = atan2(y, x) * 180 / .pi
            result.grading[keyPath: path] = ToneColor(hue: strength > 0 ? (hue < 0 ? hue + 360 : hue).rounded() : 0, strength: strength, luminance: limited(change[start + 2] * 60, -100...100).rounded())
        }
        return result
    }

    private static func size(_ change: [Double]) -> Double { change.reduce(0) { $0 + $1 * $1 }.squareRoot() }
}

/// Ridge regression on a compressed version of the image description.
private struct Regression: Codable, Sendable {
    private static let inputs = 48
    private var weights: [[Double]]

    init?(_ examples: [Style.Example]) {
        let n = Self.inputs + 1, outputs = examples.first?.change.count ?? 0
        guard outputs > 0 else { return nil }
        var normal = [[Double]](repeating: [Double](repeating: 0, count: n), count: n)
        var target = [[Double]](repeating: [Double](repeating: 0, count: outputs), count: n)
        for example in examples {
            let x = Self.compressed(example.embedding)
            for i in 0..<n {
                for j in 0..<n { normal[i][j] += x[i] * x[j] }
                for k in 0..<outputs { target[i][k] += x[i] * example.change[k] }
            }
        }
        // The last input is constant and carries the average, so it is not held back.
        for i in 0..<Self.inputs { normal[i][i] += 0.02 * Double(examples.count) }
        for i in 0..<n {
            guard let pivot = (i..<n).max(by: { abs(normal[$0][i]) < abs(normal[$1][i]) }), abs(normal[pivot][i]) > 1e-12 else { return nil }
            normal.swapAt(i, pivot); target.swapAt(i, pivot)
            for row in 0..<n where row != i {
                let factor = normal[row][i] / normal[i][i]
                guard factor != 0 else { continue }
                for column in i..<n { normal[row][column] -= factor * normal[i][column] }
                for k in 0..<outputs { target[row][k] -= factor * target[i][k] }
            }
        }
        weights = (0..<n).map { i in target[i].map { $0 / normal[i][i] } }
    }

    func predict(_ embedding: [Float]) -> [Double] {
        let x = Self.compressed(embedding)
        return weights[0].indices.map { k in x.indices.reduce(0) { $0 + x[$1] * weights[$1][k] } }
    }

    /// Fixed random signs keep the distances between photos with far fewer numbers.
    private static func compressed(_ embedding: [Float]) -> [Double] {
        var result = [Double](repeating: 0, count: inputs + 1), state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for value in embedding {
            for i in 0..<inputs {
                state ^= state << 13; state ^= state >> 7; state ^= state << 17
                result[i] += state & 1 == 0 ? Double(value) : -Double(value)
            }
        }
        result[inputs] = 1
        return result
    }
}
