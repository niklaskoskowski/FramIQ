import CoreGraphics
import FramIQCore
import Foundation
import Vision

/// Finds out how far the camera was tilted.
public enum TiltFinder {
    static let limit = 10.0

    /// Degrees clockwise, `nil` when unsure. Two methods have to agree: each alone is fooled by slanted roofs or shores.
    public static func find(in image: CGImage) async -> Double? {
        guard let lines = lines(in: image), abs(lines.angle) >= 0.4, abs(lines.angle) <= 8, lines.clarity >= 1.2,
              let horizon = try? await DetectHorizonRequest().perform(on: image) else { return nil }
        let angle = horizon.angle.converted(to: .degrees).value
        guard abs(angle - lines.angle) <= 1 else { return nil }
        return ((lines.angle + angle) / 2 * 10).rounded() / 10
    }

    /// The angle at which most edges line up in rows and columns, and how much it stands out.
    static func lines(in image: CGImage) -> (angle: Double, clarity: Double)? {
        let scale = min(1, 900 / Double(max(image.width, image.height)))
        guard let gray = GrayImage(image, width: Int(Double(image.width) * scale), height: Int(Double(image.height) * scale)) else { return nil }
        let w = gray.width, h = gray.height
        guard w > 32, h > 32 else { return nil }
        struct Edge { var x, y, weight: Double; var isLevel: Bool }
        var edges: [Edge] = []
        gray.pixels.withUnsafeBufferPointer { p in
            for y in 1..<(h - 1) {
                for x in 1..<(w - 1) {
                    let i = y * w + x
                    func at(_ j: Int) -> Double { Double(p[j]) }
                    let dx = at(i + 1) - at(i - 1) + 0.5 * (at(i + 1 - w) - at(i - 1 - w) + at(i + 1 + w) - at(i - 1 + w))
                    let dy = at(i + w) - at(i - w) + 0.5 * (at(i + w - 1) - at(i - w - 1) + at(i + w + 1) - at(i - w + 1))
                    let strength = dx * dx + dy * dy
                    guard strength > 400 else { continue }
                    let isLevel = abs(dy) > abs(dx), slope = isLevel ? abs(dx / dy) : abs(dy / dx)
                    // Only edges close to level or upright.
                    guard slope < 0.231 else { continue }
                    edges.append(Edge(x: Double(x) - Double(w) / 2, y: Double(y) - Double(h) / 2, weight: min(strength.squareRoot(), 128), isLevel: isLevel))
                }
            }
        }
        guard edges.count > 300 else { return nil }
        let half = Int(hypot(Double(w), Double(h)) / 2) + 2
        func sharpness(_ degrees: Double) -> Double {
            let c = cos(degrees * .pi / 180), s = sin(degrees * .pi / 180)
            var rows = [Double](repeating: 0, count: half * 2), columns = rows
            for e in edges { if e.isLevel { rows[Int((e.y * c - e.x * s).rounded(.down)) + half] += e.weight } else { columns[Int((e.x * c + e.y * s).rounded(.down)) + half] += e.weight } }
            return rows.reduce(0) { $0 + $1 * $1 } + columns.reduce(0) { $0 + $1 * $1 }
        }
        let angles = Array(stride(from: -limit, through: limit, by: 0.25)), values = angles.map(sharpness)
        guard let best = values.indices.max(by: { values[$0] < values[$1] }) else { return nil }
        return (angles[best], values[best] / (values.reduce(0, +) / Double(values.count)))
    }
}

/// Whole people, also those seen from behind or from the side.
public enum BodyFinder {
    public static func find(in image: CGImage) async -> [UnitRect] {
        var request = DetectHumanRectanglesRequest()
        request.upperBodyOnly = false
        return ((try? await request.perform(on: image)) ?? []).map(\.boundingBox.unitRect)
    }
}
