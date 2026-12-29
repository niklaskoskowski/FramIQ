import Accelerate
import CoreGraphics
import FramIQCore

/// Brightness values of an image, 0…255, row by row.
public struct GrayImage: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) { self.width = width; self.height = height; self.pixels = pixels }

    public init?(_ image: CGImage, width: Int? = nil, height: Int? = nil) {
        let w = width ?? image.width, h = height ?? image.height
        var data = [UInt8](repeating: 0, count: w * h)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        self.init(width: w, height: h, pixels: data)
    }
}

public enum PixelMeasures {
    /// Sharpness 0…1 inside a region: the strongest tiles of a Laplacian. Looking at the best
    /// tiles rather than the average keeps a blurred background from hiding a sharp subject.
    public static func sharpness(_ image: GrayImage, in region: UnitRect = .full) -> Double? {
        let tile = 16
        let x0 = max(1, Int(region.x * Double(image.width))), y0 = max(1, Int(region.y * Double(image.height)))
        let x1 = min(image.width - 1, Int((region.x + region.width) * Double(image.width)))
        let y1 = min(image.height - 1, Int((region.y + region.height) * Double(image.height)))
        guard x1 - x0 >= tile, y1 - y0 >= tile else { return nil }
        var energies: [Double] = []
        image.pixels.withUnsafeBufferPointer { p in
            for ty in stride(from: y0, through: y1 - tile, by: tile) {
                for tx in stride(from: x0, through: x1 - tile, by: tile) {
                    var sum = 0
                    for y in ty..<(ty + tile) {
                        let row = y * image.width
                        for x in tx..<(tx + tile) {
                            let i = row + x
                            let v = 4 * Int(p[i]) - Int(p[i - 1]) - Int(p[i + 1]) - Int(p[i - image.width]) - Int(p[i + image.width])
                            sum += v * v
                        }
                    }
                    energies.append(Double(sum) / Double(tile * tile))
                }
            }
        }
        energies.sort()
        let top = energies.suffix(max(1, energies.count / 10))
        let energy = top.reduce(0, +) / Double(top.count)
        // Scaled on 628 real photos, so that very sharp ones stay distinguishable.
        return min(1, log10(1 + energy) / log10(1 + 30_000))
    }

    public struct Exposure: Sendable { public var score, clippedHighlights, clippedShadows: Double }

    public static func exposure(_ image: GrayImage) -> Exposure {
        var histogram = [Int](repeating: 0, count: 256)
        for value in image.pixels { histogram[Int(value)] += 1 }
        let count = Double(max(image.pixels.count, 1))
        let bright = Double(histogram[253...].reduce(0, +)) / count
        let dark = Double(histogram[...2].reduce(0, +)) / count
        var seen = 0
        let median = Double(histogram.firstIndex { seen += $0; return Double(seen) >= count / 2 } ?? 128) / 255
        // Dark or bright scenes are legitimate, so only the far ends cost points.
        let offCenter = max(0, abs(median - 0.45) - 0.2) * 1.5
        let score = 1 - min(0.5, bright * 4) - min(0.3, dark * 1.5) - offCenter
        return Exposure(score: min(max(score, 0), 1), clippedHighlights: bright, clippedShadows: dark)
    }

    /// 64-bit difference hash: does brightness fall from each pixel to the next?
    public static func hash(_ image: CGImage) -> UInt64? {
        guard let small = GrayImage(image, width: 9, height: 8) else { return nil }
        var hash: UInt64 = 0
        for y in 0..<8 { for x in 0..<8 { hash = hash << 1 | (small.pixels[y * 9 + x] > small.pixels[y * 9 + x + 1] ? 1 : 0) } }
        return hash
    }

    /// Eye opening from its outline: height relative to width, mapped so that 0.1 is closed and 0.3 is open.
    public static func eyeOpenness(_ outline: [CGPoint]) -> Double? {
        guard outline.count >= 4 else { return nil }
        // Measure along the eye's own axis, so tilted heads do not distort the result.
        var axis = (CGPoint.zero, CGPoint.zero), longest = 0.0
        for a in outline { for b in outline { let d = hypot(b.x - a.x, b.y - a.y); if d > longest { longest = d; axis = (a, b) } } }
        guard longest > 0 else { return nil }
        let (a, b) = axis
        let offsets = outline.map { ((b.x - a.x) * ($0.y - a.y) - (b.y - a.y) * ($0.x - a.x)) / longest }
        let ratio = (offsets.max()! - offsets.min()!) / longest
        return min(max((ratio - 0.1) / 0.2, 0), 1)
    }
}
