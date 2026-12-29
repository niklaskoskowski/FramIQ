import CoreImage
import Foundation
import FramIQCore
import simd

/// Gives all photos of a scene the look of one photo, while each keeps the exposure and white balance it needs for that.
public enum SceneMatching {
    public struct Item: Sendable {
        var photoID: String
        var camera: String?
        var edit: Adjustments
        /// What automatic correction would do on its own.
        var neutral: Adjustments
        var darkening = 1.0
        public init?(photoID: String, camera: String?, edit: Adjustments, image: CIImage, faces: [UnitRect]) {
            guard let colors = AutoCorrection.Colors(image, faces: faces) else { return nil }
            self.init(photoID: photoID, camera: camera, edit: edit, neutral: AutoCorrection.suggest(for: colors, keeping: .neutral))
            darkening = colors.darkening
        }
        init(photoID: String, camera: String?, edit: Adjustments, neutral: Adjustments) {
            self.photoID = photoID; self.camera = camera; self.edit = edit; self.neutral = neutral
        }
    }

    /// The user's choice for the reference is carried over; only the difference between the photos is corrected on top.
    public static func match(_ items: [Item], to reference: Item) -> [String: Adjustments] {
        // In the same light one camera makes the same error, so its photos steady each other.
        var typical: [String: (temperature: Double, tint: Double)] = [:]
        for (camera, own) in Dictionary(grouping: items + [reference], by: { $0.camera ?? "" }) {
            typical[camera] = (median(own.map(\.neutral.temperature)), median(own.map(\.neutral.tint)))
        }
        func balance(_ item: Item) -> (temperature: Double, tint: Double) {
            let camera = typical[item.camera ?? ""] ?? (item.neutral.temperature, item.neutral.tint)
            return ((item.neutral.temperature + camera.temperature) / 2, (item.neutral.tint + camera.tint) / 2)
        }
        let base = balance(reference)
        return Dictionary(items.map { item in
            var result = reference.edit.look(keepingFramingOf: item.edit)
            let own = balance(item)
            func limited(_ value: Double, _ limit: Double) -> Double { min(max(value, -limit), limit) }
            result.temperature = limited(reference.edit.temperature + limited(own.temperature - base.temperature, 40), 100).rounded()
            result.tint = limited(reference.edit.tint + limited(own.tint - base.tint, 30), 100).rounded()
            var exposure = limited(reference.edit.exposure + limited(item.neutral.exposure - reference.neutral.exposure, 1.5), 4)
            // Darker than the user's own choice only as far as white areas allow it.
            let chosen = min(reference.edit.exposure, 0)
            if exposure < chosen { exposure = chosen + (exposure - chosen) * item.darkening }
            result.exposure = (exposure * 20).rounded() / 20
            return (item.photoID, result)
        }, uniquingKeysWith: { first, _ in first })
    }

    private static func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
}

/// A color cast on faces. Only reported, never corrected on its own.
public enum SkinCast: String, Sendable {
    case pink, yellow, green, blue

    /// - Parameter image: the finished picture.
    public static func detect(in image: CIImage, faces: [UnitRect]) -> SkinCast? {
        guard let colors = AutoCorrection.Colors(image, faces: faces) else { return nil }
        let hues = colors.skin.compactMap { color -> Double? in
            let shown = ColorMath.encode(ColorMath.clamp(color)), saturation = (shown.max() - shown.min()) / max(shown.max(), 0.001)
            // Faces in deep shade or without color, as in black and white photos, say nothing.
            return AutoCorrection.encoded(AutoCorrection.luminance(color)) > 0.2 && saturation > 0.06 ? AutoCorrection.hue(color) : nil
        }.sorted()
        guard !hues.isEmpty else { return nil }
        // Wider than the range the correction aims for, so only clear casts are reported.
        return switch hues[hues.count / 2] {
        case ..<(-60): .blue
        case ..<(-8): .pink
        case 45..<65: .yellow
        case 65..<170: .green
        case 170...: .blue
        default: nil
        }
    }
}

/// Transfers the color mood of a reference picture to another photo.
public enum ReferenceLook {
    /// The result fits into a LUT, so it can be used like any other look.
    public static func cube(from image: CIImage, to reference: CIImage) -> ColorCube? {
        guard let from = statistics(image), let to = statistics(reference) else { return nil }
        // The linear map that turns one color distribution into the other with the least change of each color.
        let root = squareRoot(from.covariance), inverse = root.inverse
        let map = inverse * squareRoot(root * to.covariance * root) * inverse
        return ColorCube(size: 33) { color in
            let moved = map * (color - from.mean) + to.mean
            return ColorMath.clamp(moved)
        }
    }

    private static func statistics(_ image: CIImage) -> (mean: RGB, covariance: simd_double3x3)? {
        guard let colors = AutoCorrection.Colors(image, faces: [])?.all.map({ ColorMath.encode(ColorMath.clamp($0)) }), let mean = AutoCorrection.mean(colors) else { return nil }
        var sum = simd_double3x3(0.0)
        for color in colors { let d = color - mean; sum += simd_double3x3(d * d.x, d * d.y, d * d.z) }
        // Never exactly flat, so the map stays moderate for pictures of a single color.
        return (mean, sum * (1 / Double(colors.count)) + simd_double3x3(diagonal: RGB(repeating: 0.002)))
    }

    /// Denman–Beavers iteration; converges quickly for these small positive matrices.
    static func squareRoot(_ matrix: simd_double3x3) -> simd_double3x3 {
        var y = matrix, z = matrix_identity_double3x3
        for _ in 0..<30 { (y, z) = (0.5 * (y + z.inverse), 0.5 * (z + y.inverse)) }
        return y
    }
}
