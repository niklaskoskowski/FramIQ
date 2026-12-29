import CoreImage
import Foundation
import FramIQCore
import simd

/// Suggests exposure and white balance for one photo. Everything else in an edit stays as it is.
public enum AutoCorrection {
    /// Skin of every tone lies in this hue range under neutral light; brightness differs, so it is not used as a target.
    static let skinHue = 10.0...36.0

    /// - Parameter faces: the main faces, in the coordinates of the uncropped picture.
    public static func suggest(for image: CIImage, faces: [UnitRect], keeping edit: Adjustments = .neutral) -> Adjustments? {
        guard let colors = Colors(image, faces: faces) else { return nil }
        return suggest(for: colors, keeping: edit)
    }

    static func suggest(for colors: Colors, keeping edit: Adjustments) -> Adjustments {
        var result = edit
        (result.temperature, result.tint) = whiteBalance(colors.all, skin: colors.skin)
        result.exposure = 0
        result.exposure = exposure(colors.all, skin: colors.skin, gain: gain(result))
        if result.exposure < 0 { result.exposure = (result.exposure * colors.darkening * 20).rounded() / 20 }
        return result
    }

    /// Linear colors of a small version of the picture and the average color of each main face.
    struct Colors: Sendable {
        let all: [RGB]
        let skin: [RGB]
        /// How much a picture may be darkened, 0…1. White areas without detail would only turn gray.
        let darkening: Double

