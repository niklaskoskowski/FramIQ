import CullingKit
import Foundation
import FramIQCore
import Testing
@testable import StyleKit

/// Always the same sequence, so the tests cannot fail by chance.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
}

struct TasteTests {
    private func series(_ count: Int, seed: UInt64 = 7, better: (Scores) -> Double) -> [Taste.Series] {
        var dice = Dice(state: seed)
        return (0..<count).compactMap { number in
            let scores = (0..<4).map { i -> Scores in
                func value() -> Double { Double.random(in: 0...1, using: &dice) }
                return Scores(photoID: "\(number)-\(i)", aesthetics: value(), sharpness: value(), exposure: value(), faceQuality: value(), eyesOpen: value(), mainFaceCount: 1)
            }
            let best = scores.max { better($0) < better($1) }!.photoID
            return Taste.Series(id: "\(number)", photos: scores.map { ($0, Decision(photoID: $0.photoID, verdict: $0.photoID == best ? .keep : .reject, byUser: true)) })
        }
    }

    @Test func learnsWhatTheUserCaresAbout() throws {
        var taste = Taste()
        taste.update(project: "a", with: series(80) { $0.exposure! })
        let result = try #require(taste.result), weights = try #require(result.weights)
        #expect(weights.values[2] == weights.values.max())
        #expect(result.accuracy > result.standardAccuracy + 0.1)
        #expect(abs(weights.values.reduce(0, +) - 1) < 1e-9 && weights.values.allSatisfy { $0 >= 0 })
    }

    @Test func keepsTheStandardFormulaWithoutGoodReason() {
        var taste = Taste()
        taste.update(project: "a", with: series(5) { $0.exposure! })
        #expect(taste.result == nil)
        taste.update(project: "a", with: series(60) { Scoring.total($0) })
        #expect(taste.result?.weights == nil)
        var dice = Dice(state: 99)
        taste.update(project: "a", with: series(60) { _ in Double.random(in: 0...1, using: &dice) })
        #expect(taste.result?.weights == nil)
    }

    @Test func onlyOwnDecisionsCount() {
        let scores = [Scores(photoID: "a"), Scores(photoID: "b")]
        #expect(Taste.Series(id: "x", photos: scores.map { ($0, Decision(photoID: $0.photoID, verdict: $0.photoID == "a" ? .keep : .reject)) }) == nil)
        #expect(Taste.Series(id: "x", photos: scores.map { ($0, Decision(photoID: $0.photoID, verdict: .keep, byUser: true)) }) == nil)
    }

    @Test func standardWeightsMatchTheFormula() {
        let scores = Scores(photoID: "a", aesthetics: 0.3, sharpness: 0.9, exposure: 0.5, faceQuality: 0.7, eyesOpen: 0.2, mainFaceCount: 2)
        #expect(abs(Scoring.total(scores) - Scoring.total(scores, weights: .standard)) < 1e-9)
    }
}

struct StyleTests {
    /// `dark` photos and bright ones lie in different directions.
    private func embedding(_ kind: Int, _ dice: inout Dice) -> [Float] { (0..<32).map { ($0 % 2 == kind ? 1 : 0) + Float.random(in: -0.15...0.15, using: &dice) } }

    private func examples(_ count: Int, shoots: Int = 5, final: (Int, inout Dice) -> Adjustments) -> [String: Style.Example] {
        var dice = Dice(state: 3), result: [String: Style.Example] = [:]
        for i in 0..<count {
            let kind = i % 2, vector = embedding(kind, &dice)
            result["\(i)"] = Style.Example(shoot: "s\(i % shoots)", embedding: vector, final: final(kind, &dice), auto: .neutral)
        }
        return result
    }

    @Test func fewEditsBecomeOnePreset() {
        var style = Style(), dice = Dice(state: 5)
        style.update(project: "p", with: examples(20) { _, _ in var a = Adjustments(); a.contrast = 30; a.bands[2].saturation = -20; a.curve[0] = 0.05; return a })
        #expect(style.result?.method == .preset)
        var auto = Adjustments(); auto.exposure = 0.5
        let result = style.apply(to: auto, embedding: embedding(0, &dice))
        #expect(result.exposure == 0.5 && result.contrast == 30 && result.bands[2].saturation == -20 && abs(result.curve[0] - 0.05) < 1e-9)
    }

    @Test func manyEditsDependOnThePhoto() {
        var style = Style(), dice = Dice(state: 5)
        style.update(project: "p", with: examples(150) { kind, _ in var a = Adjustments(); a.saturation = kind == 0 ? 40 : -40; return a })
        #expect(style.result?.method == .similar)
        #expect(style.apply(to: .neutral, embedding: embedding(0, &dice)).saturation > 30)
        #expect(style.apply(to: .neutral, embedding: embedding(1, &dice)).saturation < -30)
    }

    @Test func hundredsOfEditsMayUseAModel() {
        var style = Style(), dice = Dice(state: 5)
        style.update(project: "p", with: examples(520) { kind, dice in var a = Adjustments(); a.saturation = (kind == 0 ? 40 : -40) + Double.random(in: -20...20, using: &dice); return a })
        #expect(style.isUsable)
        #expect(style.apply(to: .neutral, embedding: embedding(0, &dice)).saturation > 25)
    }

    @Test func staysOffWithoutAPattern() {
        var style = Style()
        style.update(project: "p", with: examples(60) { _, dice in var a = Adjustments(); a.contrast = Double.random(in: -60...60, using: &dice); return a })
        #expect(!style.isUsable)
        // One shoot alone cannot show whether the style fits another one.
        style.update(project: "p", with: examples(60, shoots: 1) { _, _ in var a = Adjustments(); a.contrast = 30; return a })
        #expect(style.result == nil)
        #expect(style.apply(to: .neutral, embedding: []) == .neutral)
    }

    @Test func styleFilesMoveBetweenMacs() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), store = ProfileStore(folder: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!store.loadStyle().isUsable)
        var style = Style()
        style.update(project: "p", with: examples(20) { _, _ in var a = Adjustments(); a.contrast = 30; return a })
        try store.save(style)
        var other = Style()
        other.merge(try ProfileStore.readStyle(from: folder.appending(path: "style.json")))
        #expect(other.isUsable && other.examples.count == 20)
        try store.reset()
        #expect(store.loadStyle().examples.isEmpty)
    }
}
