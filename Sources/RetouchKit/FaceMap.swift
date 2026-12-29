import CoreGraphics
import CoreImage
import Foundation
import FramIQCore
import Vision

/// Where skin, eyes and teeth are in a photo. Computed on the preview, used at any size.
public struct FaceMap: Sendable {
    public struct Part: Sendable {
        public var faceID: String
        /// Height of the face relative to the height of the photo.
        public var height: Double
        /// Area the masks cover, 0…1 in the photo, origin top left.
        public var area: UnitRect
        /// Gray masks of the same size, white where the effect applies.
        public var skin: CGImage
        public var eyes: CGImage
        public var teeth: CGImage?
        /// Several masks in one picture: under the eyes, white of the eyes, neck.
        public var zones: CGImage?
        /// Where wrinkles appear: forehead, corners of the eyes, between the brows.
        public var lines: CGImage?
        /// Lenses of glasses, background close to the hair, and below the jaw.
        public var extras: CGImage?
    }
    public var parts: [Part]
    /// Clothes of everyone in the photo, white where they are. Covers the whole photo.
    public var clothes: CGImage?
    public init(parts: [Part], clothes: CGImage? = nil) { self.parts = parts; self.clothes = clothes }

    /// Smaller faces show no pores and no blemishes, so there is nothing to retouch.
    static let minimumFaceHeight = 70.0

    public static func create(for image: CGImage, faces: [Face]) async -> FaceMap {
        let size = CGSize(width: image.width, height: image.height)
        let usable = faces.filter { $0.height * size.height >= minimumFaceHeight }
        guard !usable.isEmpty, let pixels = PixelGrid(image) else { return FaceMap(parts: []) }
        guard let found = try? await DetectFaceLandmarksRequest().perform(on: image) else { return FaceMap(parts: []) }
        let segmentation = GeneratePersonSegmentationRequest()
        segmentation.qualityLevel = .accurate
        let people = (try? await segmentation.perform(on: image)).flatMap { try? $0.cgImage }.flatMap { GrayGrid($0) }

        let parts = usable.compactMap { face -> Part? in
            let match = found.max { face.rect.intersectionOverUnion($0.rect) < face.rect.intersectionOverUnion($1.rect) }
            guard let match, face.rect.intersectionOverUnion(match.rect) > 0.4, let landmarks = match.landmarks else { return nil }
            func points(_ region: FaceObservation.Landmarks2D.Region) -> [CGPoint] { region.pointsInImageCoordinates(size, origin: .upperLeft) }
            return part(face, pixels: pixels, people: people, outlines: Outlines(
                eyes: [points(landmarks.leftEye), points(landmarks.rightEye)], brows: [points(landmarks.leftEyebrow), points(landmarks.rightEyebrow)],
                lips: points(landmarks.outerLips), mouth: points(landmarks.innerLips), jaw: points(landmarks.faceContour)))
        }
        return FaceMap(parts: parts, clothes: people.flatMap { clothes(usable, pixels: pixels, people: $0) })
    }

    /// Whatever belongs to a person and is neither skin nor head.
    static func clothes(_ faces: [Face], pixels: PixelGrid, people: GrayGrid) -> CGImage? {
        let scale = min(1, 1024 / Double(max(pixels.width, pixels.height))), width = max(1, Int(Double(pixels.width) * scale)), height = max(1, Int(Double(pixels.height) * scale))
        let w = Double(pixels.width), h = Double(pixels.height)
        let skins = faces.map { face in
            let r = face.rect
            return (r, SkinTone(pixels.colors(x: (r.x + r.width * 0.2) * w, y: (r.y + r.height * 0.5) * h, width: r.width * 0.6 * w, height: r.height * 0.22 * h)))
        }
        var mask = [Float](repeating: 0, count: width * height)
        for i in mask.indices {
            let x = (Double(i % width) + 0.5) / Double(width), y = (Double(i / width) + 0.5) / Double(height), person = people.value(x: x, y: y)
            guard person > 0.5 else { continue }
            let color = pixels.color(Int(x * w), Int(y * h))
            // Hair and beard lie around the face, hands and arms have the color of the skin.
            let isHead = skins.contains { r, _ in
                let dx = (x - r.midX) / (r.width * 0.85), dy = (y - r.midY + r.height * 0.12) / (r.height * 0.82)
                return dx * dx + dy * dy < 1
            }
            // Only below a face that belongs to it: other people in the background stay as they are.
            let isBelow = skins.contains { r, _ in y > r.midY && abs(x - r.midX) < r.width * 2.6 && y < r.midY + r.height * 7 }
            guard !isHead, isBelow else { continue }
            let skin = skins.compactMap { $0.1?.match(color) }.max() ?? 0
            mask[i] = Float((1 - skin) * smoothstep(0.5, 0.9, person))
        }
        return image(blurred(mask, width, height, radius: 2), width, height)
    }

