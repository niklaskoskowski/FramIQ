import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import FramIQCore
import simd
import Synchronization

public enum LUTError: LocalizedError {
    case notACube, oneDimensional, unsupportedSize(Int), wrongCount
    public var errorDescription: String? {
        switch self {
        case .notACube: "Die Datei ist keine gültige .cube-LUT."
        case .oneDimensional: "1D-LUTs werden nicht unterstützt."
        case .unsupportedSize(let size): "Die LUT hat \(size) Punkte. Unterstützt werden 2 bis 65."
        case .wrongCount: "Die LUT ist unvollständig."
        }
    }
}

/// A 3D color table, red changing fastest, as in `.cube` files and Core Image.
public struct ColorCube: Sendable, Hashable {
    public let size: Int
    let table: [SIMD4<Float>]

    init(size: Int, table: [SIMD4<Float>]) { self.size = size; self.table = table }

    init(size: Int, _ transform: (RGB) -> RGB) {
        self.size = size
        var table: [SIMD4<Float>] = []
        table.reserveCapacity(size * size * size)
        let top = Double(size - 1)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            table.append(SIMD4(SIMD3<Float>(transform(RGB(Double(r), Double(g), Double(b)) / top)), 1))
        } } }
        self.table = table
    }

    public init(contentsOf url: URL) throws {
        guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { throw LUTError.notACube }
        try self.init(text: text)
    }

    public init(text: String) throws {
        var size: Int?
        var low = SIMD3<Float>.zero, high = SIMD3<Float>.one
        var values: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard let first = words.first, !first.hasPrefix("#") else { continue }
            func triple(_ words: some Sequence<Substring>) -> SIMD3<Float>? {
                let numbers = words.compactMap { Float($0) }
                return numbers.count == 3 && numbers.allSatisfy(\.isFinite) ? SIMD3(numbers) : nil
            }
            switch first {
            case "LUT_1D_SIZE": throw LUTError.oneDimensional
            case "LUT_3D_SIZE":
                guard words.count == 2, let value = Int(words[1]) else { throw LUTError.notACube }
                guard (2...65).contains(value) else { throw LUTError.unsupportedSize(value) }
                size = value
            case "DOMAIN_MIN": low = triple(words.dropFirst()) ?? low
            case "DOMAIN_MAX": high = triple(words.dropFirst()) ?? high
            default: if let value = triple(words) { values.append(value) }
            }
        }
        guard let size else { throw LUTError.notACube }
        guard values.count == size * size * size else { throw LUTError.wrongCount }
        let source = ColorCube(size: size, table: values.map { SIMD4($0, 1) })
        if low == .zero, high == .one { self = source } else {
            guard (high - low).min() > 0 else { throw LUTError.notACube }
            let base = RGB(low), span = RGB(high - low)
            self.init(size: size) { source.sample(($0 - base) / span) }
        }
    }

    /// Trilinear lookup, clamped to the table.
    func sample(_ color: RGB) -> RGB {
        let position = ColorMath.clamp(color) * Double(size - 1)
        let low = simd_min(floor(position), RGB(repeating: Double(max(size - 2, 0))))
        let t = position - low
        var result = RGB.zero
        for corner in 0..<8 {
            let offset = RGB(Double(corner & 1), Double(corner >> 1 & 1), Double(corner >> 2 & 1))
            let cell = low + offset
            let weight = simd_mix(1 - t, t, offset)
            let value = table[Int(cell.x) + size * (Int(cell.y) + size * Int(cell.z))]
            result += RGB(Double(value.x), Double(value.y), Double(value.z)) * weight.x * weight.y * weight.z
        }
        return result
    }

    public func text(title: String) -> String {
        let name = title.filter { $0 != "\"" && !$0.isNewline }
        let locale = Locale(identifier: "en_US_POSIX")
        return "TITLE \"\(name)\"\nLUT_3D_SIZE \(size)\n"
            + table.map { String(format: "%.6f %.6f %.6f", locale: locale, $0.x, $0.y, $0.z) }.joined(separator: "\n") + "\n"
    }

    /// Building a table takes longer than anything else while a slider moves, and unchanged ones are needed again and again.
    static func cached(_ transform: ColorTransform) -> ColorCube {
        if let known = cache.withLock({ $0.first { $0.transform == transform }?.cube }) { return known }
        let cube = ColorCube(size: 33, transform.callAsFunction)
        cache.withLock { $0.append((transform, cube)); if $0.count > 24 { $0.removeFirst() } }
        return cube
    }
    private static let cache = Mutex<[(transform: ColorTransform, cube: ColorCube)]>([])

    var data: Data { table.withUnsafeBytes { Data($0) } }

    func apply(to image: CIImage, in space: CGColorSpace) -> CIImage {
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(size)
        filter.cubeData = data
        filter.colorSpace = space
        return filter.outputImage ?? image
    }
}

