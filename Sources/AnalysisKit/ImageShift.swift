import CoreGraphics
import Foundation
import FramIQCore

/// A tiny picture with only its details, for comparing neighboring photos.
public struct ShiftImage: Sendable {
    static let long = 96
    let width, height: Int
    let values: [Float]

    public init?(_ image: CGImage) {
        let scale = Double(Self.long) / Double(max(image.width, image.height, 1))
        guard let gray = GrayImage(image, width: max(Int(Double(image.width) * scale), 16), height: max(Int(Double(image.height) * scale), 16)) else { return nil }
        self.init(gray)
    }

    /// Sky and ground look alike wherever the camera points, so only details smaller than about a tenth of the picture count.
    init(_ gray: GrayImage) {
        (width, height) = (gray.width, gray.height)
        let w = width, h = height, radius = 4
        var sums = [Float](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h {
            var row: Float = 0
            for x in 0..<w {
                row += Float(gray.pixels[y * w + x])
                sums[(y + 1) * (w + 1) + x + 1] = sums[y * (w + 1) + x + 1] + row
            }
        }
        var result = [Float](repeating: 0, count: w * h)
        for y in 0..<h {
            let top = max(y - radius, 0), bottom = min(y + radius + 1, h)
            for x in 0..<w {
                let left = max(x - radius, 0), right = min(x + radius + 1, w)
                let sum = sums[bottom * (w + 1) + right] - sums[top * (w + 1) + right] - sums[bottom * (w + 1) + left] + sums[top * (w + 1) + left]
                result[y * w + x] = Float(gray.pixels[y * w + x]) - sum / Float((bottom - top) * (right - left))
            }
        }
        values = result
    }

    /// The best match when the camera turned sideways or up and down by 12 to 80 percent of the picture.
    public func shift(to next: ShiftImage) -> ImageShift? {
        guard width == next.width, height == next.height else { return nil }
        let inPlace = match(next, 0, 0)
        var best = ImageShift(x: 0, y: 0, match: -1, matchInPlace: inPlace)
        func search(_ long: Int, _ short: Int, _ offset: (Int, Int) -> (Int, Int)) {
            for along in (long * 12 / 100)...(long * 80 / 100) {
                for sign in [-1, 1] {
                    for across in -(short / 10)...(short / 10) {
                        let (dx, dy) = offset(along * sign, across), value = match(next, dx, dy)
                        if value > best.match { best = ImageShift(x: Double(dx) / Double(width), y: Double(dy) / Double(height), match: value, matchInPlace: inPlace) }
                    }
                }
            }
        }
        search(width, height) { ($0, $1) }
        search(height, width) { ($1, $0) }
        return best
    }

    /// Correlation of the overlap when `next` shows what lies `dx`, `dy` further.
    private func match(_ next: ShiftImage, _ dx: Int, _ dy: Int) -> Double {
        let x0 = max(dx, 0), x1 = min(width, width + dx), y0 = max(dy, 0), y1 = min(height, height + dy)
        guard x1 - x0 >= 8, y1 - y0 >= 8 else { return -1 }
        var product: Float = 0, own: Float = 0, other: Float = 0
        values.withUnsafeBufferPointer { a in
            next.values.withUnsafeBufferPointer { b in
                for y in y0..<y1 {
                    let row = y * width, shifted = (y - dy) * width - dx
                    for x in x0..<x1 {
                        let u = a[row + x], v = b[shifted + x]
                        product += u * v; own += u * u; other += v * v
                    }
                }
            }
        }
        // Empty areas such as a clear sky match everything and prove nothing.
        let area = Float((x1 - x0) * (y1 - y0))
        guard own / area > 4, other / area > 4 else { return -1 }
        return Double(product / (own * other).squareRoot())
    }
}
