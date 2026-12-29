import CoreGraphics
import CoreImage
import Foundation
import FramIQCore

/// Something that disappears from a photo: where the pixels that cover it come from, for every painted place.
public struct Removal: Sendable {
    /// Can be stored, so a photo looks the same later and on the way to the export.
    struct Part: Sendable, Codable {
        /// Part of the photo that was searched, 0…1.
        var area: UnitRect
        var width: Int, height: Int
        /// x and y of the source in pixels of this map, two numbers each.
        var offsets: [Int16]
        /// Whether the map is valid there.
        var covers: [Bool]
        /// 255 where the photo is covered, with a soft border.
        var mask: Data
        /// Broad color difference between the copied parts and how the place should look: red, green and blue in steps of 1/250.
        var tone: [Int8]?
        /// How deep the covered place is, as a share of the long edge of the photo.
        var depth: Double
    }
    var parts: [Part] { didSet { pictures = parts.map(Pictures.init) } }
    /// Places without enough surroundings to copy from.
    public var failures = 0
    public var isEmpty: Bool { parts.isEmpty }
    fileprivate var pictures: [Pictures]
    init(parts: [Part], failures: Int = 0) { (self.parts, self.failures, pictures) = (parts, failures, parts.map(Pictures.init)) }

    fileprivate struct Pictures: Sendable {
        let offsets: CIImage, mask: CIImage, tone: CIImage?
        init(_ part: Part) {
            let size = CGSize(width: part.width, height: part.height), count = part.width * part.height
            func image(_ values: (Int) -> SIMD3<Float>) -> CIImage {
                var data = [Float](repeating: 1, count: count * 4)
                for i in 0..<count { let v = values(i); (data[i * 4], data[i * 4 + 1], data[i * 4 + 2]) = (v.x, v.y, v.z) }
                return CIImage(bitmapData: data.withUnsafeBufferPointer { Data(buffer: $0) }, bytesPerRow: part.width * 16, size: size, format: .RGBAf, colorSpace: nil)
            }
            offsets = image { part.covers[$0] ? SIMD3(Float(part.offsets[$0 * 2]), Float(part.offsets[$0 * 2 + 1]), 1) : .zero }
            mask = CIImage(bitmapData: part.mask, bytesPerRow: part.width, size: size, format: .L8, colorSpace: nil)
            tone = part.tone.map { tone in image { SIMD3(Float(tone[$0 * 3]), Float(tone[$0 * 3 + 1]), Float(tone[$0 * 3 + 2])) / 250 } }
        }
    }

    // MARK: Storing

    private struct Stored: Codable { var version = 1; var parts: [Part]; var failures: Int }

    public func data() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try (encoder.encode(Stored(parts: parts, failures: failures)) as NSData).compressed(using: .lzfse) as Data
    }

    /// `nil` if it is damaged or from another version.
    public init?(data: Data) {
        guard let plain = try? (data as NSData).decompressed(using: .lzfse) as Data, let stored = try? PropertyListDecoder().decode(Stored.self, from: plain), stored.version == 1 else { return nil }
        for part in stored.parts {
            let count = part.width.multipliedReportingOverflow(by: part.height)
            guard part.width > 0, part.height > 0, !count.overflow, part.covers.count == count.partialValue, part.offsets.count == part.covers.count * 2,
                  part.mask.count == part.covers.count, part.tone.map({ $0.count == part.covers.count * 3 }) ?? true else { return nil }
        }
        self.init(parts: stored.parts, failures: stored.failures)
    }
}

public enum ObjectRemover {
    /// Longest edge of the part that is searched for one place.
    private static let limit = 760.0