    struct Outlines { var eyes: [[CGPoint]]; var brows: [[CGPoint]]; var lips: [CGPoint]; var mouth: [CGPoint]; var jaw: [CGPoint] = [] }

    static func part(_ face: Face, pixels: PixelGrid, people: GrayGrid?, outlines: Outlines) -> Part? {
        let w = Double(pixels.width), h = Double(pixels.height), rect = face.rect
        let left = max(0, Int((rect.x - rect.width * 0.7) * w)), right = min(pixels.width, Int((rect.x + rect.width * 1.7) * w))
        let top = max(0, Int((rect.y - rect.height * 0.45) * h)), bottom = min(pixels.height, Int((rect.y + rect.height * 1.5) * h))
        guard right - left > 8, bottom - top > 8 else { return nil }
        let width = right - left, height = bottom - top, faceHeight = rect.height * h

        // The cheeks show the skin color of this person in this light.
        let cheeks = pixels.colors(x: (rect.x + rect.width * 0.2) * w, y: (rect.y + rect.height * 0.5) * h, width: rect.width * 0.6 * w, height: rect.height * 0.22 * h)
        guard let tone = SkinTone(cheeks) else { return nil }

        var skin = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                // An oval around face and neck, so hands and wooden walls stay out.
                let dx = (Double(left + x) / w - rect.midX) / (rect.width * 0.72), dy = (Double(top + y) / h - rect.midY - rect.height * 0.12) / (rect.height * 0.95)
                let inside = 1 - smoothstep(0.8, 1, (dx * dx + dy * dy).squareRoot())
                guard inside > 0 else { continue }
                let person = people?.value(x: Double(left + x) / w, y: Double(top + y) / h) ?? 1
                skin[y * width + x] = Float(inside * person * tone.match(pixels.color(left + x, top + y)))
            }
        }
        skin = blurred(skin, width, height, radius: max(1, Int(faceHeight * 0.012)))

        func drawn(_ shapes: [[CGPoint]], growing: Double, feather: Double) -> [Float]? {
            draw(shapes.map { $0.map { CGPoint(x: $0.x - Double(left), y: $0.y - Double(top)) } }, width, height, growing: growing * faceHeight, feather: feather * faceHeight)
        }
        if let hole = drawn(outlines.eyes + outlines.brows + [outlines.lips], growing: 0.035, feather: 0.012) { for i in skin.indices { skin[i] *= 1 - hole[i] } }
        guard let eyes = drawn(outlines.eyes, growing: 0, feather: 0.006), let skinImage = image(skin, width, height), let eyeImage = image(eyes, width, height) else { return nil }

        var teeth: CGImage?
        if outlines.mouth.count > 2, var inner = drawn([outlines.mouth], growing: 0, feather: 0.004) {
            // Inside an open mouth, teeth are the bright parts with little color. Lips and tongue are red.
            let area = inner.indices.filter { inner[$0] > 0.5 }.map { pixels.color(left + $0 % width, top + $0 / width) }
            let bright = area.map(\.luminance).sorted()
            if Double(area.count) > faceHeight * faceHeight * 0.004, let peak = bright.dropLast(bright.count / 20).last, peak > 0.3 {
                var share = 0.0
                for i in inner.indices where inner[i] > 0 {
                    let color = pixels.color(left + i % width, top + i / width)
                    let redness = (color.r - color.g) / max(color.r, 0.01)
                    let match = smoothstep(0.55, 0.75, color.luminance / peak) * (1 - smoothstep(0.18, 0.3, redness))
                    inner[i] *= Float(match)
                    share += match
                }
                if share > Double(area.count) * 0.15 { teeth = image(blurred(inner, width, height, radius: max(1, Int(faceHeight * 0.004))), width, height) }
            }
        }
        let zones = FaceZones(outlines, faceHeight: faceHeight)
        func masked(_ shapes: [[CGPoint]], feather: Double, by other: [Float]) -> [Float] {
            guard !shapes.isEmpty, let area = drawn(shapes, growing: 0, feather: feather) else { return [Float](repeating: 0, count: width * height) }
            return zip(area, other).map { $0 * $1 }
        }
        let neck = masked(zones.neck, feather: 0.03, by: skin)
        // The white of an eye is bright and without color, unlike iris, lashes and lid.
        var whites = [Float](repeating: 0, count: width * height)
        for eye in outlines.eyes {
            guard let inner = drawn([eye], growing: 0, feather: 0.004) else { continue }
            let places = inner.indices.filter { inner[$0] > 0.5 }, colors = places.map { pixels.color(left + $0 % width, top + $0 / width) }
            guard places.count > 30, case let light = colors.map(\.luminance).sorted(), case let peak = light[light.count * 9 / 10], peak > 0.2 else { continue }
            for i in inner.indices where inner[i] > 0 {
                let c = pixels.color(left + i % width, top + i / width), high = max(c.r, c.g, c.b), colorful = (high - min(c.r, c.g, c.b)) / max(high, 0.01)
                whites[i] = max(whites[i], inner[i] * Float(smoothstep(0.55, 0.8, c.luminance / peak) * (1 - smoothstep(0.35, 0.55, colorful))))
            }
        }
        whites = blurred(whites, width, height, radius: max(1, Int(faceHeight * 0.003)))
        let zoneImage = image(masked(zones.underEyes, feather: 0.03, by: skin), whites, neck, width, height)
        let lineImage = image(masked(zones.forehead, feather: 0.03, by: skin), masked(zones.eyeCorners, feather: 0.03, by: skin), masked(zones.frown, feather: 0.025, by: skin), width, height)
        // Glasses are larger than the eyes, and their lower edge lies further away than the upper one.
        let lenses = outlines.eyes.compactMap { eye -> [CGPoint]? in
            guard let minX = eye.map(\.x).min(), let maxX = eye.map(\.x).max(), let minY = eye.map(\.y).min(), let maxY = eye.map(\.y).max() else { return nil }
            let center = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2 + faceHeight * 0.03)
            return (0..<24).map { let a = Double($0) / 24 * 2 * .pi; return CGPoint(x: center.x + cos(a) * faceHeight * 0.18, y: center.y + sin(a) * faceHeight * 0.14) }
        }
        let lens = drawn(lenses, growing: 0, feather: 0.015) ?? [Float](repeating: 0, count: width * height)
        var hair = [Float](repeating: 0, count: width * height)
        if let people {
            for i in hair.indices {
                let x = Double(left + i % width) / w, y = Double(top + i / width) / h
                let dx = (x - rect.midX) / (rect.width * 1.2), dy = (y - rect.midY + rect.height * 0.05) / (rect.height * 0.98)
                let near = 1 - smoothstep(0.75, 1, (dx * dx + dy * dy).squareRoot()), above = 1 - smoothstep(0.1, 0.4, (y - rect.midY) / rect.height)
                hair[i] = Float(near * above * (1 - smoothstep(0.25, 0.7, people.value(x: x, y: y))))
            }
        }
        let extras = image(lens, blurred(hair, width, height, radius: 1), masked(zones.belowJaw, feather: 0.03, by: skin), width, height)
        return Part(faceID: face.id, height: rect.height, area: UnitRect(x: Double(left) / w, y: Double(top) / h, width: Double(width) / w, height: Double(height) / h),
                    skin: skinImage, eyes: eyeImage, teeth: teeth, zones: zoneImage, lines: lineImage, extras: extras)
    }

    // MARK: Drawing

    private static func draw(_ shapes: [[CGPoint]], _ width: Int, _ height: Int, growing: Double, feather: Double) -> [Float]? {
        var data = [UInt8](repeating: 0, count: width * height)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            // Rows run from the top here, but Core Graphics draws from the bottom.
            context.translateBy(x: 0, y: Double(height)); context.scaleBy(x: 1, y: -1)
            context.setFillColor(gray: 1, alpha: 1); context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineWidth(growing * 2); context.setLineJoin(.round)
            for shape in shapes where shape.count > 2 {
                context.addLines(between: shape); context.closePath()
                context.drawPath(using: growing > 0 ? .fillStroke : .fill)
            }
            return true
        }
        return drawn ? blurred(data.map { Float($0) / 255 }, width, height, radius: max(1, Int(feather))) : nil
    }

    /// Three masks as red, green and blue.
    static func image(_ first: [Float], _ second: [Float], _ third: [Float], _ width: Int, _ height: Int) -> CGImage? {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in 0..<(width * height) {
            bytes[i * 4] = UInt8(min(max(first[i], 0), 1) * 255); bytes[i * 4 + 1] = UInt8(min(max(second[i], 0), 1) * 255); bytes[i * 4 + 2] = UInt8(min(max(third[i], 0), 1) * 255)
        }
        return CGDataProvider(data: Data(bytes) as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    static func image(_ values: [Float], _ width: Int, _ height: Int) -> CGImage? {
        let bytes = Data(values.map { UInt8(min(max($0, 0), 1) * 255) })
        return CGDataProvider(data: bytes as CFData).flatMap {
            CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}

private extension FaceObservation {
    var rect: UnitRect {
        let box = boundingBox.cgRect
        return UnitRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
    }
}

/// Color of the skin, independent of brightness, so light and shadow on a face both match.
struct SkinTone {
    private let center: SIMD2<Double>
    private let spread: SIMD2<Double>
    private let brightness: Double

    init?(_ colors: [PixelGrid.Color]) {
        guard colors.count > 20 else { return nil }
        func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
        let hues = colors.map(Self.chroma)
        let middle = SIMD2(median(hues.map(\.x)), median(hues.map(\.y)))
        center = middle
        spread = SIMD2(max(median(hues.map { abs($0.x - middle.x) }) * 3, 0.06), max(median(hues.map { abs($0.y - middle.y) }) * 3, 0.06))
        brightness = median(colors.map(\.luminance))
        guard brightness > 0.05 else { return nil }
    }

    private static func chroma(_ c: PixelGrid.Color) -> SIMD2<Double> {
        let y = max(c.luminance, 0.02)
        return SIMD2((c.r - y) / y, (c.b - y) / y)
    }

    func match(_ color: PixelGrid.Color) -> Double {
        let off = (Self.chroma(color) - center) / spread, ratio = color.luminance / brightness
        return (1 - smoothstep(1, 1.8, (off * off).sum().squareRoot())) * smoothstep(0.35, 0.55, ratio) * (1 - smoothstep(1.7, 2.2, ratio))
    }
}

func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}

/// Two box blurs, close enough to a soft edge.
func blurred(_ values: [Float], _ width: Int, _ height: Int, radius: Int) -> [Float] {
    guard radius > 0 else { return values }
    var result = values
    for _ in 0..<2 {
        result = boxBlurred(result, count: height, length: width, step: 1, stride: width, radius: radius)
        result = boxBlurred(result, count: width, length: height, step: width, stride: 1, radius: radius)
    }
    return result
}

private func boxBlurred(_ values: [Float], count: Int, length: Int, step: Int, stride: Int, radius: Int) -> [Float] {
    var output = values
    values.withUnsafeBufferPointer { input in
        output.withUnsafeMutableBufferPointer { output in
            for line in 0..<count {
                let start = line * stride
                func at(_ i: Int) -> Float { input[start + min(max(i, 0), length - 1) * step] }
                var sum: Float = 0
                for i in -radius...radius { sum += at(i) }
                for i in 0..<length {
                    output[start + i * step] = sum / Float(2 * radius + 1)
                    sum += at(i + radius + 1) - at(i - radius)
                }
            }
        }
    }
    return output
}

/// Pixels of an image as sRGB values, 0…1.
public struct PixelGrid: Sendable {
    struct Color { var r, g, b: Double; var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b } }
    let width: Int, height: Int
    private let data: [UInt8]

    public init?(_ image: CGImage) {
        (width, height) = (image.width, image.height)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { [width, height] buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.data = data
    }

    func color(_ x: Int, _ y: Int) -> Color {
        let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return Color(r: Double(data[i]) / 255, g: Double(data[i + 1]) / 255, b: Double(data[i + 2]) / 255)
    }

    func colors(x: Double, y: Double, width: Double, height: Double) -> [Color] {
        let step = max(1, Int(max(width, height) / 60))
        return stride(from: Int(y), to: Int(y + height), by: step).flatMap { row in stride(from: Int(x), to: Int(x + width), by: step).map { color($0, row) } }
    }
}

struct GrayGrid {
    private let width: Int, height: Int
    private let data: [UInt8]
    init?(_ image: CGImage) {
        (width, height) = (image.width, image.height)
        var data = [UInt8](repeating: 0, count: width * height)
        let drawn = data.withUnsafeMutableBytes { [width, height] buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.data = data
    }
    func value(x: Double, y: Double) -> Double {
        Double(data[min(max(Int(y * Double(height)), 0), height - 1) * width + min(max(Int(x * Double(width)), 0), width - 1)]) / 255
    }
}
