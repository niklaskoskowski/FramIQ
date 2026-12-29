import CoreGraphics
import CoreImage
import Foundation
import FramIQCore

/// Something that disappears from a photo: where the pixels that cover it come from, for every painted place.
public struct Removal: Sendable {
    struct Part: Sendable {
        /// Part of the photo that was searched, 0…1.
        var area: UnitRect
        /// x and y of the source in pixels of this map, then 1 where the map is valid.
        var offsets: CIImage
        /// White where the photo is covered, with a soft border.
        var mask: CIImage
        /// How deep the covered place is, as a share of the long edge of the photo.
        var depth: Double
    }
    var parts: [Part]
    /// Places without enough surroundings to copy from.
    public var failures = 0
    public var isEmpty: Bool { parts.isEmpty }
}

public enum ObjectRemover {
    /// Longest edge of the part that is searched for one place.
    private static let limit = 760.0

    /// `nil` if the pictures cannot be read.
    /// - Parameters:
    ///   - photo: the preview, so the result is the same at every size.
    ///   - painted: bright where something has to go, any size.
    public static func find(in photo: CGImage, painted: CGImage) -> Removal? {
        guard let pixels = PixelGrid(photo), let marks = GrayGrid(painted) else { return nil }
        let width = painted.width, height = painted.height, long = Double(max(width, height))
        let marked = (0..<width * height).map { marks.value(x: (Double($0 % width) + 0.5) / Double(width), y: (Double($0 / width) + 0.5) / Double(height)) > 0.1 }
        guard marked.contains(true) else { return Removal(parts: []) }
        let places = areas(marked, width, height, gap: Int(long * 0.008))
        let results = Results(count: places.count)
        DispatchQueue.concurrentPerform(iterations: places.count) { index in results.set(part(places[index], marked, width, height, pixels), at: index) }
        let parts = results.values.compactMap(\.self)
        return Removal(parts: parts, failures: places.count - parts.count)
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Removal.Part?]
        init(count: Int) { items = Array(repeating: nil, count: count) }
        func set(_ value: Removal.Part?, at index: Int) { lock.withLock { items[index] = value } }
        var values: [Removal.Part?] { lock.withLock { items } }
    }

    private struct Box { var left: Int, top: Int, right: Int, bottom: Int }

    /// Painted places that belong together, including those only a small gap apart.
    private static func areas(_ marked: [Bool], _ width: Int, _ height: Int, gap: Int) -> [Box] {
        let near = PatchFiller.distances(marked.map { !$0 }, width, height)
        var open = near.map { $0 <= Int32(gap) }, found: [Box] = []
        for start in open.indices where open[start] {
            var queue = [start], next = 0, box = Box(left: width, top: height, right: -1, bottom: -1)
            open[start] = false
            while next < queue.count {
                let i = queue[next], x = i % width, y = i / width
                next += 1
                if marked[i] { box = Box(left: min(box.left, x), top: min(box.top, y), right: max(box.right, x), bottom: max(box.bottom, y)) }
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < width && ny < height && open[ny * width + nx] {
                    open[ny * width + nx] = false
                    queue.append(ny * width + nx)
                }
            }
            if box.right >= 0 { found.append(box) }
        }
        return found
    }

    private static func part(_ box: Box, _ marked: [Bool], _ width: Int, _ height: Int, _ photo: PixelGrid) -> Removal.Part? {
        let long = Double(max(width, height)), size = Double(max(box.right - box.left, box.bottom - box.top) + 1)
        // Enough surroundings to choose from, but close enough to look alike.
        let margin = max(size * 1.1, long * 0.06)
        let left = max(0, Double(box.left) - margin) / Double(width), top = max(0, Double(box.top) - margin) / Double(height)
        let right = min(Double(width), Double(box.right + 1) + margin) / Double(width), bottom = min(Double(height), Double(box.bottom + 1) + margin) / Double(height)
        let w = (right - left) * Double(photo.width), h = (bottom - top) * Double(photo.height), scale = min(1, limit / max(w, h))
        let columns = max(1, Int((w * scale).rounded())), rows = max(1, Int((h * scale).rounded()))
        var colors = [PatchFiller.Pixel](repeating: .zero, count: columns * rows), hole = [Bool](repeating: false, count: columns * rows)
        let step = max(1, Int((1 / scale).rounded(.up)))
        for y in 0..<rows {
            for x in 0..<columns {
                let px = left * Double(photo.width) + Double(x) / scale, py = top * Double(photo.height) + Double(y) / scale
                var sum = PatchFiller.Pixel.zero
                for dy in 0..<step { for dx in 0..<step { let c = photo.color(Int(px) + dx, Int(py) + dy); sum += PatchFiller.Pixel(Float(c.r), Float(c.g), Float(c.b), 0) } }
                colors[y * columns + x] = sum / Float(step * step)
                let mx = min(width - 1, Int((left + (right - left) * (Double(x) + 0.5) / Double(columns)) * Double(width))), my = min(height - 1, Int((top + (bottom - top) * (Double(y) + 0.5) / Double(rows)) * Double(height)))
                hole[y * columns + x] = marked[my * width + mx]
            }
        }
        // One pixel more, because the painted area is coarser than the photo.
        hole = PatchFiller.distances(hole.map { !$0 }, columns, rows).map { $0 <= 1 }
        guard let field = PatchFiller.fill(colors, width: columns, height: rows, hole: hole, blocked: hole) else { return nil }
        let outside = PatchFiller.distances(hole.map { !$0 }, columns, rows)
        var map = [Float](repeating: 0, count: columns * rows * 4), mask = [UInt8](repeating: 0, count: columns * rows)
        for i in hole.indices {
            if field.covers[i] { (map[i * 4], map[i * 4 + 1], map[i * 4 + 2]) = (Float(field.offsets[i].x), Float(field.offsets[i].y), 1) }
            map[i * 4 + 3] = 1
            mask[i] = hole[i] ? 255 : outside[i] == 1 ? 128 : 0
        }
        let area = CGSize(width: columns, height: rows)
        let offsets = CIImage(bitmapData: map.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: columns * 16, size: area, format: .RGBAf, colorSpace: nil)
        let soft = CIImage(bitmapData: Data(mask), bytesPerRow: columns, size: area, format: .L8, colorSpace: nil)
        let depth = Double(PatchFiller.distances(hole, columns, rows).max() ?? 1) / scale / Double(max(photo.width, photo.height))
        return Removal.Part(area: UnitRect(x: left, y: top, width: right - left, height: bottom - top), offsets: offsets, mask: soft, depth: depth)
    }

    // MARK: Drawing

    /// Covers the painted places.
    /// - Parameter keepsLight: takes over the light around each place, so no edge shows. Off for masks, whose values are amounts.
    public static func apply(_ removal: Removal, to image: CIImage, keepsLight: Bool = true) -> CIImage {
        removal.parts.reduce(image) { covered($0, $1, keepsLight: keepsLight) }
    }

    private static func covered(_ image: CIImage, _ part: Removal.Part, keepsLight: Bool) -> CIImage {
        let e = image.extent, columns = part.offsets.extent.width, rows = part.offsets.extent.height
        let area = CGRect(x: e.minX + part.area.x * e.width, y: e.minY + (1 - part.area.y - part.area.height) * e.height, width: part.area.width * e.width, height: part.area.height * e.height)
        let whole = area.integral.intersection(e), size = CIVector(x: columns, y: rows), place = CIVector(cgRect: area)
        guard let filled = RemovalKernels.filled?.apply(extent: whole, roiCallback: { index, _ in index == 0 ? whole : CGRect(x: 0, y: 0, width: columns, height: rows) },
                                                        arguments: [image.clampedToExtent(), part.offsets.samplingNearest(), place, size]) else { return image }
        let mask = part.mask.clampedToExtent().transformed(by: CGAffineTransform(scaleX: area.width / columns, y: area.height / rows)).transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY)).cropped(to: whole)
        let own = image.cropped(to: whole)
        var fresh = filled
        if keepsLight, let difference = RemovalKernels.difference?.apply(extent: whole, arguments: [own, filled, mask]) {
            // Difference at the border, spread into the covered place: finely near the border, broadly further inside.
            let unit = max(e.width, e.height), pixel = area.width / columns
            func spread(_ radius: Double) -> CIImage { difference.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius]).cropped(to: whole) }
            let reach = max(part.depth * unit, pixel * 2)
            fresh = RemovalKernels.lit?.apply(extent: whole, arguments: [filled, spread(max(pixel * 1.5, reach * 0.12)), spread(max(pixel * 2.5, reach * 0.4)), spread(max(pixel * 4, reach * 1.1))]) ?? filled
        }
        return (RemovalKernels.mixed?.apply(extent: whole, arguments: [own, fresh, mask]) ?? own).composited(over: image).cropped(to: e)
    }
}

