import Foundation
import FramIQCore
import simd

/// Exposure and white balance as linear gains, applied before anything can clip.
public struct LinearGain: Sendable, Hashable {
    public let red, green, blue: Double
    public init(_ a: Adjustments) {
        let t = a.temperature / 100, tint = a.tint / 100
        let raw = RGB(pow(2, 0.6 * t), pow(2, -0.4 * tint), pow(2, -0.6 * t))
        // White balance must not change brightness.
        let luminance = simd_dot(raw, RGB(0.2126, 0.7152, 0.0722))
        let gain = raw / luminance * pow(2, a.exposure)
        (red, green, blue) = (gain.x, gain.y, gain.z)
    }
}

/// All tone and color sliders as one function from color to color, in encoded Display P3.
/// Rendering and LUT export share it, so a saved LUT looks like the preview.
public struct ColorTransform: Sendable, Hashable {
    private let contrast, highlights, shadows, saturation, whites, blacks, vibrance: Double
    private let grading: Grading
    private let curve: MonotoneCurve?
    private let bands: [BandShift]

    public init(_ a: Adjustments) {
        contrast = a.contrast / 100
        highlights = a.highlights / 100
        shadows = a.shadows / 100
        saturation = a.saturation / 100
        whites = a.whites / 100
        blacks = a.blacks / 100
        vibrance = a.vibrance / 100
        grading = a.grading
        curve = a.curve == Adjustments.linearCurve ? nil : MonotoneCurve(values: a.curve)
        bands = a.bands.allSatisfy(\.isNeutral) ? [] : a.bands
    }

    public var isIdentity: Bool {
        contrast == 0 && highlights == 0 && shadows == 0 && saturation == 0 && curve == nil && bands.isEmpty
            && whites == 0 && blacks == 0 && vibrance == 0 && grading.isNeutral
    }

    func callAsFunction(_ input: RGB) -> RGB {
        var c = ColorMath.clamp(input)
        if highlights != 0 || shadows != 0 || whites != 0 {
            let y = luminance(c)
            if y > 0.0001 { c *= toned(y) / y }
        }
        if blacks != 0 {
            // Added instead of multiplied, so black without any color stays without color.
            c += pow(1 - min(luminance(c), 1), 4) * blacks * 0.12
        }
        if contrast != 0 {
            let clamped = ColorMath.clamp(c)
            let target = contrast > 0 ? clamped * clamped * (3 - 2 * clamped) : 0.5 + (clamped - 0.5) * 0.5
            c = simd_mix(clamped, target, RGB(repeating: abs(contrast)))
        }
        if let curve { c = RGB(curve(c.x), curve(c.y), curve(c.z)) }
        if saturation != 0 {
            c = simd_mix(RGB(repeating: luminance(c)), c, RGB(repeating: 1 + saturation))
        }
        if vibrance != 0 { c = vivid(ColorMath.clamp(c)) }
        if !bands.isEmpty { c = shifted(ColorMath.clamp(c)) }
        if !grading.isNeutral { c = graded(ColorMath.clamp(c)) }
        return ColorMath.clamp(c)
    }

    private func luminance(_ c: RGB) -> Double { simd_dot(c, RGB(0.2290, 0.6917, 0.0793)) }

    /// Strengths are chosen so brightness order is always preserved.
    private func toned(_ y: Double) -> Double {
        var y = y
        let low = 1 - ColorMath.smoothstep(0, 0.6, y), high = ColorMath.smoothstep(0.4, 1, y)
        y *= 1 + low * shadows * (shadows > 0 ? 0.8 : 0.6)
        y += high * highlights * (highlights > 0 ? 0.25 * (1 - y) : 0.25 * y)
        // Mostly the brightest tones; raised far enough, they turn pure white.
        y *= 1 + whites * 0.3 * min(y, 1) * min(y, 1)
        return y
    }

    private func vivid(_ c: RGB) -> RGB {
        let high = c.max(), chroma = high - c.min()
        guard chroma > 0.0001 else { return c }
        let strength = chroma / high
        // Skin lies between red and yellow and is changed only half as much.
        let warm = high == c.x && c.y >= c.z ? 60 * (c.y - c.z) / chroma : -1
        let skin = ColorMath.smoothstep(5, 15, warm) * (1 - ColorMath.smoothstep(38, 50, warm))
        return simd_mix(RGB(repeating: luminance(c)), c, RGB(repeating: 1 + vibrance * (1 - strength) * (1 - 0.5 * skin)))
    }

