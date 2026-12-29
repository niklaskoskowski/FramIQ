import CoreGraphics
import Foundation
import Vision

/// Turns, scales and crops a face so that eyes, nose and mouth sit where the network expects them.
enum FaceAligner {
    /// Left eye, right eye, nose tip and mouth corners as seen in the picture, in a 112 × 112 crop (from OpenCV's SFace).
    static let target: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// Five points in pixels, origin top left.
    static func points(_ landmarks: FaceObservation.Landmarks2D, size: CGSize) -> [CGPoint]? {
        func all(_ region: FaceObservation.Landmarks2D.Region) -> [CGPoint] { region.pointsInImageCoordinates(size, origin: .upperLeft) }
        func center(_ points: [CGPoint]) -> CGPoint? {
            points.isEmpty ? nil : CGPoint(x: points.map(\.x).reduce(0, +) / Double(points.count), y: points.map(\.y).reduce(0, +) / Double(points.count))
        }
        guard let a = center(all(landmarks.leftEye)), let b = center(all(landmarks.rightEye)) else { return nil }
        let (left, right) = a.x <= b.x ? (a, b) : (b, a)
        let axis = CGPoint(x: right.x - left.x, y: right.y - left.y)
        guard hypot(axis.x, axis.y) > 1 else { return nil }
        // Measured along the line between the eyes, so a tilted head works too.
        func along(_ p: CGPoint) -> Double { p.x * axis.x + p.y * axis.y }
        func down(_ p: CGPoint) -> Double { p.y * axis.x - p.x * axis.y }
        let lips = all(landmarks.outerLips)
        guard let mouthLeft = lips.min(by: { along($0) < along($1) }), let mouthRight = lips.max(by: { along($0) < along($1) }),
              let nose = all(landmarks.noseCrest).max(by: { down($0) < down($1) }) else { return nil }
        return [left, right, nose, mouthLeft, mouthRight]
    }

    /// Best rotation, scale and shift from `points` to the target positions (least squares).
    static func transform(from points: [CGPoint]) -> CGAffineTransform? {
        guard points.count == target.count else { return nil }
        let n = Double(points.count)
        func mean(_ p: [CGPoint]) -> CGPoint { CGPoint(x: p.map(\.x).reduce(0, +) / n, y: p.map(\.y).reduce(0, +) / n) }
        let from = mean(points), to = mean(target)
        var dot = 0.0, cross = 0.0, spread = 0.0
        for (p, q) in zip(points, target) {
            let x = p.x - from.x, y = p.y - from.y, u = q.x - to.x, v = q.y - to.y
            dot += x * u + y * v
            cross += x * v - y * u
            spread += x * x + y * y
        }
        guard spread > 0 else { return nil }
        let a = dot / spread, b = cross / spread
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: to.x - a * from.x + b * from.y, ty: to.y - b * from.x - a * from.y)
    }

    /// Red, green and blue planes, 0…255.
    static func picture(_ image: CGImage, points: [CGPoint]) -> [Float]? {
        guard let transform = transform(from: points) else { return nil }
        let side = FaceNetwork.side, size = CGSize(width: image.width, height: image.height)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            // Work with the origin at the top left, then draw the picture upright.
            context.translateBy(x: 0, y: Double(side)); context.scaleBy(x: 1, y: -1)
            context.concatenate(transform)
            context.translateBy(x: 0, y: size.height); context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: size))
            return true
        }
        guard drawn else { return nil }
        return (0..<3).flatMap { channel in stride(from: channel, to: pixels.count, by: 4).map { Float(pixels[$0]) } }
    }
}
