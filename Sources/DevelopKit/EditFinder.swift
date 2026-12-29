import CoreGraphics
import CoreImage
import FramIQCore
import Foundation
import simd

/// Works out which sliders turn an original into its finished version.
public enum EditFinder {
    public struct Match: Sendable {
        public var adjustments: Adjustments
        /// How alike both pictures are, up to 1.
        public var likeness: Double
        /// Average remaining color difference, 0…1.
        public var error: Double
    }

    /// - Returns: `nil` if both do not show the same photo or the look cannot be described with sliders.
    public static func find(original: CIImage, finished: CGImage) -> Match? {
        guard let from = Raster(original, longEdge: 144), let to = Raster(CIImage(cgImage: finished), longEdge: 144), let place = place(of: to, in: from) else { return nil }
        // Pairs of the same place in both pictures, away from the border and from edges, where small shifts would matter.
        var pairs: [(from: RGB, to: RGB)] = []
        for y in stride(from: 3, to: to.height - 3, by: 2) {
            for x in stride(from: 3, to: to.width - 3, by: 2) where to.contrast(x, y) < 0.12 {
                let u = (Double(x) + 0.5) / Double(to.width), v = (Double(y) + 0.5) / Double(to.height)
                pairs.append((from.color(place.rect.x + u * place.rect.width, place.rect.y + v * place.rect.height), to.color(u, v)))
            }
        }
        guard pairs.count > 150 else { return nil }
        let (adjustments, error) = fit(pairs)
        return error < 0.055 ? Match(adjustments: adjustments, likeness: place.likeness, error: error) : nil
    }

    // MARK: Same photo