/// Input encodings that log LUTs expect.
enum LogCurve {
    static func encode(_ v: Double, _ input: LUTInput) -> Double {
        switch input {
        case .rec709: ColorMath.encode(v)
        // Fujifilm F-Log2 data sheet
        case .fLog2: v >= 0.000889 ? 0.245281 * log10(5.555556 * v + 0.064829) + 0.384316 : 8.799461 * v + 0.092864
        // Sony technical summary for S-Gamut3.Cine/S-Log3
        case .sLog3: v >= 0.01125 ? (420 + log10((v + 0.01) / 0.19) * 261.5) / 1023 : (v * (171.2102946929 - 95) / 0.01125 + 95) / 1023
        }
    }
    static func gamut(_ input: LUTInput) -> simd_double3x3 {
        switch input {
        case .rec709: matrix_identity_double3x3
        case .fLog2: ColorMath.rec2020.inverse * ColorMath.sRGB
        case .sLog3: ColorMath.sGamut3Cine.inverse * ColorMath.sRGB
        }
    }
}

/// A LUT together with what it expects, ready to apply to a scene.
public struct PreparedLUT: Sendable {
    public let input: LUTInput
    private let cube: ColorCube
    /// Log LUTs see light up to eight times white; beyond that they clip.
    private static let range = 8.0

    public init(_ cube: ColorCube, input: LUTInput) {
        self.input = input
        guard input != .rec709 else { self.cube = cube; return }
        // One table does it all: undo the shaper, convert to the camera's log space, look up.
        let gamut = LogCurve.gamut(input)
        self.cube = ColorCube(size: 64) { shaped in
            let linear = gamut * (shaped * shaped * shaped * Self.range)
            return cube.sample(RGB(LogCurve.encode(linear.x, input), LogCurve.encode(linear.y, input), LogCurve.encode(linear.z, input)))
        }
    }

    func apply(to image: CIImage, strength: Double) -> CIImage {
        guard strength > 0 else { return image }
        let result: CIImage
        if input == .rec709 {
            result = cube.apply(to: image, in: CGColorSpace(name: CGColorSpace.sRGB)!)
        } else {
            let clamp = CIFilter.colorClamp()
            let scale = 1 / Self.range
            clamp.inputImage = image.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: scale, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: scale, z: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: scale),
            ])
            let gamma = CIFilter.gammaAdjust()
            gamma.inputImage = clamp.outputImage
            gamma.power = 1 / 3
            let lookup = CIFilter.colorCube()
            lookup.inputImage = gamma.outputImage
            lookup.cubeDimension = Float(cube.size)
            lookup.cubeData = cube.data
            let decode = CIFilter.sRGBToneCurveToLinear()
            decode.inputImage = lookup.outputImage
            result = decode.outputImage ?? image
        }
        guard strength < 100 else { return result }
        let mix = CIFilter.mix()
        mix.inputImage = result
        mix.backgroundImage = image
        mix.amount = Float(strength / 100)
        return mix.outputImage ?? result
    }
}
