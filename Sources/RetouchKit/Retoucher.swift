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
            if !a.retouch.isNeutral { result = refined(result, a.retouch, part, strength: strength, area: area, faceHeight: part.height * image.extent.height) }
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

    // MARK: Finer retouching

    /// All corrections in one pass. They only move broad areas of light and color, so pores and hair stay as they are.
    static func refined(_ image: CIImage, _ r: Retouch, _ part: FaceMap.Part, strength: Double, area: CGRect, faceHeight: Double) -> CIImage {
        guard let zones = part.zones, let lines = part.lines else { return image }
        let source = image.cropped(to: area).applyingFilter("CILinearToSRGBToneCurve").clampedToExtent()
        func fitted(_ mask: CGImage) -> CIImage {
            CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
                .transformed(by: CGAffineTransform(scaleX: area.width / CGFloat(mask.width), y: area.height / CGFloat(mask.height)))
                .transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY)).cropped(to: area)
        }
        let skin = fitted(part.skin), zone = fitted(zones), line = fitted(lines), pixels = source.cropped(to: area)
        /// Average of nearby skin only. Eyes, hair and background do not bleed in.
        func weighted(_ choice: CIVector) -> CIImage { Kernels.apply(Kernels.weighted, [pixels, skin, zone, choice], like: pixels) }
        func blurred(_ image: CIImage, _ share: Double) -> CIImage { image.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(1, faceHeight * share)]).cropped(to: area) }
        func average(_ image: CIImage) -> CIImage { image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: area)]).clampedToExtent().cropped(to: area) }
        let face = weighted(CIVector(x: 0, y: 1))
        let near = blurred(weighted(CIVector(x: 0, y: 0)), 0.028), far = blurred(weighted(CIVector(x: 1, y: 0)), 0.1)
        let fine = source.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.5, faceHeight * 0.0045)]).cropped(to: area)
        func amount(_ value: Double) -> Double { min(value / 100 * strength, 1) }
        let first = CIVector(x: amount(r.shine), y: amount(r.redness), z: amount(r.darkCircles), w: amount(r.eyeWhites))
        let second = CIVector(x: amount(r.foreheadLines), y: amount(r.eyeLines), z: amount(r.frownLines), w: amount(r.neckLines))
        let third = CIVector(x: amount(r.neckTone), y: amount(r.dodgeBurn))
        let result = Kernels.apply(Kernels.refined, [pixels, fine, near, far, average(face), average(weighted(CIVector(x: 0, y: -1))), skin, zone, line, first, second, third], like: pixels)
        // Whole pixels only, otherwise a half transparent line shows at the border.
        return result.applyingFilter("CISRGBToneCurveToLinear").cropped(to: area.insetBy(dx: 1, dy: 1).integral.intersection(area.insetBy(dx: 0.5, dy: 0.5))).composited(over: image)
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
        let average = soft.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(2, faceHeight * 0.05)])
        return Kernels.apply(Kernels.even, [source, soft, average, 0.05], like: source).cropped(to: area).applyingFilter("CISRGBToneCurveToLinear").cropped(to: area)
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
    static let even = named("evened"), swap = named("swapped"), weighted = named("weighted"), refined = named("refined")

    static func apply(_ kernel: CIColorKernel?, _ arguments: [Any], like image: CIImage) -> CIImage {
        kernel?.apply(extent: image.extent, arguments: arguments) ?? image
    }

    private static func named(_ name: String) -> CIColorKernel? { all.first { $0.name == name } as? CIColorKernel }
    private static let all: [CIKernel] = (try? CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // Moves the color towards the average of its surroundings. What differs clearly from them, such as a mole or an edge, stays.
        [[stitchable]] float4 evened(coreimage::sample_t image, coreimage::sample_t soft, coreimage::sample_t average, float threshold) {
            float3 difference = average.rgb - soft.rgb;
            float strength = dot(difference, difference) / 3.0, limit = threshold * threshold;
            return float4(image.rgb + difference * (limit / (strength + limit)), 1);
        }
        // Color times weight, with the weight as opacity. After a blur, dividing gives the average of the weighted pixels.
        // choice.x: leave out the area under the eyes. choice.y: 1 leaves out the neck, -1 keeps only the neck.
        [[stitchable]] float4 weighted(coreimage::sample_t image, coreimage::sample_t skin, coreimage::sample_t zones, float2 choice) {
            float weight = skin.r * (1.0 - choice.x * zones.r);
            weight *= choice.y > 0.5 ? 1.0 - min(zones.b / max(skin.r, 0.01), 1.0) : (choice.y < -0.5 ? min(zones.b / max(skin.r, 0.01), 1.0) : 1.0);
            return float4(image.rgb * weight, weight);
        }
        static float light(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
        [[stitchable]] float4 refined(coreimage::sample_t image, coreimage::sample_t fine, coreimage::sample_t near, coreimage::sample_t far, coreimage::sample_t face,
                                      coreimage::sample_t neck, coreimage::sample_t skinMask, coreimage::sample_t zones, coreimage::sample_t lines, float4 a, float4 b, float2 d) {
            float3 c = image.rgb, F = fine.rgb;
            float skin = skinMask.r;
            float3 M = near.a > 0.02 ? near.rgb / near.a : F, W = far.a > 0.02 ? far.rgb / far.a : M, T = face.a > 0.001 ? face.rgb / face.a : W;
            float lF = light(F), lM = max(light(M), 0.02), lW = max(light(W), 0.02);
            // Wrinkles are narrow and darker than their surroundings. Much stronger contrast is a mole or a hair and stays.
            float wrinkle = lines.r * b.x + lines.g * b.y + lines.b * b.z + zones.b * b.w, band = lF - lM;
            wrinkle = min(wrinkle, 1.0) * 0.0225 / (band * band + 0.0225);
            c -= band * wrinkle * (band < 0 ? 0.85 : 0.4);
            // Uneven light, larger than wrinkles and smaller than the shape of the face.
            c -= (lM - lW) * skin * d.y * 0.55;
            // Shiny skin loses its color. It gets back the color of the skin around it and keeps its pores.
            float limit = lW + 0.05, excess = lF - limit;
            if (a.x > 0 && excess > 0) {
                float3 matte = W * ((limit + 0.3 * excess) / lW);
                c = mix(c, matte + (image.rgb - F), smoothstep(0.0, 0.1, excess) * skin * a.x * 0.85);
            }
            // More red than the face as a whole.
            float red = (F.r - F.g) / max(lF, 0.05) - (T.r - T.g) / max(light(T), 0.05);
            float shift = max(red, 0.0) * smoothstep(0.02, 0.12, red) * skin * a.y * 0.8 * light(c);
            c += float3(-0.62, 0.2, 0.08) * shift;
            // Under the eyes: towards the brightness and color of the cheek.
            float under = zones.r * a.z;
            c += under * (0.8 * clamp(lW - lM, 0.0, 0.22) * (W / lW) + 0.6 * (W / lW - M / lM) * lM);
            // White of the eyes: less yellow and red, slightly brighter.
            float white = zones.g * a.w;
            c = mix(c, float3(light(c)), 0.6 * white) * (1.0 + 0.14 * white);
            if (neck.a > 0.001) {
                float3 N = neck.rgb / neck.a;
                c += clamp(T - N, -0.15, 0.15) * zones.b * d.x * 0.7 * clamp(light(c) / max(light(N), 0.05), 0.3, 1.2);
            }
            return float4(c, 1);
        }
        // Keeps the detail of a picture and replaces what lies below it.
        [[stitchable]] float4 swapped(coreimage::sample_t image, coreimage::sample_t old, coreimage::sample_t fresh) { return float4(image.rgb - old.rgb + fresh.rgb, 1); }
        """)) ?? []
}
