import Accelerate
import Foundation

public enum FaceClustering {
    /// Two groups are one person if their faces are this similar on average.
    /// OpenCV recommends 0.363 for single pairs; a little stricter avoids mixing people, which is harder to undo than merging.
    public static let threshold: Float = 0.42

    /// Average linkage with the nearest-neighbor chain method. Returns groups of indices, largest first.
    public static func clusters(_ vectors: [[Float]], threshold: Float = threshold) -> [[Int]] {
        let count = vectors.count
        guard count > 1 else { return vectors.indices.map { [$0] } }
        var similarity = [Float](repeating: 0, count: count * count)
        for i in 0..<count {
            for j in (i + 1)..<count {
                let value = vDSP.dot(vectors[i], vectors[j])
                similarity[i * count + j] = value
                similarity[j * count + i] = value
            }
        }
        var members: [[Int]?] = vectors.indices.map { [$0] }
        var finished: [[Int]] = [], chain: [Int] = []
        while let start = chain.last ?? members.firstIndex(where: { $0 != nil }) {
            if chain.isEmpty { chain = [start] }
            var best = -Float.infinity, next: Int?
            for other in 0..<count where other != start && members[other] != nil {
                if similarity[start * count + other] > best { best = similarity[start * count + other]; next = other }
            }
            guard let next, best >= threshold else {
                // Nothing is close enough. With average linkage later merges cannot change that.
                finished.append(members[start]!)
                members[start] = nil
                chain.removeLast()
                continue
            }
            // Prefer the previous chain element on ties, otherwise the chain could run in circles.
            if chain.count > 1, similarity[start * count + chain[chain.count - 2]] >= best {
                let previous = chain[chain.count - 2]
                chain.removeLast(2)
                let a = Float(members[previous]!.count), b = Float(members[start]!.count)
                for other in 0..<count where other != previous && other != start && members[other] != nil {
                    let value = (a * similarity[previous * count + other] + b * similarity[start * count + other]) / (a + b)
                    similarity[previous * count + other] = value
                    similarity[other * count + previous] = value
                }
                members[previous]! += members[start]!
                members[start] = nil
            } else {
                chain.append(next)
            }
        }
        return finished.map { $0.sorted() }.sorted { ($0.count, $1[0]) > ($1.count, $0[0]) }
    }

    /// Sorts new faces: into known people where they fit, otherwise into new groups.
    /// Faces that already belong to someone never move, so corrections by the user stay.
    public static func sort(new: [String: [Float]], known: [String: [[Float]]], threshold: Float = threshold) -> (joined: [String: [String]], groups: [[String]]) {
        let ids = new.keys.sorted()
        var joined: [String: [String]] = [:], groups: [[String]] = []
        for cluster in clusters(ids.map { new[$0]! }, threshold: threshold) {
            let faces = cluster.map { ids[$0] }
            let match = known.filter { !$0.value.isEmpty }.map { person, vectors in
                (person, faces.reduce(Float(0)) { sum, face in sum + vectors.reduce(0) { $0 + vDSP.dot(new[face]!, $1) } } / Float(faces.count * vectors.count))
            }.max { ($0.1, $0.0) < ($1.1, $1.0) }
            if let match, match.1 >= threshold { joined[match.0, default: []] += faces } else { groups.append(faces) }
        }
        return (joined, groups)
    }
}