    /// The finished photo may be cropped.
    static func place(of part: Raster, in whole: Raster) -> (rect: UnitRect, likeness: Double)? {
        let aspect = Double(part.width) / Double(part.height), full = Double(whole.width) / Double(whole.height)
        let widest = min(1, aspect / full), sample = part.samples(20)
        func likeness(_ r: UnitRect) -> Double { correlation(sample.values, sample.places.map { whole.light(r.x + $0.x * r.width, r.y + $0.y * r.height) }) }
        func rect(_ width: Double, _ x: Double, _ y: Double) -> UnitRect {
            let height = width * full / aspect
            return UnitRect(x: min(max(x, 0), 1 - width), y: min(max(y, 0), max(1 - height, 0)), width: width, height: min(height, 1))
        }
        var best = (rect: rect(widest, (1 - widest) / 2, 0), likeness: -1.0)
        func test(_ r: UnitRect) { let value = likeness(r); if value > best.likeness { best = (r, value) } }
        for step in 0...10 {
            let width = widest * (1 - Double(step) * 0.05), height = width * full / aspect
            for x in stride(from: 0, through: 1 - width + 1e-9, by: 0.025) { for y in stride(from: 0, through: max(1 - height, 0) + 1e-9, by: 0.025) { test(rect(width, x, y)) } }
        }
        guard best.likeness > 0.6 else { return nil }
        for size in [0.02, 0.01, 0.005, 0.0025] {
            for _ in 0..<4 {
                let start = best
                for dw in [-size, 0, size] { for dx in [-size, 0, size] { for dy in [-size, 0, size] {
                    let width = min(max(start.rect.width + dw, 0.2), widest)
                    test(rect(width, start.rect.x + dx, start.rect.y + dy))
                } } }
                if best.likeness == start.likeness { break }
            }
        }
        return best.likeness > 0.88 ? best : nil
    }

    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let n = Double(a.count), ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n
        var ab = 0.0, aa = 0.0, bb = 0.0
        for (x, y) in zip(a, b) { ab += (x - ma) * (y - mb); aa += (x - ma) * (x - ma); bb += (y - mb) * (y - mb) }
        return aa > 1e-6 && bb > 1e-6 ? ab / (aa * bb).squareRoot() : 0
    }

    /// A small picture in encoded Display P3.
    struct Raster {
        let width, height: Int
        private let pixels: [RGB]
        init?(_ image: CIImage, longEdge: Double) {
            let scale = min(1, longEdge / max(image.extent.width, image.extent.height))
            let small = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale])
            guard let cg = Renderer.cgImage(small.cropped(to: small.extent.insetBy(dx: 0.01, dy: 0.01).integral)), cg.width > 16, cg.height > 16, let data = cg.dataProvider?.data as Data? else { return nil }
            (width, height) = (cg.width, cg.height)
            pixels = (0..<cg.height).flatMap { y in (0..<cg.width).map { x in
                let i = y * cg.bytesPerRow + x * 4
                return RGB(Double(data[i]), Double(data[i + 1]), Double(data[i + 2])) / 255
            } }
        }
        func color(_ u: Double, _ v: Double) -> RGB {
            let x = min(max(u * Double(width) - 0.5, 0), Double(width - 1)), y = min(max(v * Double(height) - 0.5, 0), Double(height - 1))
            let x0 = Int(x), y0 = Int(y), x1 = min(x0 + 1, width - 1), y1 = min(y0 + 1, height - 1), fx = x - Double(x0), fy = y - Double(y0)
            let top = pixels[y0 * width + x0] * (1 - fx) + pixels[y0 * width + x1] * fx, bottom = pixels[y1 * width + x0] * (1 - fx) + pixels[y1 * width + x1] * fx
            return top * (1 - fy) + bottom * fy
        }
        func light(_ u: Double, _ v: Double) -> Double { simd_dot(color(u, v), RGB(0.3, 0.6, 0.1)) }
        func contrast(_ x: Int, _ y: Int) -> Double {
            let around = [-1, 0, 1].flatMap { dy in [-1, 0, 1].map { simd_dot(pixels[(y + dy) * width + x + $0], RGB(0.3, 0.6, 0.1)) } }
            return around.max()! - around.min()!
        }
        func samples(_ count: Int) -> (places: [(x: Double, y: Double)], values: [Double]) {
            let places = (0..<count).flatMap { y in (0..<count).map { (x: (Double($0) + 0.5) / Double(count), y: (Double(y) + 0.5) / Double(count)) } }
            return (places, places.map { light($0.x, $0.y) })
        }
    }

    // MARK: Sliders

    private static var sliders: [(path: WritableKeyPath<Adjustments, Double>, scale: Double, limit: Double)] {
        [(\.exposure, 1, 3), (\.temperature, 40, 100), (\.tint, 40, 100), (\.contrast, 40, 100), (\.highlights, 60, 100), (\.shadows, 60, 100),
         (\.whites, 60, 100), (\.blacks, 60, 100), (\.saturation, 40, 100), (\.vibrance, 60, 100)]
    }

    private static func fit(_ pairs: [(from: RGB, to: RGB)]) -> (Adjustments, Double) {
        // Areas that are fully bright or dark say nothing about the sliders.
        let useful = pairs.filter { $0.to.max() < 0.99 && $0.from.max() < 0.99 && $0.to.max() > 0.02 && $0.from.max() > 0.02 }
        let all = useful.count > 100 ? useful : pairs, step = max(all.count / 600, 1)
        let chosen = stride(from: 0, to: all.count, by: step).map { (from: ColorMath.decode(all[$0].from), to: all[$0].to) }
        let sliders = sliders, count = sliders.count
        func made(_ x: [Double]) -> Adjustments {
            var a = Adjustments()
            for (i, slider) in sliders.enumerated() { a[keyPath: slider.path] = x[i] * slider.scale }
            return a
        }
        func differences(_ x: [Double]) -> [Double] {
            let a = made(x), gain = LinearGain(a), transform = ColorTransform(a), factor = ColorMath.p3ToSRGB, back = ColorMath.sRGBToP3, g = RGB(gain.red, gain.green, gain.blue)
            return chosen.flatMap { pair -> [Double] in
                let d = transform(ColorMath.encode(ColorMath.clamp(back * (factor * pair.from * g)))) - pair.to
                return [d.x, d.y, d.z]
            }
        }
        /// Small sliders are preferred: several combinations look nearly the same.
        let hold = 0.00006 * Double(chosen.count)
        func cost(_ d: [Double], _ x: [Double]) -> Double { d.reduce(0) { $0 + min($1 * $1, 0.04) } + hold * x.reduce(0) { $0 + $1 * $1 } }
        var x = [Double](repeating: 0, count: count), d = differences(x), current = cost(d, x), damping = 0.01
        for _ in 0..<30 {
            var slopes: [[Double]] = []
            for i in 0..<count {
                var moved = x
                let h = x[i] > 0 ? -0.02 : 0.02
                moved[i] += h
                slopes.append(zip(differences(moved), d).map { ($0 - $1) / h })
            }
            // Places that do not fit, such as retouched ones, count less.
            let weights = d.map { 1 / max(abs($0) / 0.05, 1) }
            var normal = [[Double]](repeating: [Double](repeating: 0, count: count), count: count), target = [Double](repeating: 0, count: count)
            for i in 0..<count {
                for j in i..<count { var sum = 0.0; for k in d.indices { sum += slopes[i][k] * slopes[j][k] * weights[k] }; normal[i][j] = sum; normal[j][i] = sum }
                var sum = 0.0
                for k in d.indices { sum += slopes[i][k] * d[k] * weights[k] }
                normal[i][i] += hold
                target[i] = -(sum + hold * x[i])
            }
            var improved = false
            while damping < 1e4 {
                var damped = normal
                for i in 0..<count { damped[i][i] *= 1 + damping }
                guard let move = solved(damped, target) else { break }
                let next = zip(zip(x, move).map { $0 + $1 }, sliders).map { min(max($0, -$1.limit / $1.scale), $1.limit / $1.scale) }
                let nd = differences(next), value = cost(nd, next)
                if value < current {
                    improved = current - value > current * 1e-4
                    (x, d, current, damping) = (next, nd, value, damping / 4)
                    break
                }
                damping *= 4
            }
            if !improved { break }
        }
        var a = made(x)
        for slider in sliders { a[keyPath: slider.path] = slider.path == \.exposure ? (a[keyPath: slider.path] * 20).rounded() / 20 : a[keyPath: slider.path].rounded() }
        return (a, d.reduce(0) { $0 + abs($1) } / Double(max(d.count, 1)))
    }

    private static func solved(_ matrix: [[Double]], _ target: [Double]) -> [Double]? {
        var m = matrix, t = target
        let n = t.count
        for i in 0..<n {
            guard let pivot = (i..<n).max(by: { abs(m[$0][i]) < abs(m[$1][i]) }), abs(m[pivot][i]) > 1e-12 else { return nil }
            m.swapAt(i, pivot); t.swapAt(i, pivot)
            for row in 0..<n where row != i {
                let factor = m[row][i] / m[i][i]
                for column in i..<n { m[row][column] -= factor * m[i][column] }
                t[row] -= factor * t[i]
            }
        }
        return (0..<n).map { t[$0] / m[$0][$0] }
    }
}
