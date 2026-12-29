import Foundation
import FramIQCore
import Testing
@testable import CullingKit

private func item(_ index: Int, every seconds: Double = 2, framing: String = "35") -> GroupingItem {
    GroupingItem(id: "\(index)", time: Date(timeIntervalSinceReferenceDate: Double(index) * seconds), framing: framing, vector: [1, 0])
}
private func turn(_ x: Double, _ y: Double = 0, match: Double = 0.9, inPlace: Double = 0.1) -> ImageShift { ImageShift(x: x, y: y, match: match, matchInPlace: inPlace) }

struct PanoramaTests {
    private func panoramas(_ items: [GroupingItem], _ shifts: [String: ImageShift]) -> [[String]] {
        Grouping.groups(for: items, shifts: shifts).filter { $0.kind == .panorama }.map(\.photoIDs)
    }

    @Test func pansAreKeptTogether() {
        let items = (0..<5).map { item($0) }, shifts = ["1": turn(0.4), "2": turn(0.35), "3": turn(0.45)]
        let groups = Grouping.groups(for: items, shifts: shifts)
        #expect(groups.filter { $0.kind == .panorama }.map(\.photoIDs) == [["0", "1", "2", "3"]])
        #expect(groups.filter { GroupKind.series.contains($0.kind) }.flatMap(\.photoIDs).sorted() == items.map(\.id))
    }

    @Test func verticalPansCountToo() { #expect(panoramas((0..<3).map { item($0) }, ["1": turn(0, -0.4), "2": turn(0.02, -0.5)]) == [["0", "1", "2"]]) }

    @Test func otherSeriesAreNotPans() {
        let items = (0..<3).map { item($0) }
        #expect(panoramas(items, ["1": turn(0.4)]).isEmpty, "two photos")
        #expect(panoramas(items, ["1": turn(0.4), "2": turn(-0.4)]).isEmpty, "back and forth")
        #expect(panoramas(items, ["1": turn(0.15), "2": turn(0.6)]).isEmpty, "uneven steps")
        #expect(panoramas(items, ["1": turn(0.4), "2": turn(0.4, match: 0.5)]).isEmpty, "different content")
        #expect(panoramas(items, ["1": turn(0.4), "2": turn(0.4, inPlace: 0.8)]).isEmpty, "the same view again")
        #expect(panoramas((0..<3).map { item($0, every: 20) }, ["1": turn(0.4), "2": turn(0.4)]).isEmpty, "too slow")
    }

    @Test func onlyQuickSeriesWithTheSameLensAreMeasured() {
        #expect(Grouping.panCandidates(in: (0..<3).map { item($0) }).map(\.next) == ["1", "2"])
        #expect(Grouping.panCandidates(in: (0..<2).map { item($0) }).isEmpty)
        #expect(Grouping.panCandidates(in: (0..<3).map { item($0, framing: "\($0)") }).isEmpty)
    }
}

struct TargetTests {
    /// Four scenes with five series of three photos each.
    private let groups: [PhotoGroup]
    private let scores: [String: Scores]
    init() {
        var groups: [PhotoGroup] = [], scores: [String: Scores] = [:]
        for scene in 0..<4 {
            var ids: [String] = []
            for series in 0..<5 {
                let own = (0..<3).map { "\(scene)-\(series)-\($0)" }
                for (index, id) in own.enumerated() {
                    // The first scene is much better than the others.
                    let value = (scene == 0 ? 0.8 : 0.5) - Double(index) * 0.02 - Double(series) * 0.01
                    scores[id] = Scores(photoID: id, aesthetics: value, sharpness: value, exposure: value)
                }
                groups.append(PhotoGroup(kind: .burst, photoIDs: own))
                ids += own
            }
            groups.append(PhotoGroup(kind: .scene, photoIDs: ids))
        }
        (self.groups, self.scores) = (groups, scores)
    }
    private func kept(_ target: Int, _ decisions: [String: Decision] = [:], groups: [PhotoGroup]? = nil) -> Set<String> {
        Set(AutoCull.plan(target: target, groups: groups ?? self.groups, scores: scores, decisions: decisions).filter { $0.verdict == .keep }.map(\.photoID))
    }

    @Test(arguments: [0, 1, 7, 20, 33, 60]) func exactlyAsManyAsWanted(target: Int) {
        let plan = AutoCull.plan(target: target, groups: groups, scores: scores, decisions: [:])
        #expect(plan.count == 60)
        #expect(plan.count { $0.verdict == .keep } == target)
    }

    @Test func everySceneGetsItsShare() {
        let scenes = Dictionary(grouping: kept(20)) { $0.prefix(1) }
        #expect(scenes.count == 4)
        #expect(scenes.values.allSatisfy { $0.count >= 3 })
        // One of each series before a second one of the same.
        #expect(Set(kept(20).map { $0.prefix(3) }).count == 20)
    }

