import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import FramIQCore

/// Applies the retouching of an edit to a photo, before any other adjustment.
public enum Retoucher {
    /// - Parameters:
    ///   - map: needed for skin, eyes and teeth; single spots work without it.
    ///   - strengths: percent per face, 100 if a face is missing.
    public static func apply(to image: CIImage, _ a: Adjustments, map: FaceMap?, strengths: [String: Double] = [:]) -> CIImage {
        guard a.needsFaces && map != nil || !a.spots.isEmpty else { return image }
        var result = image
        for spot in a.spots { result = healed(result, spot) }
        guard a.needsFaces, let map else { return result.cropped(to: image.extent) }
        for part in map.parts {
            let strength = (strengths[part.faceID] ?? 100) / 100
            guard strength > 0 else { continue }
            let area = pixels(part.area, in: image.extent)
            func amount(_ value: Double) -> Double { min(value / 100 * strength, 1) }
            if a.skinSmoothing > 0 {
                result = blend(smoothed(result, area: area, faceHeight: part.height * image.extent.height), over: result, mask: part.skin, amount(a.skinSmoothing), area)
            }
            if a.eyeBrightness > 0 {
                let bright = result.cropped(to: area).applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.45])
                result = blend(bright, over: result, mask: part.eyes, amount(a.eyeBrightness), area)
            }
            if a.teethWhitening > 0, let teeth = part.teeth {
                let white = result.cropped(to: area).applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.35])
                    .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.2])
                result = blend(white, over: result, mask: teeth, amount(a.teethWhitening), area)
            }
        }
        return result.cropped(to: image.extent)
    }

    private static func pixels(_ rect: UnitRect, in extent: CGRect) -> CGRect {
        CGRect(x: extent.minX + rect.x * extent.width, y: extent.minY + (1 - rect.y - rect.height) * extent.height, width: rect.width * extent.width, height: rect.height * extent.height)
    }

    private static func blend(_ top: CIImage, over image: CIImage, mask: CGImage, _ amount: Double, _ area: CGRect) -> CIImage {
        // The values are amounts, not colors.
        let mask = CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(scaleX: area.width / CGFloat(mask.width), y: area.height / CGFloat(mask.height)))
            .transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY))
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: amount, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: amount, z: 0),
                                                          "inputBVector": CIVector(x: 0, y: 0, z: amount)])
        let blend = CIFilter.blendWithMask()
        blend.inputImage = top
        blend.backgroundImage = image
        blend.maskImage = mask.composited(over: CIImage(color: .black).cropped(to: image.extent))
        return blend.outputImage ?? image
    }

    /// Evens out patches of color and brightness. Finer detail such as pores and stronger contrast such as moles and wrinkles stay.
    static func smoothed(_ image: CIImage, area: CGRect, faceHeight: Double) -> CIImage {
        // Work on perceived brightness, so dark and light skin are treated alike.
        let source = image.cropped(to: area).applyingFilter("CILinearToSRGBToneCurve").clampedToExtent()
        let soft = source.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.6, faceHeight * 0.004)])
        let even = edgePreserving(soft, radius: max(2, faceHeight * 0.05), threshold: 0.055)
        return Kernels.apply(Kernels.swap, [source, soft, even], like: source).cropped(to: area).applyingFilter("CISRGBToneCurveToLinear").cropped(to: area)
    }

    /// Guided filter: averages flat areas and keeps everything with more contrast than `threshold`.
    private static func edgePreserving(_ image: CIImage, radius: Double, threshold: Double) -> CIImage {
        func mean(_ image: CIImage) -> CIImage { image.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]) }
        let average = mean(image)
        let share = Kernels.apply(Kernels.contrast, [mean(Kernels.apply(Kernels.square, [image], like: image)), average, threshold * threshold], like: image)
        return Kernels.apply(Kernels.mix, [average, image, mean(share)], like: image)
    }

    private static let opaque = ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]

    // MARK: Spots

    /// Covers a spot with nearby skin and takes over the light around the spot, so no edge shows.
    static func healed(_ image: CIImage, _ spot: RetouchSpot) -> CIImage {
        let e = image.extent, radius = max(1, spot.radius * max(e.width, e.height))
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: e.minX + x * e.width, y: e.minY + (1 - y) * e.height) }
        let target = point(spot.x, spot.y), source = point(spot.sourceX, spot.sourceY)
        let area = CGRect(x: target.x - radius * 4, y: target.y - radius * 4, width: radius * 8, height: radius * 8).integral
        let moved = image.clampedToExtent().transformed(by: CGAffineTransform(translationX: (target.x - source.x).rounded(), y: (target.y - source.y).rounded())).cropped(to: area)
        let own = image.clampedToExtent().cropped(to: area)

        func disc(_ inner: Double, _ outer: Double) -> CIImage {
            let gradient = CIFilter.radialGradient()
            gradient.center = target
            (gradient.radius0, gradient.radius1) = (Float(inner), Float(outer))
            (gradient.color0, gradient.color1) = (.white, .black)
            return gradient.outputImage!.cropped(to: area)
        }
        let hole = disc(radius * 1.15, radius * 1.3)
        /// Color of the surroundings, without the spot itself.
        func surroundings(_ image: CIImage) -> CIImage {
            let cut = CIFilter.blendWithMask()
            cut.inputImage = CIImage.empty()
            cut.backgroundImage = image
            cut.maskImage = hole
            return (cut.outputImage ?? image).applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                .applyingFilter("CIColorMatrix", parameters: opaque).cropped(to: area)
        }
        let patch = Kernels.apply(Kernels.swap, [moved, surroundings(moved), surroundings(own)], like: moved).cropped(to: area)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = patch
        blend.backgroundImage = own
        blend.maskImage = disc(radius * 0.85, radius * 1.2)
        return (blend.outputImage ?? own).cropped(to: area).composited(over: image).cropped(to: e)
    }
}

/// Exact arithmetic on opaque pictures. The built-in blend filters also add up opacity and clamp values.
private enum Kernels {
    static let square = named("square"), contrast = named("contrast"), mix = named("mixed"), swap = named("swapped")

    static func apply(_ kernel: CIColorKernel?, _ arguments: [Any], like image: CIImage) -> CIImage {
        kernel?.apply(extent: image.extent, arguments: arguments) ?? image
    }

    private static func named(_ name: String) -> CIColorKernel? { all.first { $0.name == name } as? CIColorKernel }
    private static let all: [CIKernel] = (try? CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 square(coreimage::sample_t a) { return float4(a.rgb * a.rgb, 1); }
        // Variance compared with the threshold: 0 in flat areas, close to 1 at edges.
        [[stitchable]] float4 contrast(coreimage::sample_t squares, coreimage::sample_t mean, float threshold) {
            float3 variance = max(squares.rgb - mean.rgb * mean.rgb, 0.0);
            return float4(variance / (variance + threshold), 1);
        }
        [[stitchable]] float4 mixed(coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t share) { return float4(mix(a.rgb, b.rgb, share.rgb), 1); }
        // Keeps the detail of a picture and replaces what lies below it.
        [[stitchable]] float4 swapped(coreimage::sample_t image, coreimage::sample_t old, coreimage::sample_t fresh) { return float4(image.rgb - old.rgb + fresh.rgb, 1); }
        """)) ?? []
}
