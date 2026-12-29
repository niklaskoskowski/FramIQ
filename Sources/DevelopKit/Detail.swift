import CoreImage
import Foundation

/// Noise reduction and sharpening. Sizes follow the picture, so a small preview and the full export look alike.
enum Detail {
    static func apply(to image: CIImage, sharpening: Double, noiseReduction: Double) -> CIImage {
        guard sharpening > 0 || noiseReduction > 0, let encode = kernel("encoded"), let decode = kernel("decoded") else { return image }
        let extent = image.extent, unit = max(extent.width, extent.height) / 4000
        // Judged by perceived brightness. The exponent keeps values above white, which an sRGB curve would cut off.
        var result = encode.apply(extent: extent, arguments: [image]) ?? image
        if noiseReduction > 0, let smooth = all.first(where: { $0.name == "denoised" }) {
            let amount = noiseReduction / 100
            for pass in 0..<3 {
                let step = unit * pow(2, Double(pass)), reach = 2 * step + 1
                result = smooth.apply(extent: extent, roiCallback: { _, rect in rect.insetBy(dx: -reach, dy: -reach) },
                                      arguments: [result.clampedToExtent(), step, 0.045 * amount / pow(1.6, Double(pass)), 0.12 * amount]) ?? result
            }
        }
        if sharpening > 0, let sharpen = kernel("sharpened") {
            let soft = result.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: max(unit, 0.35)]).cropped(to: extent)
            result = sharpen.apply(extent: extent, arguments: [result, soft, sharpening / 100 * 2.2]) ?? result
        }
        return (decode.apply(extent: extent, arguments: [result]) ?? result).cropped(to: extent)
    }

    /// A soft edge is a mix of subject and background. With the background known, the color of the subject follows.
    static func withoutFringe(_ image: CIImage, old: CIImage, mask: CIImage) -> CIImage {
        kernel("separatedEdge")?.apply(extent: image.extent, arguments: [image, old, mask]) ?? image
    }

    static func clipping(_ image: CIImage) -> CIImage { kernel("clipped")?.apply(extent: image.extent, arguments: [image]) ?? image }

    private static func kernel(_ name: String) -> CIColorKernel? { all.first { $0.name == name } as? CIColorKernel }
    private static let all: [CIKernel] = (try? CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        [[stitchable]] float4 encoded(coreimage::sample_t image) { return float4(sign(image.rgb) * pow(abs(image.rgb), 1.0 / 2.2), image.a); }
        [[stitchable]] float4 decoded(coreimage::sample_t image) { return float4(sign(image.rgb) * pow(abs(image.rgb), 2.2), image.a); }
        static float brightness(float3 color) { return dot(color, float3(0.2126, 0.7152, 0.0722)); }

        [[stitchable]] float4 separatedEdge(coreimage::sample_t image, coreimage::sample_t old, coreimage::sample_t mask) {
            float share = clamp(mask.r, 0.0, 1.0);
            if (share > 0.995 || share < 0.005) return image;
            float3 own = (image.rgb - (1 - share) * old.rgb) / max(share, 0.35);
            // The estimate gets unsure where little of the subject is left.
            return float4(clamp(mix(image.rgb, own, smoothstep(0.05, 0.4, share)), 0.0, max(image.rgb * 2, float3(0.02))), image.a);
        }

        // Averages neighbors that look alike. Brightness and color are weighed apart, because colored noise bothers more and carries less detail.
        [[stitchable]] float4 denoised(coreimage::sampler image, float step, float light, float hue, coreimage::destination dest) {
            float2 center = dest.coord();
            float4 own = image.sample(image.transform(center));
            float ownLight = brightness(own.rgb), lightSum = 0, lightWeight = 0, colorWeight = 0;
            float3 ownColor = own.rgb - ownLight, colorSum = 0;
            const float spline[3] = { 0.375, 0.25, 0.0625 };
            for (int y = -2; y <= 2; y++) {
                for (int x = -2; x <= 2; x++) {
                    float3 other = image.sample(image.transform(center + float2(x, y) * step)).rgb;
                    float otherLight = brightness(other), base = spline[abs(x)] * spline[abs(y)], difference = otherLight - ownLight;
                    float3 otherColor = other - otherLight, shift = otherColor - ownColor;
                    float weight = base * exp(-difference * difference / (2 * light * light));
                    lightSum += otherLight * weight; lightWeight += weight;
                    weight = base * exp(-(dot(shift, shift) + difference * difference) / (2 * hue * hue));
                    colorSum += otherColor * weight; colorWeight += weight;
                }
            }
            return float4(lightSum / lightWeight + colorSum / colorWeight, own.a);
        }

        // Changes brightness only, leaves faint noise alone and limits bright and dark rims.
        [[stitchable]] float4 sharpened(coreimage::sample_t image, coreimage::sample_t soft, float amount) {
            float detail = brightness(image.rgb) - brightness(soft.rgb);
            detail *= smoothstep(0.002, 0.012, abs(detail));
            return float4(image.rgb + clamp(detail * amount, -0.12, 0.12), image.a);
        }

        // Linear values of 254 and 1 out of 255.
        [[stitchable]] float4 clipped(coreimage::sample_t image) {
            float high = max(image.r, max(image.g, image.b)), low = min(image.r, min(image.g, image.b));
            if (image.a < 0.5) return image;
            if (high >= 0.9911) return float4(0.9, 0.02, 0.02, image.a);
            if (low <= 0.00031) return float4(0.02, 0.1, 0.9, image.a);
            return image;
        }
        """)) ?? []
}
