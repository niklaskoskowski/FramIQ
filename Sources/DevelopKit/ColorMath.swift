import Foundation
import simd

typealias RGB = SIMD3<Double>

enum ColorMath {
    static func encode(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
    static func decode(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func encode(_ c: RGB) -> RGB { RGB(encode(c.x), encode(c.y), encode(c.z)) }
    static func decode(_ c: RGB) -> RGB { RGB(decode(c.x), decode(c.y), decode(c.z)) }
    static func clamp(_ c: RGB) -> RGB { simd_clamp(c, .zero, .one) }
    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Linear RGB → XYZ for the given primaries and a D65 white point.
    static func toXYZ(r: (Double, Double), g: (Double, Double), b: (Double, Double)) -> simd_double3x3 {
        func xyz(_ p: (Double, Double)) -> RGB { RGB(p.0 / p.1, 1, (1 - p.0 - p.1) / p.1) }
        let primaries = simd_double3x3(xyz(r), xyz(g), xyz(b))
        let scale = primaries.inverse * xyz((0.3127, 0.3290))
        return primaries * simd_double3x3(diagonal: scale)
    }
    static let sRGB = toXYZ(r: (0.64, 0.33), g: (0.30, 0.60), b: (0.15, 0.06))
    static let displayP3 = toXYZ(r: (0.680, 0.320), g: (0.265, 0.690), b: (0.150, 0.060))
    static let rec2020 = toXYZ(r: (0.708, 0.292), g: (0.170, 0.797), b: (0.131, 0.046))
    static let sGamut3Cine = toXYZ(r: (0.766, 0.275), g: (0.225, 0.800), b: (0.089, -0.087))
    static let p3ToSRGB = sRGB.inverse * displayP3
    static let sRGBToP3 = displayP3.inverse * sRGB
}
