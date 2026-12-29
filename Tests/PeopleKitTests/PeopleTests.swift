import CoreGraphics
import Foundation
import Testing
@testable import PeopleKit

struct ClusteringTests {
    /// Unit vector close to one of three directions.
    private func vector(_ person: Int, _ variation: Float) -> [Float] {
        var v: [Float] = [0, 0, 0, variation]
        v[person] = 1
        let length = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return v.map { $0 / length }
    }

    @Test func separatesPeople() {
        let vectors = [vector(0, 0.1), vector(1, 0.2), vector(0, 0.3), vector(2, 0), vector(0, 0.2), vector(1, 0.1)]
        #expect(FaceClustering.clusters(vectors) == [[0, 2, 4], [1, 5], [3]])
        #expect(FaceClustering.clusters([]).isEmpty)
        #expect(FaceClustering.clusters([vector(0, 0)]) == [[0]])
    }

    @Test func matchesASimpleReference() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20 {
            let vectors = (0..<24).map { _ -> [Float] in
                let raw = (0..<5).map { _ in Float.random(in: -0.4...1, using: &generator) }
                let length = raw.reduce(0) { $0 + $1 * $1 }.squareRoot()
                return raw.map { $0 / length }
            }
            #expect(Set(FaceClustering.clusters(vectors, threshold: 0.7).map(Set.init)) == Set(reference(vectors, 0.7).map(Set.init)))
        }
    }

    /// Average linkage as in the textbook: always join the closest pair.
    private func reference(_ vectors: [[Float]], _ threshold: Float) -> [[Int]] {
        var clusters = vectors.indices.map { [$0] }
        func similarity(_ a: [Int], _ b: [Int]) -> Float {
            a.reduce(0) { sum, i in sum + b.reduce(0) { $0 + zip(vectors[i], vectors[$1]).reduce(0) { $0 + $1.0 * $1.1 } } } / Float(a.count * b.count)
        }
        while true {
            var best: (Float, Int, Int)?
            for i in clusters.indices { for j in clusters.indices where j > i {
                let value = similarity(clusters[i], clusters[j])
                if value >= threshold, value > best?.0 ?? -1 { best = (value, i, j) }
            } }
            guard let best else { return clusters }
            clusters[best.1] += clusters.remove(at: best.2)
        }
    }

    @Test func newFacesJoinKnownPeople() {
        let result = FaceClustering.sort(new: ["a": vector(0, 0.1), "b": vector(1, 0.1), "c": vector(1, 0.2)], known: ["Person": [vector(0, 0.3)]])
        #expect(result.joined == ["Person": ["a"]])
        #expect(result.groups == [["b", "c"]])
    }
}

struct AlignerTests {
    @Test func undoesRotationAndScale() throws {
        let turn = CGAffineTransform(translationX: 300, y: 200).rotated(by: 0.4).scaledBy(x: 3, y: 3)
        let points = FaceAligner.target.map { $0.applying(turn) }
        let back = try #require(FaceAligner.transform(from: points))
        for (point, target) in zip(points, FaceAligner.target) {
            let result = point.applying(back)
            #expect(hypot(result.x - target.x, result.y - target.y) < 0.001)
        }
        #expect(FaceAligner.transform(from: [CGPoint](repeating: .zero, count: 5)) == nil)
    }
}

struct ModelFileTests {
    /// The file comes from the network, so broken data must fail cleanly.
    @Test func refusesBrokenFiles() {
        #expect(!FaceModel.isIntact(Data("x".utf8)))
        for bytes: [UInt8] in [[], [0x3A], [0x3A, 0xFF, 0xFF, 0xFF, 0xFF, 0x0F], [0x3A, 0x02, 0x0A, 0x7F], [UInt8](repeating: 0xFF, count: 64)] {
            #expect(throws: (any Error).self) { try ONNXModel(Data(bytes)) }
        }
    }
}
