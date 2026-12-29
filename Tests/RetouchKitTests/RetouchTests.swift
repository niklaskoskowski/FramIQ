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

    /// Dark ground with a bright line, and a red disc on top of both.
    private func street(_ size: Int, disc: Bool = true) -> CGImage {
        let unit = Double(size) / 120
        return skin(size) { x, y in
            if disc, isInDisc(x, y, Int(60 * unit), Int(60 * unit), Int(9 * unit)) { return SIMD3(0.9, 0.1, 0.1) }
            let grain = 0.03 * Double((x * 7 + y * 13) % 5) / 5, light = 0.1 * Double(x) / Double(size)
            return abs(Double(y) - 60 * unit) < 3 * unit ? SIMD3(0.85, 0.85, 0.85) : SIMD3(0.25, 0.27, 0.3) + grain + light
        }
    }
    private func mark(_ size: Int, _ radius: Int) -> CGImage {
        FaceMap.image((0..<size * size).map { isInDisc($0 % size, $0 / size, size / 2, size / 2, radius) ? 1 : 0 }, size, size)!
    }

    @Test func removedObjectsAreCoveredWithTheirSurroundings() throws {
        let picture = street(120), clean = PixelGrid(street(120, disc: false))!
        let removal = try #require(ObjectRemover.find(in: picture, painted: mark(120, 11)))
        #expect(removal.parts.count == 1 && removal.failures == 0)
        let after = pixels(ObjectRemover.apply(removal, to: CIImage(cgImage: picture)))
        for y in 49...71 { for x in 49...71 { let c = after.color(x, y); #expect(c.r - c.g < 0.15, "red at \(x), \(y)") } }
        // The line continues, the ground stays dark, and the light fits.
        #expect(after.color(60, 60).g > 0.7 && after.color(60, 52).g < 0.45 && after.color(60, 68).g < 0.45)
        #expect(abs(after.color(60, 52).g - clean.color(60, 52).g) < 0.06)
        // Nothing else changes.
        for (x, y) in [(10, 10), (60, 40), (90, 60), (40, 80)] { #expect(abs(after.color(x, y).g - PixelGrid(picture)!.color(x, y).g) < 0.012) }

        // The same places are used in the large photo, so the export looks like the preview.
        let large = pixels(ObjectRemover.apply(removal, to: CIImage(cgImage: street(480))))
        #expect(large.color(240, 240).g > 0.7 && large.color(240, 208).g < 0.45 && large.color(230, 250).r < 0.9 && large.color(250, 225).r < 0.5)
        // And they are the same every time.
        let again = try #require(ObjectRemover.find(in: picture, painted: mark(120, 11))), second = pixels(ObjectRemover.apply(again, to: CIImage(cgImage: picture)))
        for i in 50..<70 { #expect(second.color(i, i).g == after.color(i, i).g) }
    }

    @Test func placesAtTheEdgeOfThePhotoStayBright() throws {
        // A dark pole that ends at the top of the photo.
        let picture = skin(120) { x, y in abs(x - 60) < 3 && y < 40 ? SIMD3(0.2, 0.2, 0.2) : SIMD3(0.95, 0.95, 0.95) }
        let painted = FaceMap.image((0..<120 * 120).map { abs($0 % 120 - 60) < 5 && $0 / 120 < 43 ? 1 : 0 }, 120, 120)!
        let after = pixels(ObjectRemover.apply(try #require(ObjectRemover.find(in: picture, painted: painted)), to: CIImage(cgImage: picture)))
        for y in 0..<50 { #expect(after.color(60, y).g > 0.93, "\(y)") }
    }

    @Test func storedFillsLookTheSame() throws {
        let picture = street(120)
        // Somebody who knows that the street looks the same everywhere from left to right.
        let removal = try #require(ObjectRemover.find(in: picture, painted: mark(120, 11)) { part, _ in part.cropping(to: CGRect(x: 0, y: 0, width: 1, height: part.height)) })
        let read = try #require(Removal(data: try removal.data()))
        let first = pixels(ObjectRemover.apply(removal, to: CIImage(cgImage: picture))), second = pixels(ObjectRemover.apply(read, to: CIImage(cgImage: picture)))
        for i in 45..<75 { #expect(first.color(i, i).g == second.color(i, i).g && first.color(i, 60).r == second.color(i, 60).r) }
        #expect(first.color(60, 60).g > 0.7 && first.color(60, 52).r < 0.5)
        #expect(Removal(data: Data("x".utf8)) == nil)
    }

    private func extras(_ size: Int, _ value: @escaping (Int, Int) -> SIMD3<Float>) -> FaceMap {
        var map = map(size)
        let all = (0..<size * size).map { value($0 % size, $0 / size) }
        map.parts[0].extras = FaceMap.image(all.map(\.x), all.map(\.y), all.map(\.z), size, size)
        return map
    }

    @Test func glareLosesItsVeilAndSkinStays() {
        // A dark pupil behind a bright veil.
        let picture = skin(200) { x, y in
            let c = isInDisc(x, y, 60, 100, 6) ? SIMD3(0.15, 0.12, 0.1) : SIMD3(0.8, 0.6, 0.5)
            return isInDisc(x, y, 60, 100, 30) ? c * 0.6 + 0.4 : c
        }
        var a = Adjustments(); a.retouch.glassesGlare = 100
        let before = PixelGrid(picture)!, after = pixels(Retoucher.apply(to: CIImage(cgImage: picture), a, map: extras(200) { x, _ in SIMD3(x < 120 ? 1 : 0, 0, 0) }))
        #expect(after.color(60, 100).luminance < before.color(60, 100).luminance - 0.15)
        #expect(after.color(60, 80).b < before.color(60, 80).b - 0.1)
        for x in [8, 110, 170] { #expect(abs(after.color(x, 100).g - before.color(x, 100).g) < 0.03) }
    }

    @Test func singleHairsDisappearButEdgesStay() {
        // A hair on calm background, and the edge of a dark wall.
        let picture = skin(200) { x, _ in x > 140 ? SIMD3(0.1, 0.1, 0.1) : x == 60 ? SIMD3(0.35, 0.25, 0.15) : SIMD3(0.7, 0.75, 0.8) }
        var a = Adjustments(); a.retouch.flyawayHair = 100
        let after = pixels(Retoucher.apply(to: CIImage(cgImage: picture), a, map: extras(200) { _, _ in SIMD3(0, 1, 0) })), before = PixelGrid(picture)!
        #expect(after.color(60, 100).g > 0.62)
        for x in [30, 100, 136, 139, 142, 146, 180] { #expect(abs(after.color(x, 100).g - before.color(x, 100).g) < 0.06, "\(x)") }
    }

    @Test func creasesSoftenAndPrintsStay() {
        let picture = skin(200) { x, y in
            if x > 90, x < 110, y > 90, y < 110 { return SIMD3(0.95, 0.95, 0.95) }
            let crease = 0.05 * sin(Double(x) / 5)
            return SIMD3(0.6, 0.12, 0.12) + crease
        }
        var a = Adjustments(); a.retouch.clothes = 100
        var map = map(200); map.clothes = FaceMap.image((0..<40000).map { $0 / 200 > 40 ? 1 : 0 }, 200, 200)
        let before = PixelGrid(picture)!, after = pixels(Retoucher.apply(to: CIImage(cgImage: picture), a, map: map))
        func range(_ grid: PixelGrid, _ y: Int) -> Double { let v = (20..<80).map { grid.color($0, y).luminance }; return v.max()! - v.min()! }
        #expect(range(after, 150) < range(before, 150) * 0.6 && abs(range(after, 15) - range(before, 15)) < 0.01)
        #expect(after.color(100, 100).g > 0.9)
        // No glow next to the print.
        #expect(abs(after.color(114, 100).luminance - after.color(160, 100).luminance) < 0.08)
    }

    @Test func lintIsFoundAndButtonsAreNot() throws {
        let picture = skin(400) { x, y in
            for (cx, cy) in [(100, 200), (250, 320)] where isInDisc(x, y, cx, cy, 1) { return SIMD3(0.9, 0.9, 0.9) }
            if isInDisc(x, y, 300, 150, 12) { return SIMD3(0.9, 0.9, 0.9) }
            return SIMD3(0.12, 0.12, 0.2)
        }
        var map = map(400); map.clothes = FaceMap.image([Float](repeating: 1, count: 160_000), 400, 400)
        let found = SpotFinder.lint(in: PixelGrid(picture)!, map: map)
        #expect(found.count == 2 && found.allSatisfy { spot in [(0.25, 0.5), (0.625, 0.8)].contains { hypot(spot.x - $0.0, spot.y - $0.1) < 0.01 } })
        map.clothes = nil
        #expect(SpotFinder.lint(in: PixelGrid(picture)!, map: map).isEmpty)
    }

    @Test func removingEverythingIsReported() throws {
        let nothing = try #require(ObjectRemover.find(in: street(60), painted: mark(60, 0).cropping(to: CGRect(x: 0, y: 0, width: 20, height: 20))!))
        #expect(nothing.isEmpty && nothing.failures == 0)
        let all = try #require(ObjectRemover.find(in: street(60), painted: mark(60, 50)))
        #expect(all.isEmpty && all.failures == 1)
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

    /// One face with only skin, whose zones are the given parts of the picture.
    private func zoned(_ size: Int, zones: (Int, Int) -> SIMD3<Float> = { _, _ in .zero }, lines: (Int, Int) -> SIMD3<Float> = { _, _ in .zero }) -> FaceMap {
        func image(_ value: (Int, Int) -> SIMD3<Float>) -> CGImage {
            let all = (0..<size * size).map { value($0 % size, $0 / size) }
            return FaceMap.image(all.map(\.x), all.map(\.y), all.map(\.z), size, size)!
        }
        var map = map(size)
        map.parts[0].zones = image(zones); map.parts[0].lines = image(lines)
        return map
    }
    private func retouched(_ picture: CGImage, _ map: FaceMap, _ body: (inout Retouch) -> Void) -> PixelGrid {
        var a = Adjustments(); body(&a.retouch)
        return pixels(Retoucher.apply(to: CIImage(cgImage: picture), a, map: map))
    }

    @Test func removesShineAndRednessWithoutChangingOtherSkin() {
        let picture = skin(400) { x, y in
            if isInDisc(x, y, 120, 200, 25) { return SIMD3(0.98, 0.94, 0.92) }
            if isInDisc(x, y, 280, 200, 25) { return SIMD3(0.8, 0.45, 0.42) }
            return nil
        }
        let map = zoned(400), before = PixelGrid(picture)!
        let matte = retouched(picture, map) { $0.shine = 100 }, calm = retouched(picture, map) { $0.redness = 100 }
        #expect(matte.color(120, 200).luminance < before.color(120, 200).luminance - 0.08)
        // The color of skin comes back instead of gray.
        #expect(matte.color(120, 200).r - matte.color(120, 200).b > before.color(120, 200).r - before.color(120, 200).b + 0.05)
        #expect(calm.color(280, 200).r - calm.color(280, 200).g < (before.color(280, 200).r - before.color(280, 200).g) * 0.75)
        #expect(abs(matte.color(200, 40).g - before.color(200, 40).g) < 0.02 && abs(calm.color(200, 40).g - before.color(200, 40).g) < 0.02)
    }

    @Test func softensLinesOnlyInTheirZone() {
        // The same line on the forehead and on the cheek, and a dark mole on the forehead.
        let picture = skin(400) { x, y in
            if isInDisc(x, y, 330, 60, 4) { return SIMD3(0.3, 0.18, 0.14) }
            return (abs(y - 60) < 2 || abs(y - 300) < 2) && x < 300 ? SIMD3(0.68, 0.48, 0.39) : nil
        }
        let before = PixelGrid(picture)!, after = retouched(picture, zoned(400, lines: { _, y in y < 200 ? SIMD3(1, 0, 0) : .zero })) { $0.foreheadLines = 100 }
        func depth(_ grid: PixelGrid, _ y: Int) -> Double { grid.color(150, y + 12).g - grid.color(150, y).g }
        #expect(depth(after, 60) < depth(before, 60) * 0.7)
        #expect(abs(depth(after, 300) - depth(before, 300)) < 0.01)
        #expect(after.color(330, 60).g < 0.3)
    }

    @Test func brightensUnderTheEyesAndWhitensThem() {
        let picture = skin(400) { x, y in
            if isInDisc(x, y, 200, 120, 14) { return SIMD3(0.8, 0.7, 0.55) }
            return isInDisc(x, y, 200, 170, 20) ? SIMD3(0.62, 0.44, 0.42) : nil
        }
        let map = zoned(400, zones: { x, y in isInDisc(x, y, 200, 120, 14) ? SIMD3(0, 1, 0) : isInDisc(x, y, 200, 170, 24) ? SIMD3(1, 0, 0) : .zero })
        let before = PixelGrid(picture)!, after = retouched(picture, map) { $0.darkCircles = 100; $0.eyeWhites = 100 }
        #expect(after.color(200, 170).luminance > before.color(200, 170).luminance + 0.04)
        // It never gets brighter than the skin around it.
        #expect(after.color(200, 170).luminance < before.color(200, 300).luminance + 0.01)
        #expect(after.color(200, 120).r - after.color(200, 120).b < (before.color(200, 120).r - before.color(200, 120).b) * 0.6)
    }

    @Test func bringsTheNeckCloserToTheFace() {
        let picture = skin(400) { _, y in y > 260 ? SIMD3(0.7, 0.58, 0.52) : nil }
        let map = zoned(400, zones: { _, y in y > 260 ? SIMD3(0, 0, 1) : .zero })
        let before = PixelGrid(picture)!, after = retouched(picture, map) { $0.neckTone = 100 }
        #expect(abs(after.color(200, 350).r - 0.8) < abs(before.color(200, 350).r - 0.8) * 0.6)
        #expect(abs(after.color(200, 100).r - 0.8) < 0.01)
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
