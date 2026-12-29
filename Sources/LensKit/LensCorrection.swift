import CoreImage
import Foundation

/// Straightens what a lens bends, removes its color fringes and brightens dark corners.
public struct LensCorrection: Sendable {
    public enum Source: Sendable, Hashable {
        /// Data the camera wrote into the RAW.
        case file
        /// Measured by the Lensfun project; carries the name of the lens.
        case database(String)
    }

    public let source: Source
    /// For each grid point x and y of red, green and blue in the uncorrected picture, 0…1 from the top left corner.
    let positions: [Float]
    let gains: [Float]
    static let columns = 97, rows = 65

    /// Best data for this photo: what the camera wrote, then the database. `nil` if nothing is known about the lens.
    public static func find(for file: URL, width: Double, height: Double) -> LensCorrection? {
        if let own = EmbeddedLensData(file) { return own.correction(width: width, height: height) }
        return LensDatabase.shared?.correction(for: LensInfo(file), width: width, height: height)
    }

    /// Works at any scale of the photo it was made for.
    public func apply(to image: CIImage) -> CIImage {
        let e = image.extent
        guard let kernel = Self.kernel, e.width > 1, e.height > 1 else { return image }
        var redGreen: [Float] = [], blueGain: [Float] = [], furthest = 0.0
        redGreen.reserveCapacity(gains.count * 4)
        blueGain.reserveCapacity(gains.count * 4)
        // Core Image counts rows from the bottom, bitmaps start at the top. Only the way to the source is stored, which stays exact in half precision.
        for i in gains.indices {
            let x = Float(i % Self.columns) / Float(Self.columns - 1), y = Float(i / Self.columns) / Float(Self.rows - 1)
            let p = positions[(i * 6)..<(i * 6 + 6)].map(\.self)
            let shift = [p[0] - x, y - p[1], p[2] - x, y - p[3], p[4] - x, y - p[5]]
            furthest = max(furthest, Double(shift.map(abs).max() ?? 0))
            redGreen += shift[0..<4]
            blueGain += [shift[4], shift[5], gains[i], 1]
        }
        func grid(_ values: [Float]) -> CIImage {
            CIImage(bitmapData: values.withUnsafeBytes { Data($0) }, bytesPerRow: Self.columns * 16, size: CGSize(width: Self.columns, height: Self.rows),
                    format: .RGBAf, colorSpace: nil).clampedToExtent()
        }
        let reach = furthest * max(e.width, e.height) + 4
        let gridArea = CGRect(x: -2, y: -2, width: Self.columns + 4, height: Self.rows + 4)
        return kernel.apply(extent: e, roiCallback: { index, area in index == 0 ? area.insetBy(dx: -reach, dy: -reach) : gridArea },
                            arguments: [image.clampedToExtent(), grid(redGreen), grid(blueGain), CIVector(x: e.minX, y: e.minY, z: e.width, w: e.height),
                                        CIVector(x: CGFloat(Self.columns), y: CGFloat(Self.rows))]) ?? image
    }

    /// Samples with a Catmull-Rom curve, because plain averaging would soften the whole photo.
    private static let kernel: CIKernel? = try? CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        static float4 weights(float t) {
            return float4(((2.0 - t) * t - 1.0) * t, (3.0 * t - 5.0) * t * t + 2.0, ((4.0 - 3.0 * t) * t + 1.0) * t, (t - 1.0) * t * t) * 0.5;
        }
        static float3 sharp(coreimage::sampler image, float2 at) {
            float2 base = floor(at - 0.5), t = at - 0.5 - base;
            float4 wx = weights(t.x), wy = weights(t.y);
            float3 sum = 0.0, low = INFINITY, high = -INFINITY;
            for (int y = 0; y < 4; y++) {
                for (int x = 0; x < 4; x++) {
                    float3 color = image.sample(image.transform(base + float2(x, y) - 0.5)).rgb;
                    sum += color * wx[x] * wy[y];
                    if (x > 0 && x < 3 && y > 0 && y < 3) { low = min(low, color); high = max(high, color); }
                }
            }
            // A little overshoot looks sharp, more of it would draw a line along hard edges.
            float3 slack = (high - low) * 0.2;
            return clamp(sum, low - slack, high + slack);
        }
        static float4 smooth_grid(coreimage::sampler grid, float2 at) {
            float2 base = floor(at - 0.5), t = at - 0.5 - base;
            float4 a = grid.sample(grid.transform(base + 0.5)), b = grid.sample(grid.transform(base + float2(1.5, 0.5)));
            float4 c = grid.sample(grid.transform(base + float2(0.5, 1.5))), d = grid.sample(grid.transform(base + 1.5));
            return mix(mix(a, b, t.x), mix(c, d, t.x), t.y);
        }
        [[stitchable]] float4 straightened(coreimage::sampler image, coreimage::sampler redGreen, coreimage::sampler blueGain,
                                           float4 frame, float2 size, coreimage::destination dest) {
            float2 at = dest.coord();
            // Core Image also asks for pixels around the photo.
            if (any(at < frame.xy) || any(at > frame.xy + frame.zw)) return 0.0;
            float2 node = (at - frame.xy) / frame.zw * (size - 1.0) + 0.5;
            float4 rg = smooth_grid(redGreen, node), bg = smooth_grid(blueGain, node);
            float3 color = sharp(image, at + rg.zw * frame.zw);
            // The same for all colors unless the lens has fringes.
            if (any(abs(rg.xy - rg.zw) * frame.zw > 0.01)) color.r = sharp(image, at + rg.xy * frame.zw).r;
            if (any(abs(bg.xy - rg.zw) * frame.zw > 0.01)) color.b = sharp(image, at + bg.xy * frame.zw).b;
            return float4(color * bg.z, 1.0);
        }
        """).first { $0.name == "straightened" }
}