    private func graded(_ c: RGB) -> RGB {
        let y = luminance(c), dark = 1 - ColorMath.smoothstep(0, 0.55, y), bright = ColorMath.smoothstep(0.45, 1, y)
        var result = c
        for (tone, weight) in [(grading.shadows, dark), (grading.midtones, max(1 - dark - bright, 0)), (grading.highlights, bright)] where !tone.isNeutral && weight > 0 {
            let color = hueRotated(RGB(1, 0, 0), high: 1, low: 0, hue: tone.hue)
            // Only the difference to gray of the same brightness, so the tint does not brighten or darken.
            result += (color - luminance(color)) * (tone.strength / 100 * weight * 0.25)
            result += RGB(repeating: tone.luminance / 100 * weight * 0.2 * y * (1 - y) * 2)
        }
        return result
    }

    private func shifted(_ c: RGB) -> RGB {
        let high = c.max(), low = c.min(), chroma = high - low
        guard chroma > 0.0001 else { return c }
        var hue = if high == c.x { (c.y - c.z) / chroma } else if high == c.y { (c.z - c.x) / chroma + 2 } else { (c.x - c.y) / chroma + 4 }
        hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)

        // Blend the two neighboring bands, so there are no edges between colors.
        var shift = BandShift()
        for (index, band) in HueBand.allCases.enumerated() {
            let next = HueBand.allCases[(index + 1) % HueBand.allCases.count]
            let span = (next.center - band.center + 360).truncatingRemainder(dividingBy: 360)
            let position = (hue - band.center + 360).truncatingRemainder(dividingBy: 360)
            guard position < span else { continue }
            let t = position / span
            let a = bands[band.rawValue], b = bands[next.rawValue]
            shift = BandShift(hue: a.hue + (b.hue - a.hue) * t, saturation: a.saturation + (b.saturation - a.saturation) * t,
                              luminance: a.luminance + (b.luminance - a.luminance) * t)
            break
        }
        // Gray has no hue, so weak colors are affected less by luminance.
        let strength = high > 0 ? chroma / high : 0
        let y = luminance(c)
        var result = hueRotated(c, high: high, low: low, hue: hue + shift.hue / 100 * 30)
        let rotatedY = luminance(result)
        if rotatedY > 0.0001 { result *= y / rotatedY }
        result = simd_mix(RGB(repeating: y), result, RGB(repeating: 1 + shift.saturation / 100))
        return result * (1 + shift.luminance / 100 * 0.5 * strength)
    }

    private func hueRotated(_ c: RGB, high: Double, low: Double, hue: Double) -> RGB {
        let h = (hue + 360).truncatingRemainder(dividingBy: 360) / 60, chroma = high - low
        let x = chroma * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let rgb: RGB = switch h {
        case ..<1: RGB(chroma, x, 0)
        case ..<2: RGB(x, chroma, 0)
        case ..<3: RGB(0, chroma, x)
        case ..<4: RGB(0, x, chroma)
        case ..<5: RGB(x, 0, chroma)
        default: RGB(chroma, 0, x)
        }
        return rgb + low
    }
}

/// Curve through five evenly spaced points that never overshoots (Fritsch–Carlson).
struct MonotoneCurve: Sendable, Hashable {
    private let values: [Double]
    private let slopes: [Double]

    init(values: [Double]) {
        self.values = values
        let step = 1 / Double(values.count - 1)
        let secants = zip(values.dropFirst(), values).map { ($0 - $1) / step }
        slopes = values.indices.map { i in
            if i == 0 { return secants[0] }
            if i == values.count - 1 { return secants[i - 1] }
            let a = secants[i - 1], b = secants[i]
            return a * b <= 0 ? 0 : 2 * a * b / (a + b)
        }
    }

    func callAsFunction(_ x: Double) -> Double {
        let n = values.count - 1
        let position = min(max(x, 0), 1) * Double(n)
        let i = min(Int(position), n - 1), t = position - Double(i), h = 1 / Double(n)
        let t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * values[i] + (t3 - 2 * t2 + t) * h * slopes[i]
            + (-2 * t3 + 3 * t2) * values[i + 1] + (t3 - t2) * h * slopes[i + 1]
        return min(max(y, 0), 1)
    }
}