    /// `nil` if the pictures cannot be read.
    /// - Parameters:
    ///   - photo: the preview, so the result is the same at every size.
    ///   - painted: bright where something has to go, any size.
    ///   - imagine: draws how the part of the photo should look without what is painted. Gets the part and a mask of the same size, white in the hole.
    public static func find(in photo: CGImage, painted: CGImage, imagine: ((_ part: CGImage, _ hole: CGImage) -> CGImage?)? = nil) -> Removal? {
        guard let pixels = PixelGrid(photo), let marks = GrayGrid(painted) else { return nil }
        let width = painted.width, height = painted.height, long = Double(max(width, height))
        let marked = (0..<width * height).map { marks.value(x: (Double($0 % width) + 0.5) / Double(width), y: (Double($0 / width) + 0.5) / Double(height)) > 0.1 }
        guard marked.contains(true) else { return Removal(parts: []) }
        let places = areas(marked, width, height, gap: Int(long * 0.008))
        let results = Results(count: places.count)
        nonisolated(unsafe) let imagine = imagine
        DispatchQueue.concurrentPerform(iterations: places.count) { index in results.set(part(places[index], marked, width, height, pixels, imagine), at: index) }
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

    private static func part(_ box: Box, _ marked: [Bool], _ width: Int, _ height: Int, _ photo: PixelGrid, _ imagine: ((CGImage, CGImage) -> CGImage?)?) -> Removal.Part? {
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
        var guide: [PatchFiller.Pixel]?
        if let imagine, let part = image(colors, columns, rows), let mask = FaceMap.image(hole.map { $0 ? 1 : 0 }, columns, rows), let grid = imagine(part, mask).flatMap(PixelGrid.init) {
            guide = (0..<columns * rows).map { i in
                let c = grid.color(Int((Double(i % columns) + 0.5) / Double(columns) * Double(grid.width)), Int((Double(i / columns) + 0.5) / Double(rows) * Double(grid.height)))
                return PatchFiller.Pixel(Float(c.r), Float(c.g), Float(c.b), 0)
            }
        }
        guard let field = PatchFiller.fill(colors, width: columns, height: rows, hole: hole, blocked: hole, guide: guide) else { return nil }
        let outside = PatchFiller.distances(hole.map { !$0 }, columns, rows)
        let depth = Double(PatchFiller.distances(hole, columns, rows).max() ?? 1) / scale / Double(max(photo.width, photo.height))
        return Removal.Part(area: UnitRect(x: left, y: top, width: right - left, height: bottom - top), width: columns, height: rows,
                            offsets: field.offsets.flatMap { [Int16($0.x), Int16($0.y)] }, covers: field.covers, mask: Data(hole.indices.map { hole[$0] ? 255 : outside[$0] == 1 ? 128 : 0 }),
                            tone: guide.map { tone(field, colors, hole: hole, guide: $0) }, depth: depth)
    }

    /// Parts of a photo rarely have exactly the right color. Only the broad difference counts, their detail stays.
    private static func tone(_ field: PatchFiller.Field, _ colors: [PatchFiller.Pixel], hole: [Bool], guide: [PatchFiller.Pixel]) -> [Int8] {
        let width = field.width, height = field.height
        // The fourth number counts the pixels that are known.
        var sums = field.covers.indices.map { i -> PatchFiller.Pixel in
            guard field.covers[i] else { return .zero }
            var difference = (hole[i] ? guide[i] : colors[i]) - colors[i + Int(field.offsets[i].y) * width + Int(field.offsets[i].x)]
            difference.w = 1
            return difference
        }
        for _ in 0..<2 {
            for (step, line, lines) in [(1, width, height), (width, height, width)] {
                for n in 0..<lines {
                    let start = step == 1 ? n * width : n
                    let row = (0..<line).map { sums[start + $0 * step] }
                    var sum = PatchFiller.Pixel.zero
                    for i in 0..<min(4, line) { sum += row[i] }
                    for i in 0..<line {
                        if i + 4 < line { sum += row[i + 4] }
                        if i - 5 >= 0 { sum -= row[i - 5] }
                        sums[start + i * step] = sum
                    }
                }
            }
        }
        return sums.indices.flatMap { i -> [Int8] in
            guard field.covers[i], sums[i].w > 0 else { return [0, 0, 0] }
            let mean = sums[i] / sums[i].w
            return [mean.x, mean.y, mean.z].map { Int8(min(max($0 * 250, -127), 127).rounded()) }
        }
    }

    private static func image(_ colors: [PatchFiller.Pixel], _ width: Int, _ height: Int) -> CGImage? {
        let bytes = colors.flatMap { c in [c.x, c.y, c.z].map { UInt8(min(max($0, 0), 1) * 255 + 0.5) } + [255] }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: Drawing

    /// Covers the painted places.
    /// - Parameter keepsLight: takes over the light around each place, so no edge shows. Off for masks, whose values are amounts.
    public static func apply(_ removal: Removal, to image: CIImage, keepsLight: Bool = true) -> CIImage {
        zip(removal.parts, removal.pictures).reduce(image) { covered($0, $1.0, $1.1, keepsLight: keepsLight) }
    }

    private static func covered(_ image: CIImage, _ part: Removal.Part, _ pictures: Removal.Pictures, keepsLight: Bool) -> CIImage {
        let e = image.extent, columns = Double(part.width), rows = Double(part.height)
        let area = CGRect(x: e.minX + part.area.x * e.width, y: e.minY + (1 - part.area.y - part.area.height) * e.height, width: part.area.width * e.width, height: part.area.height * e.height)
        let whole = area.integral.intersection(e), size = CIVector(x: columns, y: rows), place = CIVector(cgRect: area)
        guard var filled = RemovalKernels.filled?.apply(extent: whole, roiCallback: { index, _ in index == 0 ? whole : CGRect(x: 0, y: 0, width: columns, height: rows) },
                                                        arguments: [image.clampedToExtent(), pictures.offsets.samplingNearest(), place, size]) else { return image }
        func fitted(_ map: CIImage) -> CIImage {
            map.clampedToExtent().transformed(by: CGAffineTransform(scaleX: area.width / columns, y: area.height / rows)).transformed(by: CGAffineTransform(translationX: area.minX, y: area.minY)).cropped(to: whole)
        }
        let mask = fitted(pictures.mask)
        if keepsLight, let tone = pictures.tone { filled = RemovalKernels.toned?.apply(extent: whole, arguments: [filled, fitted(tone)]) ?? filled }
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
    static let toned = all.first { $0.name == "toned" } as? CIColorKernel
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
        [[stitchable]] float4 toned(coreimage::sample_t filled, coreimage::sample_t tone) {
            return filled.a > 0.5 ? float4(decoded(encoded(filled.rgb) + tone.rgb), 1) : filled;
        }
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
