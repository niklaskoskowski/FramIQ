import Foundation
import FramIQCore
import PerformanceKit
import Testing
@testable import CullingKit

private func item(_ id: String, _ time: Double, camera: String = "A", ev: Double? = nil, vector: [Float]? = [1, 0]) -> GroupingItem {
    GroupingItem(id: id, time: Date(timeIntervalSinceReferenceDate: time), camera: camera, ev: ev, vector: vector)
}
private func ids(_ groups: [PhotoGroup], _ kind: GroupKind) -> [[String]] { groups.filter { $0.kind == kind }.map(\.photoIDs) }
private func score(_ id: String, _ value: Double, faces: Int = 0, eyes: Double? = nil, sharpness: Double? = nil) -> Scores {
    Scores(photoID: id, aesthetics: value, sharpness: sharpness ?? value, exposure: value, faceQuality: value, eyesOpen: eyes, mainFaceCount: faces)
}

struct GroupingTests {
    @Test func burstNeedsTimeAndSimilarity() {
        let groups = Grouping.groups(for: [item("a", 0), item("b", 10), item("c", 20, vector: [0, 1]), item("d", 100, vector: [0, 1])])
        #expect(ids(groups, .burst) == [["a", "b"], ["c"], ["d"]])
    }

    @Test func rapidShotsBelongTogetherWithoutSimilarity() {
        #expect(ids(Grouping.groups(for: [item("a", 0), item("b", 0.3, vector: [0, 1])]), .burst) == [["a", "b"]])
    }

    @Test func camerasDoNotInterruptEachOther() {
        let groups = Grouping.groups(for: [item("a", 0), item("x", 1, camera: "B", vector: [0, 1]), item("b", 2)])
        #expect(ids(groups, .burst) == [["a", "b"], ["x"]])
    }

    @Test func bracketIsFoundFromCameraDataAlone() {
        // Two brackets directly after each other, with rounded shutter speeds.
        let evs = [10, 12.03, 7.97, 10, 12.03, 7.97]
        let groups = Grouping.groups(for: evs.enumerated().map { item("\($0)", Double($0), ev: $1) })
        #expect(ids(groups, .bracket) == [["0", "1", "2"], ["3", "4", "5"]])
        #expect(ids(groups, .burst).isEmpty)
    }

    @Test(arguments: [[10.0, 10, 10], [10, 10.1, 10.2], [10, 11, 14], [10, 12]])
    func normalBurstsAreNotBrackets(evs: [Double]) {
        #expect(ids(Grouping.groups(for: evs.enumerated().map { item("\($0)", Double($0), ev: $1) }), .bracket).isEmpty)
    }

    @Test func slowSeriesIsNotABracket() {
        #expect(ids(Grouping.groups(for: [10, 12, 14].enumerated().map { item("\($0)", Double($0) * 5, ev: $1) }), .bracket).isEmpty)
    }

    @Test func similarGroupsDoNotChain() {
        // a–b and b–c are similar, a–c is not.
        let vectors: [[Float]] = [[1, 0], [0.88, 0.475], [0.55, 0.835]]
        let groups = Grouping.groups(for: vectors.enumerated().map { item("\($0)", Double($0) * 1000, vector: $1) })
        #expect(ids(groups, .similar) == [["0", "1"]])
    }

    @Test func sceneGapAdaptsToTheLengthOfTheShoot() {
        let short = Grouping.groups(for: [item("a", 0), item("b", 600)])
        #expect(ids(short, .scene).count == 2)
        let long = Grouping.groups(for: [item("a", 0), item("b", 600), item("c", 8 * 3600)])
        #expect(ids(long, .scene) == [["a", "b"], ["c"]])
    }

    @Test func everyPhotoIsInExactlyOneSeries() {
        var items = (0..<200).map { item("\($0)", Double($0 * $0 % 977), ev: Double($0 % 5) * 2) }
        items.append(GroupingItem(id: "undated", time: nil))
        let groups = Grouping.groups(for: items)
        #expect((ids(groups, .burst) + ids(groups, .bracket)).flatMap(\.self).sorted() == items.map(\.id).sorted())
        #expect(ids(groups, .scene).flatMap(\.self).sorted() == items.map(\.id).sorted())
    }

    @Test func exposureValue() {
        let photo = Photo(sourceID: "", iso: 200, aperture: 4, shutter: 1.0 / 125)
        #expect(abs(photo.exposureValue! - 9.966) < 0.01)
    }
}

struct ScoringTests {
    @Test func unknownValuesNeverLookGood() {
        #expect(Scoring.total(Scores(photoID: "a")) < 0.5)
        #expect(Scoring.total(score("a", 0.8, faces: 1, eyes: nil)) < Scoring.total(score("a", 0.8, faces: 1, eyes: 0.8)))
    }

    @Test func photosWithoutFacesAreNotPunished() {
        #expect(abs(Scoring.total(score("a", 0.8)) - 0.8) < 0.0001)
    }

