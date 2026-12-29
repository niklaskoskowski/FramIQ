import Accelerate
import Foundation
import FramIQCore

/// Start values follow Facet (MIT, see THIRD_PARTY.md). Similarity thresholds depend on
/// the embedding model and need tuning on real shoots.
public struct GroupingSettings: Sendable, Hashable {
    public var burstWindow: TimeInterval = 48
    public var burstSimilarity = 0.70
    public var rapidWindow: TimeInterval = 0.4
    public var similarThreshold = 0.85
    public var duplicateThreshold = 0.90
    public var sceneGap: TimeInterval = 20 * 60
    public var bracketGap: TimeInterval = 3
    public var bracketMinimum = 3
    public init() {}
}

public struct GroupingItem: Sendable {
    public var id: String
    public var time: Date?
    public var camera: String
    public var ev: Double?
    public var hash: UInt64?
    public var vector: [Float]?

    public init(id: String, time: Date?, camera: String = "", ev: Double? = nil, hash: UInt64? = nil, vector: [Float]? = nil) {
        self.id = id; self.time = time; self.camera = camera; self.ev = ev; self.hash = hash
        self.vector = vector.map(Similarity.normalized)
    }

    public init(photo: Photo, scores: Scores?, embedding: Embedding?) {
        self.init(id: photo.id, time: photo.capturedAt,
                  camera: [photo.cameraMake, photo.cameraModel].compactMap(\.self).joined(separator: " "),
                  ev: photo.exposureValue, hash: scores?.imageHash.map(UInt64.init(bitPattern:)), vector: embedding?.values)
    }
}

public enum Grouping {
    /// Every photo ends up in exactly one burst or bracket (possibly alone) and one scene.
    /// `similar` and `duplicate` groups exist only where there are at least two photos.
    public static func groups(for items: [GroupingItem], settings: GroupingSettings = .init()) -> [PhotoGroup] {
        let sorted = chronological(items)
        let brackets = brackets(in: sorted, settings: settings)
        let bracketed = Set(brackets.flatMap(\.self))
        let bursts = bursts(in: sorted.filter { !bracketed.contains($0.id) }, settings: settings)
        return bursts.map { PhotoGroup(kind: .burst, photoIDs: $0) }
            + brackets.map { PhotoGroup(kind: .bracket, photoIDs: $0) }
            + similar(in: sorted, settings: settings).map { PhotoGroup(kind: .similar, photoIDs: $0) }
            + duplicates(in: sorted, settings: settings).map { PhotoGroup(kind: .duplicate, photoIDs: $0) }
            + scenes(in: sorted, settings: settings).map { PhotoGroup(kind: .scene, photoIDs: $0) }
    }

    static func chronological(_ items: [GroupingItem]) -> [GroupingItem] {
        items.sorted { ($0.time ?? .distantFuture, $0.id) < ($1.time ?? .distantFuture, $1.id) }
    }

    /// Cameras are handled separately, so two photographers shooting in parallel do not break each other's bursts.
    static func bursts(in sorted: [GroupingItem], settings: GroupingSettings) -> [[String]] {
        var result: [[String]] = []
        for camera in perCamera(sorted) {
            var previous: GroupingItem?
            for item in camera {
                if let previous, belongsToBurst(previous, item, settings) {
                    result[result.count - 1].append(item.id)
                } else {
                    result.append([item.id])
                }
                previous = item
            }
        }
        return result
    }

    private static func belongsToBurst(_ a: GroupingItem, _ b: GroupingItem, _ settings: GroupingSettings) -> Bool {
        guard let start = a.time, let end = b.time else { return false }
        let gap = end.timeIntervalSince(start)
        if gap <= settings.rapidWindow { return true }
        guard gap <= settings.burstWindow else { return false }
        if let u = a.vector, let v = b.vector, u.count == v.count {
            return Double(vDSP.dot(u, v)) >= settings.burstSimilarity
        }
        if let h = a.hash, let k = b.hash { return Similarity.hash(h, k) >= settings.burstSimilarity }
        return false
    }

    /// Finds exposure brackets from camera data alone: at least three shots in quick
    /// succession whose exposure values are distinct and evenly spaced.
    static func brackets(in sorted: [GroupingItem], settings: GroupingSettings) -> [[String]] {
        var result: [[String]] = []
        for shots in perCamera(sorted) {
            var start = 0
            while start < shots.count {
                var end = start + 1
                while end < shots.count, end - start < 9, let a = shots[end - 1].time, let b = shots[end].time,
                      b.timeIntervalSince(a) <= settings.bracketGap { end += 1 }
                var length = end - start
                while length >= settings.bracketMinimum, !isEvenBracket(shots[start..<(start + length)]) { length -= 1 }
                if length >= settings.bracketMinimum {
                    result.append(shots[start..<(start + length)].map(\.id))
                    start += length
                } else {
                    start += 1
                }
            }
        }
        return result
    }

    private static func isEvenBracket(_ shots: ArraySlice<GroupingItem>) -> Bool {
        let values = shots.compactMap(\.ev).sorted()
        guard values.count == shots.count else { return false }
        let steps = zip(values.dropFirst(), values).map { $0 - $1 }
        guard let low = steps.min(), let high = steps.max() else { return false }
        // Real shutter speeds are rounded (1/125 instead of 1/128), hence the tolerance.
        return low >= 0.5 && high - low <= 0.25
    }

    static func similar(in items: [GroupingItem], settings: GroupingSettings) -> [[String]] {
        clustered(items) { a, b in
            guard let u = a.vector, let v = b.vector, u.count == v.count else { return false }
            return Double(vDSP.dot(u, v)) >= settings.similarThreshold
        }
    }

    static func duplicates(in items: [GroupingItem], settings: GroupingSettings) -> [[String]] {
        clustered(items) { a, b in
            guard let h = a.hash, let k = b.hash else { return false }
            return Similarity.hash(h, k) >= settings.duplicateThreshold
        }
    }

    /// The gap that starts a new scene shrinks for short shoots and grows for long days.
    static func scenes(in sorted: [GroupingItem], settings: GroupingSettings) -> [[String]] {
        let times = sorted.compactMap(\.time)
        guard let first = times.first, let last = times.last else { return sorted.isEmpty ? [] : [sorted.map(\.id)] }
        let hours = last.timeIntervalSince(first) / 3600
        let gap = settings.sceneGap * min(max((hours / 6).squareRoot(), 0.25), 2)
        var result: [[String]] = []
        var previous: Date?
        for item in sorted {
            if let previous, item.time.map({ $0.timeIntervalSince(previous) <= gap }) ?? true {
                result[result.count - 1].append(item.id)
            } else {
                result.append([item.id])
            }
            previous = item.time ?? previous
        }
        return result
    }

    private static func perCamera(_ sorted: [GroupingItem]) -> [[GroupingItem]] {
        Dictionary(grouping: sorted, by: \.camera).sorted { $0.key < $1.key }.map(\.value)
    }

    /// Each photo joins the first group whose first photo it matches. Comparing with one fixed
    /// photo keeps long chains of small differences from merging unrelated pictures.
    private static func clustered(_ items: [GroupingItem], _ linked: (GroupingItem, GroupingItem) -> Bool) -> [[String]] {
        var groups: [[GroupingItem]] = []
        for item in items {
            if let index = groups.firstIndex(where: { linked($0[0], item) }) { groups[index].append(item) } else { groups.append([item]) }
        }
        return groups.filter { $0.count > 1 }.map { $0.map(\.id) }
    }
}