    @Test func flawedPhotosComeLast() {
        var scores = scores
        for id in ["1-0-0", "1-0-1", "1-0-2"] { scores[id]?.sharpness = 0.3; scores[id]?.aesthetics = 0.7 }
        let chosen = AutoCull.plan(target: 19, groups: groups, scores: scores, decisions: [:]).filter { $0.verdict == .keep }.map(\.photoID)
        #expect(!chosen.contains { $0.hasPrefix("1-0") })
    }

    @Test func ownDecisionsAndSetsCount() {
        var groups = groups
        groups.append(PhotoGroup(kind: .panorama, photoIDs: ["p1", "p2", "p3"]))
        let own = ["3-4-2": Decision(photoID: "3-4-2", verdict: .keep, byUser: true), "0-0-0": Decision(photoID: "0-0-0", verdict: .reject, byUser: true)]
        let chosen = kept(10, own, groups: groups)
        #expect(chosen.isSuperset(of: ["p1", "p2", "p3"]))
        #expect(chosen.count == 9, "the tenth is the user's own")
        #expect(chosen.isDisjoint(with: ["3-4-2", "0-0-0"]))
        #expect(kept(1, own, groups: groups) == ["p1", "p2", "p3"], "a set is never torn apart")
    }

    @Test func highlightsDoNotRepeat() {
        var scores = scores
        scores["1-0-0"]?.sharpness = 0.1
        let similar = PhotoGroup(kind: .similar, photoIDs: ["0-0-0", "0-1-0", "0-1-1", "0-1-2"])
        let highlights = AutoCull.highlights(12, groups: groups + [similar], scores: scores, decisions: ["2-0-0": Decision(photoID: "2-0-0", verdict: .reject)])
        #expect(highlights.count == 12)
        #expect(Set(highlights.map { $0.prefix(3) }).count == 12)
        #expect(Set(highlights.map { $0.prefix(1) }).count == 4)
        #expect(highlights.count { similar.photoIDs.contains($0) } == 1)
        #expect(!highlights.contains("1-0-0") && !highlights.contains("2-0-0"))
        let kept = ["3-1-1": Decision(photoID: "3-1-1", verdict: .keep), "3-2-1": Decision(photoID: "3-2-1", verdict: .keep)]
        #expect(Set(AutoCull.highlights(groups: groups, scores: scores, decisions: kept)) == ["3-1-1", "3-2-1"], "kept photos come first")
    }

    @Test func warnsOnlyWithoutABetterPhoto() {
        let closed = Scores(photoID: "a", aesthetics: 0.5, sharpness: 0.8, exposure: 0.8, faceQuality: 0.5, eyesOpen: 0.05, mainFaceCount: 1)
        var open = closed
        (open.photoID, open.eyesOpen) = ("b", 0.9)
        let scores = ["a": closed, "b": open]
        #expect(AutoCull.warnings(groups: [PhotoGroup(kind: .burst, photoIDs: ["a"])], scores: scores) == ["a": .eyesClosed])
        #expect(AutoCull.warnings(groups: [PhotoGroup(kind: .burst, photoIDs: ["a", "b"])], scores: scores).isEmpty)
    }
}

struct CullSettingsTests {
    private func scores(_ values: [String: Double], eyes: [String: Double] = [:]) -> [String: Scores] {
        Dictionary(uniqueKeysWithValues: values.map { id, value in
            (id, Scores(photoID: id, aesthetics: value, sharpness: value, exposure: value, faceQuality: value, eyesOpen: eyes[id] ?? 0.9, mainFaceCount: 1))
        })
    }
    private func kept(_ plan: [Proposal]) -> Set<String> { Set(plan.filter { $0.verdict == .keep }.map(\.photoID)) }

    @Test func everyoneGetsTheirPhotos() {
        let groups = [PhotoGroup(kind: .burst, photoIDs: ["a1", "a2", "a3"]), PhotoGroup(kind: .burst, photoIDs: ["b1", "b2"])]
        let values = scores(["a1": 0.9, "a2": 0.4, "a3": 0.5, "b1": 0.9, "b2": 0.3]), settings = CullSettings(strictness: 100, minimumKept: 1)
        #expect(kept(AutoCull.plan(groups: groups, scores: values, decisions: [:], settings: settings)) == ["a1", "b1"])
        let goal = PersonGoal(photoIDs: ["a1", "a2", "a3"], minimum: 2)
        let plan = AutoCull.plan(groups: groups, scores: values, decisions: [:], settings: settings, people: [goal])
        #expect(kept(plan) == ["a1", "a3", "b1"])
        #expect(plan.first { $0.photoID == "a3" }?.reason == .person)
        // The user's own no stays a no, even if the number is not reached.
        let own = ["a3": Decision(photoID: "a3", verdict: .reject, byUser: true), "a2": Decision(photoID: "a2", verdict: .reject, byUser: true)]
        #expect(kept(AutoCull.plan(groups: groups, scores: values, decisions: own, settings: settings, people: [goal])) == ["a1", "b1"])
    }