    @Test func bystandersDoNotCount() {
        func face(_ height: Double, _ eyes: Double?) -> Face { Face(photoID: "a", rect: UnitRect(x: 0, y: 0, width: 0.1, height: height), eyesOpen: eyes) }
        let eyes = Scoring.eyesOpen(Scoring.markMainFaces([face(0.4, 1), face(0.33, 0.8), face(0.1, 0)]))
        #expect(abs((eyes ?? 0) - 0.85) < 1e-9)
        #expect(Scoring.eyesOpen(Scoring.markMainFaces([face(0.4, 1), face(0.4, nil)])) == nil)
    }
}

struct AutoCullTests {
    let burst = PhotoGroup(id: "g", kind: .burst, photoIDs: ["a", "b", "c"])
    let scores = ["a": score("a", 0.5), "b": score("b", 0.8), "c": score("c", 0.75)]

    private func verdicts(_ proposals: [Proposal]) -> [String: Verdict] { Dictionary(uniqueKeysWithValues: proposals.map { ($0.photoID, $0.verdict) }) }

    @Test func strictnessDecidesHowManyStay() {
        let strict = AutoCull.plan(groups: [burst], scores: scores, decisions: [:], settings: .init(strictness: 100, minimumKept: 1))
        #expect(verdicts(strict) == ["a": .reject, "b": .keep, "c": .reject])
        let balanced = AutoCull.plan(groups: [burst], scores: scores, decisions: [:], settings: .init(profile: .balanced))
        #expect(verdicts(balanced) == ["a": .reject, "b": .keep, "c": .keep])
    }

    @Test func minimumIsRespected() {
        let plan = AutoCull.plan(groups: [burst], scores: scores, decisions: [:], settings: .init(strictness: 100, minimumKept: 2))
        #expect(verdicts(plan) == ["a": .reject, "b": .keep, "c": .keep])
    }

    @Test func userDecisionsStay() {
        let decisions = ["a": Decision(photoID: "a", verdict: .keep, byUser: true), "b": Decision(photoID: "b", verdict: .reject, byUser: true)]
        let plan = AutoCull.plan(groups: [burst], scores: scores, decisions: decisions, settings: .init(profile: .balanced))
        #expect(verdicts(plan) == ["c": .keep])
    }

    @Test func bracketsAreNeverRejected() {
        let bracket = PhotoGroup(kind: .bracket, photoIDs: ["a", "b", "c"])
        let plan = AutoCull.plan(groups: [bracket], scores: scores, decisions: [:], settings: .init(strictness: 100, minimumKept: 1))
        #expect(plan.allSatisfy { $0.verdict == .keep && $0.reason == .bracket })
    }

    @Test func photosWithoutScoresAreLeftToTheUser() {
        let plan = AutoCull.plan(groups: [burst], scores: ["b": scores["b"]!], decisions: [:], settings: .init(profile: .sports))
        #expect(verdicts(plan) == ["a": .undecided, "b": .keep, "c": .undecided])
    }

    @Test func rejectionNamesTheActualWeakness() {
        let best = score("a", 0.8, faces: 1, eyes: 0.9)
        #expect(AutoCull.weakness(of: score("b", 0.8, faces: 1, eyes: 0.1), comparedTo: best) == .eyesClosed)
        #expect(AutoCull.weakness(of: score("b", 0.8, faces: 1, eyes: 0.9, sharpness: 0.4), comparedTo: best) == .lessSharp)
    }

    @Test func hitRate() {
        #expect(AutoCull.hitRate(groups: [burst], scores: scores, favorites: ["c"]) == 1)
        #expect(AutoCull.hitRate(groups: [burst], scores: scores, favorites: ["a"]) == 0)
        #expect(AutoCull.hitRate(groups: [burst], scores: scores, favorites: []) == nil)
    }
}

struct PerformanceTests {
    @Test(arguments: [(16, 2), (24, 2), (32, 4), (48, 6), (128, 6)])
    func tiers(gigabytes: UInt64, raws: Int) { #expect(PerformanceTier(physicalMemory: gigabytes << 30).parallelRAWs == raws) }

    @Test func throttling() {
        func limit(_ mode: PowerMode, _ signals: SystemSignals) -> Int { Throttle.concurrency(base: 4, mode: mode, signals: signals) }
        #expect(limit(.auto, .init()) == 4)
        #expect(limit(.auto, .init(thermalState: .serious)) == 2)
        #expect(limit(.maximum, .init(thermalState: .critical)) == 0)
        #expect(limit(.maximum, .init(onBattery: true)) == 4)
        #expect(limit(.auto, .init(onBattery: true)) == 2)
        #expect(limit(.quiet, .init(memory: .critical)) == 1)
    }

    @Test func runnerStaysWithinItsLimitAndFinishes() async {
        actor Meter { var now = 0, peak = 0, done = 0; func start() { now += 1; peak = max(peak, now) }; func stop() { now -= 1; done += 1 } }
        let meter = Meter()
        await JobRunner.run(Array(0..<20), reason: "Test", limit: { 3 }) { _ in
            await meter.start(); try? await Task.sleep(for: .milliseconds(5)); await meter.stop()
        }
        #expect(await meter.done == 20)
        #expect(await meter.peak <= 3)
    }
}
