import CoreImage
import Foundation
import FramIQCore
import simd

/// Turns a neutral spot or a kind of light into temperature and tint.
public enum WhiteBalance {
    public enum Light: String, Sendable, CaseIterable, Identifiable {
        case tungsten, fluorescent, daylight, flash, cloudy, shade
        public var id: String { rawValue }
        public var kelvin: Double {
            switch self {
            case .tungsten: 2850
            case .fluorescent: 3800
            case .daylight: 5500
            case .flash: 5900
            case .cloudy: 6500
            case .shade: 7500
            }
        }
    }

    /// Settings that make this spot of the unedited photo gray. `nil` if it is too dark or too bright to tell.
    public static func neutral(at x: Double, _ y: Double, in image: CIImage) -> (temperature: Double, tint: Double)? {
        let e = image.extent, side = max(3, max(e.width, e.height) * 0.003).rounded()
        let area = CGRect(x: e.minX + x * e.width - side / 2, y: e.minY + (1 - y) * e.height - side / 2, width: side, height: side).integral.intersection(e)
        guard !area.isEmpty else { return nil }
        var pixel = [Float](repeating: 0, count: 4)
        let average = image.cropped(to: area).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: area)])
        Renderer.context.render(average, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
        let color = RGB(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
        guard color.min() > 0.002, color.max() < 0.98 else { return nil }
        return settings(for: color)
    }

    static func settings(for color: RGB) -> (temperature: Double, tint: Double) {
        // The reverse of `LinearGain`: red and blue are pulled apart by the temperature, green is moved by the tint.
        let t = log2(color.z / color.x) / 1.2
        let tint = -(0.6 * t + log2(color.x / color.y)) / 0.4
        func limited(_ value: Double) -> Double { min(max(value * 100, -100), 100).rounded() }
        return (limited(t), limited(tint))
    }

    /// Temperature slider that turns the camera's choice into another kind of light.
    public static func temperature(for light: Light, chosenByCamera kelvin: Double) -> Double {
        min(max(log2(redToBlue(kelvin) / redToBlue(light.kelvin)) / 1.2 * 100, -100), 100).rounded()
    }

    /// Red compared with blue in the light of a black body (approximation by Kim et al., then to linear sRGB).
    static func redToBlue(_ kelvin: Double) -> Double {
        let t = min(max(kelvin, 2000), 25000), i = 1000 / t
        let x = t < 4000 ? -0.2661239 * i * i * i - 0.2343589 * i * i + 0.8776956 * i + 0.179910 : -3.0258469 * i * i * i + 2.1070379 * i * i + 0.2226347 * i + 0.240390
        let x2 = x * x, x3 = x2 * x
        let y: Double = if t < 2222 { -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683 }
            else if t < 4000 { -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867 }
            else { 3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483 }
        let width = x / y, depth = (1 - x - y) / y
        let red = 3.2406 * width - 1.5372 - 0.4986 * depth, blue = 0.0557 * width - 0.2040 + 1.0570 * depth
        return max(red, 0.01) / max(blue, 0.01)
    }
}