    @Test func peopleComeFirstWithinTheTarget() {
        let groups = (0..<10).map { PhotoGroup(kind: .burst, photoIDs: ["\($0)"]) }
        let values = scores(Dictionary(uniqueKeysWithValues: (0..<10).map { ("\($0)", 0.9 - Double($0) * 0.05) }))
        // Photo 9 shows both, so one photo is enough for them.
        let people = [PersonGoal(photoIDs: ["8", "9"], minimum: 1), PersonGoal(photoIDs: ["7", "9"], minimum: 1)]
        #expect(kept(AutoCull.plan(target: 3, groups: groups, scores: values, decisions: [:], people: people)) == ["0", "1", "9"])
        #expect(kept(AutoCull.plan(target: 1, groups: groups, scores: values, decisions: [:], people: people)) == ["9"])
        #expect(kept(AutoCull.plan(target: 0, groups: groups, scores: values, decisions: [:], people: people)).isEmpty)
    }

    @Test func closedEyesCanBeWanted() {
        let groups = [PhotoGroup(kind: .burst, photoIDs: ["asleep", "awake"])]
        let values = scores(["asleep": 0.7, "awake": 0.65], eyes: ["asleep": 0.05])
        var settings = CullSettings(strictness: 100, minimumKept: 1)
        #expect(kept(AutoCull.plan(groups: groups, scores: values, decisions: [:], settings: settings)) == ["awake"])
        settings.checksEyes = false
        #expect(kept(AutoCull.plan(groups: groups, scores: values, decisions: [:], settings: settings)) == ["asleep"])
        let single = [PhotoGroup(kind: .burst, photoIDs: ["asleep"])]
        #expect(AutoCull.warnings(groups: single, scores: values, settings: settings).isEmpty)
        #expect(AutoCull.warnings(groups: single, scores: values).count == 1)
        #expect(!CullSettings(profile: .newborn).checksEyes)
    }

    @Test func duplicatesAreKeptOnce() {
        let groups = ["x", "y", "z"].map { PhotoGroup(kind: .burst, photoIDs: [$0]) } + [PhotoGroup(kind: .duplicate, photoIDs: ["x", "y"])]
        let values = scores(["x": 0.5, "y": 0.8, "z": 0.3])
        var settings = CullSettings(profile: .balanced)
        let plan = AutoCull.plan(groups: groups, scores: values, decisions: [:], settings: settings)
        #expect(kept(plan) == ["y", "z"])
        #expect(plan.first { $0.photoID == "x" }?.reason == .duplicate)
        // The one the user chose wins over the better one.
        #expect(kept(AutoCull.plan(groups: groups, scores: values, decisions: ["x": Decision(photoID: "x", verdict: .keep, byUser: true)], settings: settings)) == ["z"])
        settings.rejectsDuplicates = false
        #expect(kept(AutoCull.plan(groups: groups, scores: values, decisions: [:], settings: settings)) == ["x", "y", "z"])
    }
}

struct MomentTests {
    private func sections(_ labels: [[String]], minutes: Double = 1, start: Double = 0) -> [MomentSection] {
        let photos = labels.indices.map { Photo(id: "\($0)", sourceID: "", capturedAt: Date(timeIntervalSinceReferenceDate: start + Double($0) * minutes * 60)) }
        return Moments.sections(photos: photos, contents: Dictionary(uniqueKeysWithValues: labels.indices.map { ("\($0)", PhotoContent(photoID: "\($0)", modelVersion: "", labels: labels[$0])) }))
    }

    @Test func outliersAreSmoothedOut() {
        // One photo of the food and one without anything recognized do not interrupt the ceremony.
        let ceremony = [["wedding"], ["bride"], ["wedding"], ["food"], [], ["groom"], ["wedding"]]
        #expect(sections(ceremony) == [MomentSection(moment: .ceremony, photoIDs: ceremony.indices.map(String.init))])
    }

    @Test func aDayIsSplitIntoMoments() {
        let day = [[String]](repeating: ["people"], count: 5) + Array(repeating: ["wedding"], count: 6) + Array(repeating: ["dancing", "wedding"], count: 1) + Array(repeating: ["dancing"], count: 6)
        #expect(sections(day).map(\.moment) == [.preparation, .ceremony, .party])
        #expect(sections(day).flatMap(\.photoIDs) == day.indices.map(String.init))
    }

    @Test func fewHintsAreNotEnough() { #expect(sections([["people"], ["tent"], ["people"], ["people"], ["people"]]).map(\.moment) == [nil]) }
    @Test func nothingToDo() { #expect(Moments.sections(photos: [], contents: [:]).isEmpty) }
}
