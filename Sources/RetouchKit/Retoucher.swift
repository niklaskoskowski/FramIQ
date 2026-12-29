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
        if a.retouch.clothes > 0, let clothes = map.clothes, let size = map.parts.map(\.height).max() {
            let e = image.extent
            result = ironed(result, clothes: clothes, faceHeight: size * e.height, amount: min(a.retouch.clothes / 100, 1))
        }
        for part in map.parts {
            let strength = (strengths[part.faceID] ?? 100) / 100
            guard strength > 0 else { continue }
            let area = pixels(part.area, in: image.extent)
            func amount(_ value: Double) -> Double { min(value / 100 * strength, 1) }
            if !a.retouch.isNeutral { result = refined(result, a.retouch, part, strength: strength, area: area, faceHeight: part.height * image.extent.height) }
            if a.retouch.glassesGlare + a.retouch.flyawayHair + a.retouch.jawLine > 0 { result = finished(result, a.retouch, part, strength: strength, area: area, faceHeight: part.height * image.extent.height) }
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

    /// Glare on glasses, single hairs next to the head and the shadow below the jaw.
    static func finished(_ image: CIImage, _ r: Retouch, _ part: FaceMap.Part, strength: Double, area: CGRect, faceHeight: Double) -> CIImage {
        guard let extras = part.extras else { return image }
        let source = image.cropped(to: area).applyingFilter("CILinearToSRGBToneCurve").clampedToExtent(), pixels = source.cropped(to: area)
        func fitted(_ mask: CGImage) -> CIImage {
            CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
                .transformed(by: CGAffineTransform(scaleX: area.width / CGFloat(mask.width), y: area.height / CGFloat(mask.height)))
                .transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY)).cropped(to: area)
        }
        func blurred(_ image: CIImage, _ share: Double) -> CIImage { image.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(0.6, faceHeight * share)]).cropped(to: area) }
        let extra = fitted(extras), skin = fitted(part.skin)
        // Only the background counts, so the color of the hair does not bleed into it.
        // What stands out from it is probably a hair and must not count either.
        let everything = Kernels.apply(Kernels.background, [pixels, extra], like: pixels)
        let background = Kernels.apply(Kernels.plain, [everything, blurred(everything, 0.03)], like: pixels)
        let face = Kernels.apply(Kernels.weighted, [pixels, skin, CIImage(color: .black).cropped(to: area), CIVector(x: 0, y: 0)], like: pixels)
            .applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: area)]).clampedToExtent().cropped(to: area)
        func amount(_ value: Double) -> Double { min(value / 100 * strength, 1) }
        let dark = Kernels.apply(Kernels.darkest, [pixels], like: pixels).clampedToExtent()
        let result = Kernels.apply(Kernels.finished, [pixels, blurred(source, 0.004), blurred(background, 0.012), blurred(background, 0.03), blurred(background, 0.08), blurred(dark, 0.014), blurred(dark, 0.04),
                                                      face, extra, CIVector(x: amount(r.glassesGlare), y: amount(r.flyawayHair), z: amount(r.jawLine))], like: pixels)
        return result.applyingFilter("CISRGBToneCurveToLinear").cropped(to: area.insetBy(dx: 1, dy: 1).integral.intersection(area.insetBy(dx: 0.5, dy: 0.5))).composited(over: image)
    }

    /// Softens light and shadow of creases. The weave, seams and prints are finer or stronger and stay.
    static func ironed(_ image: CIImage, clothes: CGImage, faceHeight: Double, amount: Double) -> CIImage {
        let e = image.extent, source = image.applyingFilter("CILinearToSRGBToneCurve")
        let mask = CIImage(cgImage: clothes, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(scaleX: e.width / CGFloat(clothes.width), y: e.height / CGFloat(clothes.height))).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY)).cropped(to: e)
        // Only cloth is averaged, so neither skin nor background bleeds into it.
        let cloth = Kernels.apply(Kernels.background, [source, mask], like: image)
        func blurred(_ radius: Double) -> CIImage { cloth.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: e) }
        // Prints are left out of the average, otherwise the cloth around them would glow.
        let first = blurred(max(3, faceHeight * 0.14))
        let plain = Kernels.apply(Kernels.plain, [cloth, first], like: image).applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(3, faceHeight * 0.14)]).cropped(to: e)
        return Kernels.apply(Kernels.creases, [source, blurred(max(0.8, faceHeight * 0.014)), plain, mask, amount], like: image).applyingFilter("CISRGBToneCurveToLinear").cropped(to: e)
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
    static let background = named("background"), darkest = named("darkest"), finished = named("finished"), creases = named("creases"), plain = named("plain")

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
        [[stitchable]] float4 plain(coreimage::sample_t cloth, coreimage::sample_t average) {
            if (cloth.a < 0.02 || average.a < 0.02) return float4(0);
            float difference = length(cloth.rgb / cloth.a - average.rgb / average.a);
            return cloth * (1.0 - smoothstep(0.1, 0.2, difference));
        }
        // Creases are light and shadow only, so the color of the cloth stays. Stronger contrast is a seam, a print or an edge.
        [[stitchable]] float4 creases(coreimage::sample_t image, coreimage::sample_t soft, coreimage::sample_t average, coreimage::sample_t mask, float amount) {
            if (soft.a < 0.02 || average.a < 0.02) return image;
            float s = max(light(soft.rgb / soft.a), 0.01), a = max(light(average.rgb / average.a), 0.01), difference = a - s;
            float strength = 0.0081 / (difference * difference + 0.0081);
            float gain = clamp((s + difference * strength * 0.9) / s, 0.4, 2.5);
            return float4(mix(image.rgb, image.rgb * gain, mask.g * amount), 1);
        }
        // Pixels next to the head with their weight as opacity.
        [[stitchable]] float4 background(coreimage::sample_t image, coreimage::sample_t extras) { return float4(image.rgb * extras.g, extras.g); }
        [[stitchable]] float4 darkest(coreimage::sample_t image) { return float4(float3(min(min(image.r, image.g), image.b)), 1); }
        // amounts: glare on glasses, single hairs, shadow below the jaw.
        [[stitchable]] float4 finished(coreimage::sample_t image, coreimage::sample_t soft, coreimage::sample_t close, coreimage::sample_t near, coreimage::sample_t far, coreimage::sample_t dark, coreimage::sample_t wide,
                                       coreimage::sample_t face, coreimage::sample_t extras, float3 amounts) {
            float3 c = image.rgb;
            // The pupil is dark even behind glare, so its wider surroundings count as well.
            // Glare lies over the eye like a bright veil: even the darkest color becomes light. Taking it away brings back contrast.
            if (amounts.x > 0 && face.a > 0.001) {
                float3 skin = face.rgb / face.a;
                float base = min(min(skin.r, skin.g), skin.b), veil = clamp((max(dark.r, wide.r) - base) / max(1.0 - base, 0.2), 0.0, 0.75) * extras.r * amounts.x;
                c = (c - veil * float3(0.96, 1.0, 0.98)) / (1.0 - veil);
                c = max(c, float3(0));
            }
            // A thin line on calm background is a hair. Where the background itself changes, nothing happens.
            if (amounts.y > 0 && close.a > 0.01 && near.a > 0.01 && far.a > 0.01) {
                float3 N = near.rgb / near.a, F = far.rgb / far.a, C = close.rgb / close.a;
                // Next to the edge of something larger even the closest average differs.
                float calm = (1.0 - smoothstep(0.05, 0.13, length(N - F))) * (1.0 - smoothstep(0.035, 0.085, length(C - N)));
                float line = smoothstep(0.008, 0.03, length(soft.rgb - N));
                c = mix(c, N + clamp(image.rgb - soft.rgb, -0.02, 0.02), line * calm * extras.g * amounts.y);
            }
            // Overexposed skin has no shadow to deepen, it would only turn gray.
            c *= 1.0 - 0.28 * extras.b * amounts.z * (1.0 - smoothstep(0.7, 0.9, light(soft.rgb)));
            return float4(c, 1);
        }
        // Keeps the detail of a picture and replaces what lies below it.
        [[stitchable]] float4 swapped(coreimage::sample_t image, coreimage::sample_t old, coreimage::sample_t fresh) { return float4(image.rgb - old.rgb + fresh.rgb, 1); }
        """)) ?? []
}