        init?(_ image: CIImage, faces: [UnitRect]) {
            let scale = min(1, 256 / max(image.extent.width, image.extent.height))
            guard let small = Renderer.cgImage(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)), space: CGColorSpace(name: CGColorSpace.sRGB)!),
                  let data = small.dataProvider?.data as Data? else { return nil }
            func pixels(in rect: UnitRect) -> [RGB] {
                let left = max(0, Int(rect.x * Double(small.width))), right = min(small.width, Int(((rect.x + rect.width) * Double(small.width)).rounded(.up)))
                let top = max(0, Int(rect.y * Double(small.height))), bottom = min(small.height, Int(((rect.y + rect.height) * Double(small.height)).rounded(.up)))
                guard left < right, top < bottom else { return [] }
                return (top..<bottom).flatMap { y in
                    (left..<right).map { x in
                        let i = y * small.bytesPerRow + x * 4
                        return ColorMath.decode(RGB(Double(data[i]), Double(data[i + 1]), Double(data[i + 2])) / 255)
                    }
                }
            }
            all = pixels(in: .full)
            guard !all.isEmpty else { return nil }
            let white = ColorMath.decode(RGB(repeating: 0.985)).x
            darkening = max(0, 1 - Double(all.count { $0.min() > white }) / Double(all.count) / 0.04)
            // Only the middle of each face, without hair and background.
            skin = faces.compactMap { face in
                AutoCorrection.mean(pixels(in: UnitRect(x: face.x + face.width * 0.25, y: face.y + face.height * 0.3, width: face.width * 0.5, height: face.height * 0.45)))
            }
        }
    }

    static func gain(_ a: Adjustments) -> RGB { let g = LinearGain(a); return RGB(g.red, g.green, g.blue) }
    private static func gain(temperature: Double, tint: Double) -> RGB {
        var a = Adjustments()
        (a.temperature, a.tint) = (temperature, tint)
        return gain(a)
    }
    static func mean(_ colors: [RGB]) -> RGB? { colors.isEmpty ? nil : colors.reduce(RGB(), +) / Double(colors.count) }
    static func luminance(_ c: RGB) -> Double { simd_dot(c, RGB(0.2126, 0.7152, 0.0722)) }
    static func encoded(_ value: Double) -> Double { ColorMath.encode(RGB(repeating: min(max(value, 0), 1))).x }

    static func hue(_ linear: RGB) -> Double {
        let c = ColorMath.encode(ColorMath.clamp(linear)), high = c.max(), range = high - c.min()
        guard range > 0.001 else { return 0 }
        let sector = high == c.x ? (c.y - c.z) / range : high == c.y ? 2 + (c.z - c.x) / range : 4 + (c.x - c.y) / range
        // −180…180, so reds do not jump.
        return sector * 60 > 180 ? sector * 60 - 360 : sector * 60
    }

    static func whiteBalance(_ colors: [RGB], skin: [RGB]) -> (temperature: Double, tint: Double) {
        var temperature = 0.0, tint = 0.0, confidence = 0.0
        // Look for nearly gray areas. Repeating finds them under a stronger cast as well.
        for _ in 0..<4 {
            let gain = gain(temperature: temperature, tint: tint)
            // The less color a pixel has, the more it counts.
            var sum = RGB(), weight = 0.0
            for color in colors {
                let shown = color * gain, high = shown.max()
                guard high > 0.02, high < 0.85 else { continue }
                let share = max(0, 1 - (high - shown.min()) / high / 0.5)
                sum += shown * share * share
                weight += share * share
            }
            confidence = min(1, weight / Double(colors.count) / 0.1)
            guard confidence > 0.1, (sum / weight).min() > 0 else { break }
            let average = sum / weight
            temperature += log2(average.z / average.x) / 1.2 * 100
            tint += log2(average.y / (average.x * average.z).squareRoot()) / 0.4 * 100
            (temperature, tint) = (min(max(temperature, -60), 60), min(max(tint, -60), 60))
        }
        // Correct most of the cast, not all of it: warm evening light should stay warm.
        let wanted = (temperature * 0.6 * confidence, tint * 0.6 * confidence)
        // The hue of a face in deep shade or in a black and white photo says nothing.
        let skin = skin.filter { encoded(luminance($0)) > 0.2 && ($0.max() - $0.min()) / $0.max() > 0.1 }
        guard !skin.isEmpty else { return (wanted.0.rounded(), wanted.1.rounded()) }

        // Natural skin matters more than neutral walls, but shade must not tint the whole scene.
        var best = (cost: Double.infinity, temperature: 0.0, tint: 0.0)
        for t in stride(from: -36.0, through: 16, by: 2) {
            for g in stride(from: -24.0, through: 24, by: 2) {
                let gain = gain(temperature: t, tint: g)
                let off = skin.map { face in
                    let hue = hue(face * gain)
                    return max(skinHue.lowerBound - hue, hue - skinHue.upperBound, 0)
                }.reduce(0, +) / Double(skin.count)
                let cost = off * off * 1.5 + pow(t - wanted.0, 2) + pow(g - wanted.1, 2)
                if cost < best.cost { best = (cost, t, g) }
            }
        }
        return (best.temperature, best.tint)
    }

    static func exposure(_ colors: [RGB], skin: [RGB], gain: RGB) -> Double {
        let values = colors.map { luminance($0 * gain) }.sorted()
        func percentile(_ p: Double) -> Double { values[min(values.count - 1, Int(p * Double(values.count)))] }
        // Half the way to a medium brightness keeps dark and bright moods recognizable.
        var stops = 0.5 * log2(0.18 / max(percentile(0.5), 0.005))
        // Highlights keep their detail. A picture that is already clipped is not pushed further.
        let room = max(0, log2(0.92 / max(percentile(0.98), 0.01)))
        stops = min(max(min(stops, room), -1), 1)
        if let face = mean(skin).map({ luminance($0 * gain) }), face > 0 {
            // Wide limits on purpose, so no skin tone is pulled towards another.
            let shown = encoded(face * pow(2, stops))
            // Backlit faces may cost a little of the background, not all of it.
            if shown < 0.28 { stops = max(stops, min(log2(ColorMath.decode(RGB(repeating: 0.28)).x / face), room + 0.5)) }
            if shown > 0.85 { stops = min(stops, log2(ColorMath.decode(RGB(repeating: 0.85)).x / face)) }
        }
        return (min(max(stops, -1.5), 1.5) * 20).rounded() / 20
    }
}
