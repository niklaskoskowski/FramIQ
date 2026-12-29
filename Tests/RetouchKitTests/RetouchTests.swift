import CoreGraphics
import CoreImage
import FramIQCore
import Testing
@testable import RetouchKit

/// Skin colored picture; `paint` changes single pixels (x, y from the top left).
private func skin(_ size: Int = 200, _ paint: (Int, Int) -> SIMD3<Double>? = { _, _ in nil }) -> CGImage {
    var data = [UInt8]()
    for y in 0..<size { for x in 0..<size { let c = paint(x, y) ?? SIMD3(0.8, 0.6, 0.5); data += [UInt8(c.x * 255), UInt8(c.y * 255), UInt8(c.z * 255), 255] } }
    return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(data) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}
private func pixels(_ image: CIImage) -> PixelGrid {
    let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .workingFormat: CIFormat.RGBAh])
    return PixelGrid(context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)!
}
private func isInDisc(_ x: Int, _ y: Int, _ cx: Int, _ cy: Int, _ r: Int) -> Bool { (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r }

struct RetouchTests {
    /// The whole picture is one face.
    private func map(_ size: Int) -> FaceMap {
        let white = FaceMap.image([Float](repeating: 1, count: size * size), size, size)!, black = FaceMap.image([Float](repeating: 0, count: size * size), size, size)!
        return FaceMap(parts: [.init(faceID: "a", height: 1, area: .full, skin: white, eyes: black)])
    }

    @Test func neutralSettingsReturnTheSamePicture() {
        let image = CIImage(cgImage: skin())
        #expect(Retoucher.apply(to: image, .neutral, map: map(200)) === image)
    }

    @Test func smoothingEvensPatchesButKeepsPoresAndMoles() {
        // Soft blotches, fine pores and one dark mole.
        let picture = skin(400) { x, y in
            if isInDisc(x, y, 300, 100, 9) { return SIMD3(0.35, 0.22, 0.17) }
            let patch = 0.04 * sin(Double(x) / 9) * sin(Double(y) / 9), pore = (x + y) % 2 == 0 ? 0.02 : -0.02
            return SIMD3(0.8, 0.6, 0.5) + patch + pore
        }
        var a = Adjustments(); a.skinSmoothing = 100
        let before = PixelGrid(picture)!, after = pixels(Retoucher.apply(to: CIImage(cgImage: picture), a, map: map(400)))
        /// Average brightness of a small square, without pores.
        func patch(_ grid: PixelGrid, _ x: Int, _ y: Int) -> Double { (0..<6).flatMap { i in (0..<6).map { grid.color(x + i, y + $0).g } }.reduce(0, +) / 36 }
        func range(_ grid: PixelGrid) -> Double { let v = stride(from: 60, to: 200, by: 4).flatMap { y in stride(from: 60, to: 200, by: 4).map { patch(grid, $0, y) } }; return v.max()! - v.min()! }
        #expect(range(after) < range(before) * 0.5)
        #expect(abs(after.color(150, 150).g - after.color(151, 150).g) > 0.025)
        #expect(abs(after.color(300, 100).g - before.color(300, 100).g) < 0.03)
        #expect(abs(patch(after, 150, 150) - patch(before, 150, 150)) < 0.03)
        // Half the strength for this person changes less, zero nothing.
        let none = pixels(Retoucher.apply(to: CIImage(cgImage: picture), a, map: map(400), strengths: ["a": 0]))
        #expect(abs(range(none) - range(before)) < 0.004)
    }

    @Test func healsASpotWithoutLeavingAnEdge() throws {
        // Light falls off to the right, so a plain copy would be visible.
        func light(_ x: Int) -> SIMD3<Double> { SIMD3(0.8, 0.6, 0.5) * (1 - Double(x) / 800) }
        let picture = skin(400) { x, y in isInDisc(x, y, 200, 200, 6) ? SIMD3(0.7, 0.3, 0.3) : light(x) }
        let grid = try #require(PixelGrid(picture)), spot = try #require(SpotFinder.spot(x: 0.5, y: 0.5, radius: 8 / 400, in: grid))
        var a = Adjustments(); a.spots = [spot]
        let after = pixels(Retoucher.apply(to: CIImage(cgImage: picture), a, map: nil))
        for x in stride(from: 185, through: 215, by: 3) { #expect(abs(after.color(x, 200).g - light(x).y) < 0.02) }
        #expect(abs(after.color(50, 50).g - light(50).y) < 0.01)
        #expect(SpotFinder.spot(x: 1.4, y: 0.5, radius: 0.02, in: grid) == nil)
    }

    @Test func suggestsBlemishesButNoMoles() throws {
        let picture = skin(400) { x, y in
            if isInDisc(x, y, 120, 200, 5) { return SIMD3(0.78, 0.5, 0.43) }
            if isInDisc(x, y, 280, 200, 5) { return SIMD3(0.35, 0.22, 0.17) }
            return nil
        }
        let found = SpotFinder.suggest(in: try #require(PixelGrid(picture)), map: map(400))
        #expect(found.count == 1)
        #expect(abs((found.first?.x ?? 0) - 0.3) < 0.01)
    }

    @Test func skinToneIgnoresBrightnessButNotColor() throws {
        let tone = try #require(SkinTone([PixelGrid.Color](repeating: .init(r: 0.8, g: 0.6, b: 0.5), count: 50)))
        #expect(tone.match(.init(r: 0.6, g: 0.45, b: 0.375)) > 0.95)
        #expect(tone.match(.init(r: 0.3, g: 0.6, b: 0.3)) == 0)
        #expect(tone.match(.init(r: 0.1, g: 0.08, b: 0.07)) == 0)
    }
}
