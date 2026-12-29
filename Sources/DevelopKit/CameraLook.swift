import CoreGraphics
import CoreImage
import Foundation
import simd

/// The camera's own look (for Fujifilm including film simulation), learned by comparing
/// the neutral RAW with the camera JPEG of the same shot.
public struct CameraLook: Sendable {
    public let cube: ColorCube
    /// Average color error after the fit, 0…1. Large values mean RAW and JPEG do not belong together.
    public let error: Double
    public var isReliable: Bool { error < 0.08 }

    public func apply(to image: CIImage) -> CIImage { cube.apply(to: image, in: CGColorSpace(name: CGColorSpace.displayP3)!) }

    public init?(raw: CGImage, jpeg: CGImage) {
        // Small versions hide differences in lens correction between RAW and JPEG.
        let width = 72, height = max(1, Int((72 * Double(raw.height) / Double(raw.width)).rounded()))
        guard let from = Self.pixels(raw, width, height), let to = Self.pixels(jpeg, width, height) else { return nil }
        self.init(from: from, to: to)
    }

    init?(from: [RGB], to: [RGB]) {
        let terms = 10
        var normal = [[Double]](repeating: [Double](repeating: 0, count: terms), count: terms)
        var target = [RGB](repeating: .zero, count: terms)
        for (a, b) in zip(from, to) {
            let t = Self.terms(a)
            // Fit the difference, so the regularization below pulls toward "no change".
            for i in 0..<terms { target[i] += t[i] * (b - a); for j in 0..<terms { normal[i][j] += t[i] * t[j] } }
        }
        for i in 0..<terms { normal[i][i] += Double(from.count) * 0.0005 }
        guard let weights = Self.solve(normal, target) else { return nil }
        func map(_ c: RGB) -> RGB { ColorMath.clamp(zip(Self.terms(c), weights).reduce(c) { $0 + $1.0 * $1.1 }) }
        error = (zip(from, to).reduce(0) { $0 + simd_length_squared(map($1.0) - $1.1) / 3 } / Double(max(from.count, 1))).squareRoot()
        cube = ColorCube(size: 33, map)
    }

    private static func terms(_ c: RGB) -> [Double] {
        [1, c.x, c.y, c.z, c.x * c.x, c.y * c.y, c.z * c.z, c.x * c.y, c.y * c.z, c.x * c.z]
    }

    private static func solve(_ matrix: [[Double]], _ right: [RGB]) -> [RGB]? {
        var m = matrix, r = right
        for i in m.indices {
            guard let pivot = (i..<m.count).max(by: { abs(m[$0][i]) < abs(m[$1][i]) }), abs(m[pivot][i]) > 1e-12 else { return nil }
            m.swapAt(i, pivot); r.swapAt(i, pivot)
            for row in m.indices where row != i {
                let factor = m[row][i] / m[i][i]
                for column in i..<m.count { m[row][column] -= factor * m[i][column] }
                r[row] -= factor * r[i]
            }
        }
        return m.indices.map { r[$0] / m[$0][$0] }
    }

    private static func pixels(_ image: CGImage, _ width: Int, _ height: Int) -> [RGB]? {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: data.count, by: 4).map { RGB(Double(data[$0]), Double(data[$0 + 1]), Double(data[$0 + 2])) / 255 }
    }
}