private enum RemovalKernels {
    static let filled = all.first { $0.name == "filled" }
    static let difference = all.first { $0.name == "difference" } as? CIColorKernel
    static let lit = all.first { $0.name == "lit" } as? CIColorKernel
    static let mixed = all.first { $0.name == "mixed" } as? CIColorKernel

    private static let all: [CIKernel] = (try? CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        // Copies every pixel from its source. Where neighbors have different sources, both are mixed over the width of one map pixel.
        // a is 1 where a source is known.
        [[stitchable]] float4 filled(coreimage::sampler image, coreimage::sampler offsets, float4 area, float2 size, coreimage::destination dest) {
            float2 unit = area.zw / size, d = dest.coord();
            float2 grid = (d - area.xy) / unit, cell = floor(grid);
            float4 sum = float4(0);
            float weight = 0;
            for (int y = -1; y <= 1; y++) {
                for (int x = -1; x <= 1; x++) {
                    float2 center = cell + float2(x, y) + 0.5;
                    if (center.x < 0 || center.y < 0 || center.x > size.x || center.y > size.y) continue;
                    float4 o = offsets.sample(offsets.transform(center));
                    if (o.z < 0.5) continue;
                    float2 away = grid - center;
                    float w = exp(-dot(away, away) * 3.0);
                    // The map counts from the top, the picture from the bottom.
                    sum += w * image.sample(image.transform(d + float2(o.x, -o.y) * unit));
                    weight += w;
                }
            }
            return weight > 0.0001 ? float4(sum.rgb / weight, 1) : float4(0);
        }
        static float3 encoded(float3 c) { return sign(c) * pow(abs(c), float3(1.0 / 2.2)); }
        static float3 decoded(float3 c) { return sign(c) * pow(abs(c), float3(2.2)); }
        // Only known on the border. The weight is kept as opacity. Next to the photo there is nothing to compare with.
        [[stitchable]] float4 difference(coreimage::sample_t image, coreimage::sample_t filled, coreimage::sample_t mask) {
            float weight = image.a > 0.5 && filled.a > 0.5 && mask.r < 0.4 ? 1.0 : 0.0;
            return float4(clamp(encoded(image.rgb) - encoded(filled.rgb), -0.25, 0.25) * weight, weight);
        }
        [[stitchable]] float4 lit(coreimage::sample_t filled, coreimage::sample_t fine, coreimage::sample_t middle, coreimage::sample_t broad) {
            float3 shift = broad.a > 0.0005 ? broad.rgb / broad.a : float3(0);
            if (middle.a > 0.001) shift = mix(shift, middle.rgb / middle.a, smoothstep(0.0, 0.12, middle.a));
            if (fine.a > 0.001) shift = mix(shift, fine.rgb / fine.a, smoothstep(0.0, 0.25, fine.a));
            return float4(decoded(encoded(filled.rgb) + shift), filled.a);
        }
        [[stitchable]] float4 mixed(coreimage::sample_t image, coreimage::sample_t fresh, coreimage::sample_t mask) {
            return fresh.a > 0.5 ? mix(image, float4(fresh.rgb, image.a), mask.r) : image;
        }
        """)) ?? []
}
