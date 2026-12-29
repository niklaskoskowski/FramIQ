import CoreGraphics
import Foundation

/// Areas of a face, derived from its outlines. They follow a tilted head.
struct FaceZones {
    private let outlines: FaceMap.Outlines
    private let unit: Double
    /// Along the line between the eyes, and down towards the chin.
    private let across: CGVector, down: CGVector

    init(_ outlines: FaceMap.Outlines, faceHeight: Double) {
        self.outlines = outlines
        unit = faceHeight
        let eyes = outlines.eyes.map(Self.center)
        var dx = 1.0, dy = 0.0
        if eyes.count == 2, case let length = hypot(eyes[1].x - eyes[0].x, eyes[1].y - eyes[0].y), length > 1 { (dx, dy) = ((eyes[1].x - eyes[0].x) / length, (eyes[1].y - eyes[0].y) / length) }
        // Always from left to right in the picture.
        if dx < 0 { (dx, dy) = (-dx, -dy) }
        across = CGVector(dx: dx, dy: dy)
        down = CGVector(dx: -dy, dy: dx)
    }

    private static func center(_ points: [CGPoint]) -> CGPoint {
        let n = Double(max(points.count, 1))
        return CGPoint(x: points.reduce(0) { $0 + $1.x } / n, y: points.reduce(0) { $0 + $1.y } / n)
    }
    private func moved(_ p: CGPoint, _ u: Double, _ v: Double) -> CGPoint { CGPoint(x: p.x + across.dx * u + down.dx * v, y: p.y + across.dy * u + down.dy * v) }
    private func u(_ p: CGPoint) -> Double { p.x * across.dx + p.y * across.dy }
    private func v(_ p: CGPoint) -> Double { p.x * down.dx + p.y * down.dy }
    private func oval(_ center: CGPoint, _ width: Double, _ height: Double) -> [CGPoint] {
        (0..<24).map { let t = Double($0) / 24 * 2 * .pi; return moved(center, cos(t) * width, sin(t) * height) }
    }

    /// Half moons right below the eyes.
    var underEyes: [[CGPoint]] {
        outlines.eyes.filter { $0.count > 2 }.map { eye in
            let width = eye.map(u).max()! - eye.map(u).min()!, lowest = eye.map(v).max()!, middle = Self.center(eye)
            return oval(moved(middle, 0, lowest - v(middle) + unit * 0.055), max(width * 0.62, unit * 0.09), unit * 0.05)
        }
    }

    /// Next to the outer corner of each eye.
    var eyeCorners: [[CGPoint]] {
        let eyes = outlines.eyes.filter { $0.count > 2 }
        guard eyes.count == 2 else { return [] }
        let isFirstLeft = u(Self.center(eyes[0])) < u(Self.center(eyes[1]))
        return eyes.enumerated().map { index, eye in
            let isLeft = (index == 0) == isFirstLeft, side = isLeft ? -1.0 : 1
            let corner = isLeft ? eye.min { u($0) < u($1) }! : eye.max { u($0) < u($1) }!
            return oval(moved(corner, side * unit * 0.085, unit * 0.015), unit * 0.085, unit * 0.11)
        }
    }

    private var brows: (left: [CGPoint], right: [CGPoint])? {
        let brows = outlines.brows.filter { $0.count > 2 }
        guard brows.count == 2 else { return nil }
        return u(Self.center(brows[0])) < u(Self.center(brows[1])) ? (brows[0], brows[1]) : (brows[1], brows[0])
    }

    /// Above the brows. Hair is left out by the skin mask.
    var forehead: [[CGPoint]] {
        guard let brows else { return [] }
        let top = (brows.left + brows.right).map(v).min()!, left = brows.left.min { u($0) < u($1) }!, right = brows.right.max { u($0) < u($1) }!
        func at(_ p: CGPoint, _ height: Double, _ inward: Double) -> CGPoint { moved(p, inward, height - v(p)) }
        return [[at(left, top - unit * 0.03, 0), at(left, top - unit * 0.32, unit * 0.06), at(right, top - unit * 0.32, -unit * 0.06), at(right, top - unit * 0.03, 0)]]
    }

    /// Between the brows.
    var frown: [[CGPoint]] {
        guard let brows else { return [] }
        let left = brows.left.max { u($0) < u($1) }!, right = brows.right.min { u($0) < u($1) }!, gap = u(right) - u(left)
        guard gap > unit * 0.03 else { return [] }
        return [oval(moved(left, gap / 2, (v(right) - v(left)) / 2 - unit * 0.01), gap * 0.55, unit * 0.12)]
    }

    /// Below the line of the jaw, no wider than the face.
    var neck: [[CGPoint]] {
        // The jaw itself stays part of the face.
        guard let line = jawLine?.map({ moved($0, 0, unit * 0.03) }) else { return [] }
        return [line + [moved(line.last!, 0, unit * 2), moved(line.first!, 0, unit * 2)]]
    }

    /// Where the head throws its shadow on the neck.
    var belowJaw: [[CGPoint]] {
        guard let line = jawLine else { return [] }
        let middle = u(Self.center(line)), half = max((u(line.last!) - u(line.first!)) / 2, 1)
        // Runs out towards the ears.
        func depth(_ p: CGPoint) -> Double { unit * 0.13 * (1 - pow(min(abs(u(p) - middle) / half, 1), 2) * 0.7) }
        return [line.map { moved($0, 0, unit * 0.015) } + line.reversed().map { moved($0, 0, unit * 0.015 + depth($0)) }]
    }

    private var jawLine: [CGPoint]? {
        let eyes = outlines.eyes.map(Self.center), mouth = v(Self.center(outlines.lips))
        // From the side, the outline of the face is only a guess.
        guard eyes.count == 2, outlines.lips.count > 2, hypot(eyes[0].x - eyes[1].x, eyes[0].y - eyes[1].y) > unit * 0.3 else { return nil }
        let jaw = outlines.jaw.filter { v($0) > mouth }.sorted { u($0) < u($1) }
        guard jaw.count > 3, u(jaw.last!) - u(jaw.first!) > unit * 0.3 else { return nil }
        return jaw
    }
}
