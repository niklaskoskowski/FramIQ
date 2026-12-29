import CoreImage
import DemoKit
import FramIQCore
import simd
import Testing
@testable import DevelopKit

private func solid(_ r: Double, _ g: Double, _ b: Double, width: Int = 60, height: Int = 40) -> CIImage {
    CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
        .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
}
/// Center pixel in encoded sRGB, 0…1.
private func color(_ image: CIImage) -> RGB {
    var pixel = [Float](repeating: 0, count: 4)
    let center = CGRect(x: image.extent.midX.rounded(.down), y: image.extent.midY.rounded(.down), width: 1, height: 1)
    Renderer.context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: center, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    return RGB(Double(pixel[0]), Double(pixel[1]), Double(pixel[2]))
}
private func isClose(_ a: RGB, _ b: RGB, _ tolerance: Double = 0.012) -> Bool { simd_reduce_max(abs(a - b)) < tolerance }

struct ColorTests {
    @Test func neutralSettingsChangeNothing() {
        #expect(ColorTransform(.neutral).isIdentity)
        #expect(isClose(color(Renderer.render(solid(0.2, 0.5, 0.8), .neutral)), RGB(0.2, 0.5, 0.8), 0.003))
    }

    @Test func oneStopDoublesLight() {
        var a = Adjustments(); a.exposure = 1
        let expected = ColorMath.encode(ColorMath.decode(RGB(0.2, 0.3, 0.4)) * 2)
        #expect(isClose(color(Renderer.render(solid(0.2, 0.3, 0.4), a)), expected))
    }

    @Test func whiteBalanceKeepsBrightness() {
        var a = Adjustments(); a.temperature = 80; a.tint = -30
        let gain = LinearGain(a)
        #expect(abs(0.2126 * gain.red + 0.7152 * gain.green + 0.0722 * gain.blue - 1) < 1e-9)
        #expect(gain.red > gain.blue)
    }

    @Test func extremeSlidersNeverReverseBrightness() {
        for (highlights, shadows, contrast) in [(-100.0, 100.0, 0.0), (100, -100, 100), (-100, -100, -100), (100, 100, 100)] {
            var a = Adjustments(); a.highlights = highlights; a.shadows = shadows; a.contrast = contrast
            let transform = ColorTransform(a)
            let ramp = (0...200).map { transform(RGB(repeating: Double($0) / 200)).x }
            #expect(zip(ramp.dropFirst(), ramp).allSatisfy { $0 >= $1 - 1e-9 })
        }
    }

    @Test func curveHitsItsPointsWithoutOvershoot() {
        let curve = MonotoneCurve(values: [0, 0.1, 0.5, 0.95, 1])
        #expect(abs(curve(0.25) - 0.1) < 1e-9 && abs(curve(0.75) - 0.95) < 1e-9)
        #expect(stride(from: 0, through: 1, by: 0.01).allSatisfy { (0...1).contains(curve($0)) })
    }

    @Test func colorBandLeavesOtherColorsAlone() {
        var a = Adjustments(); a.bands[HueBand.blue.rawValue].saturation = -100
        let transform = ColorTransform(a)
        let red = RGB(0.8, 0.2, 0.2)
        #expect(isClose(transform(red), red, 1e-6))
        let blue = transform(RGB(0.2, 0.3, 0.8))
        #expect(blue.max() - blue.min() < 0.2)
    }

    @Test func framing() {
        var a = Adjustments(); a.crop = UnitRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let top = solid(1, 0, 0).cropped(to: CGRect(x: 0, y: 20, width: 60, height: 20)).composited(over: solid(0, 0, 1))
        let result = Renderer.render(top, a)
        #expect(result.extent == CGRect(x: 0, y: 0, width: 30, height: 20))
        #expect(isClose(color(result), RGB(1, 0, 0)))
        a.straighten = 10
        #expect(Renderer.render(top, a).extent.size == CGSize(width: 30, height: 20))
    }
}

/// Pixel in encoded sRGB, counted from the top left.
private func pixel(_ image: CIImage, _ x: Int, _ y: Int) -> RGB {
    color(image.cropped(to: CGRect(x: image.extent.minX + Double(x), y: image.extent.maxY - Double(y) - 1, width: 1, height: 1)))
}
/// Red, green, blue and white quarters, wider than high.
private func quarters(width: Int = 80, height: Int = 60) -> CIImage {
    func part(_ r: Double, _ g: Double, _ b: Double, _ x: Int, _ y: Int) -> CIImage {
        solid(r, g, b, width: width / 2, height: height / 2).transformed(by: CGAffineTransform(translationX: Double(x * width / 2), y: Double(y * height / 2)))
    }
    return part(1, 0, 0, 0, 1).composited(over: part(0, 1, 0, 1, 1)).composited(over: part(0, 0, 1, 0, 0)).composited(over: part(1, 1, 1, 1, 0))
}

struct NewSliderTests {
    @Test func whitesAndBlacksKeepTheOrder() {
        for (whites, blacks) in [(100.0, 100.0), (-100, -100), (100, -100), (-100, 100)] {
            var a = Adjustments(); a.whites = whites; a.blacks = blacks; a.highlights = whites; a.shadows = blacks
            let transform = ColorTransform(a), ramp = (0...200).map { transform(RGB(repeating: Double($0) / 200)).x }
            #expect(zip(ramp.dropFirst(), ramp).allSatisfy { $0 >= $1 - 1e-9 })
        }
        var a = Adjustments(); a.whites = 100
        #expect(ColorTransform(a)(RGB(repeating: 0.93)).x == 1 && ColorTransform(a)(RGB(repeating: 0.2)).x < 0.21)
        a = Adjustments(); a.blacks = 100
        #expect(ColorTransform(a)(.zero).x > 0.1 && ColorTransform(a)(RGB(repeating: 0.8)).x < 0.81)
    }

    @Test func vibranceSparesStrongColorsAndSkin() {
        var a = Adjustments(); a.vibrance = 100
        let transform = ColorTransform(a)
        func growth(_ c: RGB) -> Double { let new = transform(c); return (new.max() - new.min()) / (c.max() - c.min()) }
        let weak = growth(RGB(0.5, 0.55, 0.6)), strong = growth(RGB(0.1, 0.3, 0.9)), skin = growth(RGB(0.8, 0.68, 0.62))
        #expect(weak > 1.5 && strong < 1.2 && skin < 1.45)
        #expect(isClose(transform(RGB(repeating: 0.4)), RGB(repeating: 0.4), 1e-9))
    }

    @Test func gradingTintsOnlyItsRange() {
        var a = Adjustments(); a.grading.shadows = ToneColor(hue: 220, strength: 100)
        let transform = ColorTransform(a)
        let dark = transform(RGB(repeating: 0.15)), bright = transform(RGB(repeating: 0.8))
        #expect(dark.z > dark.x + 0.1 && isClose(bright, RGB(repeating: 0.8), 1e-9))
        #expect(abs(simd_dot(dark, RGB(0.2290, 0.6917, 0.0793)) - 0.15) < 0.02)
        // A hue alone does nothing.
        a.grading.shadows.strength = 0
        #expect(ColorTransform(a).isIdentity)
        a.grading = Grading()
        for keys in [\Grading.shadows, \.midtones, \.highlights] { a.grading[keyPath: keys].luminance = 100 }
        let ramp = (0...200).map { ColorTransform(a)(RGB(repeating: Double($0) / 200)).x }
        #expect(zip(ramp.dropFirst(), ramp).allSatisfy { $0 >= $1 - 1e-9 })
    }

    @Test func sharpeningRaisesEdgesAndNoiseReductionLowersNoise() throws {
        let edge = solid(0.3, 0.3, 0.3, width: 200, height: 300).composited(over: solid(0.6, 0.6, 0.6, width: 400, height: 300))
        // As large as a real photo, so the effect has its real size.
        let large = edge.samplingNearest().transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        var a = Adjustments(); a.sharpening = 100
        let sharp = Renderer.render(large, a)
        #expect(pixel(sharp, 2000, 1500).x > 0.62 && pixel(sharp, 1999, 1500).x < 0.28)
        #expect(isClose(pixel(sharp, 3000, 1500), RGB(repeating: 0.6), 0.004))
        #expect(sharp.extent == large.extent)

        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<(4000 * 3000 / 4)).flatMap { _ in [UInt8.random(in: 100...124, using: &generator), .random(in: 100...124, using: &generator), .random(in: 100...124, using: &generator), 255] }
        let noise = CIImage(bitmapData: Data(bytes), bytesPerRow: 4000 * 4, size: CGSize(width: 4000, height: 750), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        func spread(_ image: CIImage) -> Double {
            let values = (0..<60).map { pixel(image, 1000 + $0 * 7, 200 + $0 * 5).x }, mean = values.reduce(0, +) / 60
            return (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / 60).squareRoot()
        }
        a = Adjustments(); a.noiseReduction = 100
        #expect(spread(Renderer.render(noise, a)) < spread(noise) * 0.4)
        // A real edge stays.
        let smooth = Renderer.render(large, a)
        #expect(pixel(smooth, 1998, 1500).x < 0.33 && pixel(smooth, 2001, 1500).x > 0.57)
    }

    @Test func showsWhereDetailIsLost() {
        let result = Renderer.showingClipping(quarters())
        #expect(pixel(result, 60, 45).x > 0.8 && pixel(result, 60, 45).y < 0.3)
        #expect(isClose(color(Renderer.showingClipping(solid(0.5, 0.4, 0.3))), RGB(0.5, 0.4, 0.3), 0.003))
        #expect(color(Renderer.showingClipping(solid(0, 0, 0))).z > 0.8)
    }
}

struct TurningTests {
    private func corners(_ image: CIImage) -> [RGB] {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        return [pixel(image, 5, 5), pixel(image, w - 6, 5), pixel(image, w - 6, h - 6), pixel(image, 5, h - 6)]
    }
    private let red = RGB(1, 0, 0), green = RGB(0, 1, 0), blue = RGB(0, 0, 1), white = RGB(1, 1, 1)

    @Test func turnsAsSeen() {
        var a = Adjustments()
        a.turn(clockwise: true)
        let turned = Renderer.render(quarters(), a)
        #expect(turned.extent == CGRect(x: 0, y: 0, width: 60, height: 80))
        #expect(zip(corners(turned), [blue, red, green, white]).allSatisfy { isClose($0, $1) })
        // Turning a mirrored photo still follows the arrow on the button.
        a = Adjustments(); a.mirror(); a.turn(clockwise: true)
        #expect(zip(corners(Renderer.render(quarters(), a)), [white, green, red, blue]).allSatisfy { isClose($0, $1) })
        for _ in 0..<3 { a.turn(clockwise: true) }
        a.mirror()
        #expect(a == .neutral)
        a.turn(clockwise: true); a.turn(clockwise: false)
        #expect(a == .neutral)
    }

    @Test func cropAndPlacesFollow() {
        var a = Adjustments(); a.crop = UnitRect(x: 0, y: 0, width: 0.5, height: 0.5)
        for step in 0..<9 {
            // The red quarter stays in the crop, however the photo is turned.
            #expect(isClose(color(Renderer.render(quarters(), a)), red), "step \(step)")
            let place = a.turned(x: 0.2, y: 0.3), back = a.original(x: place.x, y: place.y)
            #expect(abs(back.x - 0.2) < 1e-9 && abs(back.y - 0.3) < 1e-9)
            let quarter = a.turned(UnitRect(x: 0, y: 0, width: 0.5, height: 0.5))
            #expect(abs(quarter.x - a.crop.x) < 1e-9 && abs(quarter.y - a.crop.y) < 1e-9)
            if step == 4 { a.mirror() } else { a.turn(clockwise: step % 3 != 0) }
        }
    }
}

struct BrushTests {
    private func brush(_ points: [Double], erases: Bool = false) -> BrushStroke { BrushStroke(points: points, radius: 0.1, softness: 0.3, erases: erases) }

    @Test func changesOnlyThePaintedArea() {
        let gray = solid(0.4, 0.4, 0.4, width: 400, height: 200)
        var mask = BrushMask(); mask.exposure = 1; mask.strokes = [brush([0.1, 0.2, 0.5, 0.2])]
        var a = Adjustments(); a.brushes = [mask]
        var result = Renderer.render(gray, a)
        #expect(pixel(result, 120, 40).x > 0.5 && isClose(pixel(result, 120, 150), RGB(repeating: 0.4), 0.004) && isClose(pixel(result, 330, 40), RGB(repeating: 0.4), 0.004))
        a.brushes[0].isInverted = true
        result = Renderer.render(gray, a)
        #expect(isClose(pixel(result, 120, 40), RGB(repeating: 0.4), 0.004) && pixel(result, 120, 150).x > 0.5)
        a.brushes[0].isInverted = false
        a.brushes[0].strokes.append(brush([0.3, 0.2], erases: true))
        result = Renderer.render(gray, a)
        #expect(isClose(pixel(result, 120, 40), RGB(repeating: 0.4), 0.006) && pixel(result, 50, 40).x > 0.5)
    }

    @Test func previewMatchesExportAndFollowsTheFraming() {
        var mask = BrushMask(); mask.saturation = -100; mask.strokes = [brush([0.25, 0.25])]
        var a = Adjustments(); a.brushes = [mask]; a.turn(clockwise: true); a.crop = UnitRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        for scale in [1, 6] {
            let result = color(Renderer.render(quarters(width: 80 * scale, height: 60 * scale), a))
            #expect(abs(result.x - result.y) < 0.02 && abs(result.x - result.z) < 0.02)
        }
        // Without strokes nothing is painted, and inverted everything is.
        a.brushes[0].strokes = []
        #expect(isClose(color(Renderer.render(quarters(), a)), RGB(1, 0, 0)))
        a.brushes[0].isInverted = true
        #expect(color(Renderer.render(quarters(), a)).x < 0.9)
    }
}

struct WhiteBalanceTests {
    @Test func aClickedSpotBecomesGray() throws {
        for cast in [(0.56, 0.5, 0.42), (0.4, 0.5, 0.6), (0.5, 0.58, 0.5)] {
            let image = solid(cast.0, cast.1, cast.2, width: 300, height: 200)
            let found = try #require(WhiteBalance.neutral(at: 0.4, 0.6, in: image))
            var a = Adjustments(); (a.temperature, a.tint) = found
            let result = color(Renderer.render(image, a))
            #expect(result.max() - result.min() < 0.012, "\(cast)")
        }
        #expect(WhiteBalance.neutral(at: 0.5, 0.5, in: solid(1, 1, 1)) == nil)
        #expect(WhiteBalance.neutral(at: 0.5, 0.5, in: solid(0, 0, 0)) == nil)
    }

    @Test func kindsOfLightAreInOrder() {
        #expect(WhiteBalance.Light.allCases.map { WhiteBalance.temperature(for: $0, chosenByCamera: 5500) }.sorted() == WhiteBalance.Light.allCases.map { WhiteBalance.temperature(for: $0, chosenByCamera: 5500) })
        #expect(WhiteBalance.temperature(for: .daylight, chosenByCamera: 5500) == 0)
        #expect(WhiteBalance.temperature(for: .tungsten, chosenByCamera: 5500) < -50)
        // Published values of a black body in linear sRGB.
        #expect(abs(WhiteBalance.redToBlue(6500) - 1) < 0.06)
    }
}

struct PortraitCropTests {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64 = 0x1234_5678_9ABC_DEF1
        mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    }

    @Test(arguments: PortraitCrop.allCases) func neverCutsAHead(crop: PortraitCrop) {
        var dice = Dice(), used = 0
        for _ in 0..<3000 {
            let upright = Bool.random(using: &dice), width = upright ? 4000.0 : 6000, height = upright ? 6000.0 : 4000
            let faces = (0..<Int.random(in: 1...6, using: &dice)).map { _ in
                let size = Double.random(in: 0.02...0.3, using: &dice)
                return UnitRect(x: .random(in: 0...(1 - size), using: &dice), y: .random(in: 0...(1 - size), using: &dice), width: size * height / width, height: size)
            }
            var a = Adjustments(); a.straighten = .random(in: -8...8, using: &dice)
            if Bool.random(using: &dice) { a.mirror() }
            let framed = faces.map { a.framed($0, width: width, height: height) }, heads = faces.map(PortraitCrop.head).map { a.framed($0, width: width, height: height) }
            let aspect = [width / height, 0.8, 1, 9.0 / 16].randomElement(using: &dice)!
            guard let rect = crop.rect(people: Array(framed.prefix(2)), heads: heads, width: width, height: height, aspect: aspect) else { continue }
            used += 1
            #expect(UnitRect.full.contains(rect) && heads.compactMap(\.visible).allSatisfy { !rect.cuts($0) })
            #expect(framed.prefix(2).allSatisfy { $0.visible.map { rect.contains($0) } ?? true })
            #expect(abs(rect.width * width / (rect.height * height) - aspect) < 0.01)
        }
        #expect(used > 300)
    }

    @Test func threeWidthsShowMoreAndMore() throws {
        let face = UnitRect(x: 0.45, y: 0.2, width: 0.05, height: 0.09)
        let rects = try PortraitCrop.allCases.map { try #require($0.rect(people: [face], heads: [PortraitCrop.head(of: face)], width: 6000, height: 4000, aspect: 1.5)) }
        #expect(rects[0].height < rects[1].height && rects[1].height < rects[2].height)
        // Somebody far away belongs to the scene.
        #expect(PortraitCrop.close.rect(people: [UnitRect(x: 0.5, y: 0.5, width: 0.02, height: 0.03)], heads: [], width: 6000, height: 4000, aspect: 1.5) == nil)
        #expect(PortraitCrop.close.rect(people: [], heads: [], width: 6000, height: 4000, aspect: 1.5) == nil)
    }

    /// The same place in the calculation and in the rendered picture.
    @Test func framingMatchesTheRenderer() throws {
        let mark = CIImage(color: .white).cropped(to: CGRect(x: 200, y: 260, width: 24, height: 24)).composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 400)))
        for turns in 0..<4 { for mirrored in [false, true] { for straighten in [-7.0, 0, 5] {
            var a = Adjustments(); a.quarterTurns = turns; a.isMirrored = mirrored; a.straighten = straighten
            let size = a.isOnItsSide ? (400.0, 600.0) : (600.0, 400.0)
            let place = a.framed(UnitRect(x: 200.0 / 600, y: 1 - 284.0 / 400, width: 0.04, height: 0.06), width: size.0, height: size.1)
            let result = Renderer.render(mark, a)
            #expect(color(result.cropped(to: CGRect(x: place.midX * size.0 - 3, y: (1 - place.midY) * size.1 - 3, width: 6, height: 6))).min() > 0.9, "\(turns) \(mirrored) \(straighten)")
        } } }
    }
}

struct EditFinderTests {
    /// Colored areas like in a photo, always the same.
    private func scene(seed: UInt64) -> CIImage {
        var state = seed
        func random() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 40) / Double(1 << 24) }
        let context = CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for i in 0..<120 {
            context.setFillColor(CGColor(srgbRed: random() * 0.9 + 0.05, green: random() * 0.9 + 0.05, blue: random() * 0.9 + 0.05, alpha: 1))
            let size = i < 10 ? 300.0 : 40 + random() * 90
            context.fill(CGRect(x: random() * 600 - 40, y: random() * 400 - 40, width: size, height: size))
        }
        return CIImage(cgImage: context.makeImage()!)
    }

    @Test(arguments: [UnitRect.full, UnitRect(x: 0.12, y: 0.05, width: 0.7, height: 0.7)]) func findsTheEditOfAFinishedPhoto(crop: UnitRect) throws {
        let original = scene(seed: 3)
        var a = Adjustments(); a.exposure = -0.4; a.temperature = 24; a.contrast = 30; a.saturation = -25; a.crop = crop
        let match = try #require(EditFinder.find(original: original, finished: Renderer.cgImage(Renderer.render(original, a))!)), found = match.adjustments
        #expect(abs(found.exposure + 0.4) <= 0.15 && abs(found.temperature - 24) <= 8 && found.saturation < -5)
        // What counts is the look: applied to the original, it has to give the finished colors.
        var shown = found; shown.crop = crop
        let difference = color(Renderer.render(original, shown)) - color(Renderer.render(original, a))
        #expect(match.error < 0.02 && max(difference.max(), -difference.min()) < 0.02)
    }

    @Test func otherPhotosAreNotMistaken() {
        #expect(EditFinder.find(original: scene(seed: 3), finished: Renderer.cgImage(scene(seed: 8))!) == nil)
    }
}

struct PartTests {
    @Test func onlyTheSkyChanges() throws {
        let gray = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 60))
        // The upper half, in another size.
        let sky = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 15, width: 40, height: 15)).composited(over: CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 30)))
        var a = Adjustments(); a.skyExposure = -1
        func green(_ image: CIImage, _ y: Double) -> Int {
            var v = [UInt8](repeating: 0, count: 4)
            Renderer.context.render(image, toBitmap: &v, rowBytes: 4, bounds: CGRect(x: 40, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return Int(v[1])
        }
        let result = Renderer.render(gray, a, sky: sky)
        #expect(a.needsSky && green(result, 50) < green(gray, 50) - 25 && abs(green(result, 10) - green(gray, 10)) <= 1)
        a.quarterTurns = 2
        let turned = Renderer.render(gray, a, sky: sky)
        #expect(green(turned, 10) < green(gray, 10) - 25 && abs(green(turned, 50) - green(gray, 50)) <= 1)
        a.backdrop = Backdrop()
        #expect(!a.needsSky)
    }

    @Test func takesOnlyTheChosenParts() throws {
        var look = Adjustments()
        look.exposure = 1; look.temperature = 20; look.sharpening = 40; look.brushes = [BrushMask()]; look.turn(clockwise: true); look.keepsLensErrors = true
        look.spots = [RetouchSpot(x: 0.5, y: 0.5, radius: 0.01, sourceX: 0.6, sourceY: 0.5)]
        look.removals = [BrushStroke(points: [0.5, 0.5], radius: 0.02)]
        #expect(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(look)) == look)
        var own = Adjustments(); own.exposure = -1; own.contrast = 30
        let light = own.taking([.light], from: look)
        #expect(light.exposure == 1 && light.contrast == 0 && light.temperature == 0)
        let all = own.taking(Set(AdjustmentPart.allCases), from: look)
        #expect(all.brushes.count == 1 && all.quarterTurns == 1 && all.spots.isEmpty && all.removals.isEmpty && !all.keepsLensErrors)
        let copied = look.look(keepingFramingOf: own)
        #expect(copied.sharpening == 40 && copied.brushes.isEmpty && copied.quarterTurns == 0)
        #expect(Preset(name: "Test", parts: [.detail], adjustments: look).adjustments.exposure == 0)
    }

    @Test func storesEverything() throws {
        var a = Adjustments()
        a.whites = 5; a.blacks = -5; a.vibrance = 20; a.grading.midtones = ToneColor(hue: 30, strength: 20, luminance: 5); a.sharpening = 10; a.noiseReduction = 20
        a.quarterTurns = 3; a.isMirrored = true
        var mask = BrushMask(); mask.strokes = [BrushStroke(points: [0.1, 0.2], radius: 0.05)]; a.brushes = [mask]
        #expect(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(a)) == a)
    }
}

struct LUTTests {
    @Test func textRoundTrip() throws {
        let cube = ColorCube(size: 5) { RGB($0.y, $0.z, $0.x) }
        let again = try ColorCube(text: cube.text(title: "Test"))
        #expect(isClose(again.sample(RGB(0.1, 0.45, 0.9)), RGB(0.45, 0.9, 0.1), 1e-5))
    }

    @Test(arguments: [17, 33, 65]) func appliesInTheRightOrder(size: Int) {
        var a = Adjustments(); a.lutID = "x"
        let lut = PreparedLUT(ColorCube(size: size) { RGB($0.y, $0.z, $0.x) }, input: .rec709)
        #expect(isClose(color(Renderer.render(solid(0.2, 0.5, 0.8), a, lut: lut)), RGB(0.5, 0.8, 0.2)))
        a.lutStrength = 0
        #expect(isClose(color(Renderer.render(solid(0.2, 0.5, 0.8), a, lut: lut)), RGB(0.2, 0.5, 0.8)))
    }

    @Test func damagedFilesAreRejected() {
        #expect(throws: LUTError.self) { try ColorCube(text: "hello") }
        #expect(throws: LUTError.self) { try ColorCube(text: "LUT_1D_SIZE 4\n0 0 0") }
        #expect(throws: LUTError.self) { try ColorCube(text: "LUT_3D_SIZE 2\n0 0 0\n1 1 1") }
        #expect(throws: LUTError.self) { try ColorCube(text: "LUT_3D_SIZE 100000") }
    }

    /// Published values: 18 % gray is 0.41 in S-Log3 (code 420) and about 0.391 in F-Log2.
    @Test func logCurvesMatchTheDataSheets() {
        #expect(abs(LogCurve.encode(0.18, .sLog3) - 420.0 / 1023) < 1e-6)
        #expect(abs(LogCurve.encode(0.18, .fLog2) - 0.391) < 0.002)
    }

    @Test(arguments: [LUTInput.fLog2, .sLog3]) func logInputReachesTheLUT(input: LUTInput) {
        // A LUT that passes its input through shows what the LUT gets to see. Neutral gray stays neutral in every gamut.
        let lut = PreparedLUT(ColorCube(size: 33) { $0 }, input: input)
        let gray = ColorMath.encode(0.18), expected = LogCurve.encode(0.18, input)
        #expect(isClose(color(Renderer.render(solid(gray, gray, gray), .neutral, lut: lut)), RGB(repeating: expected), 0.02))
    }

    @Test func savedLUTLooksLikeTheEdit() {
        var a = Adjustments()
        a.exposure = 0.3; a.contrast = 30; a.temperature = 20; a.saturation = 15; a.shadows = 25
        let direct = color(Renderer.render(solid(0.35, 0.45, 0.55), a))
        let viaLUT = color(PreparedLUT(Renderer.lut(from: a), input: .rec709).apply(to: solid(0.35, 0.45, 0.55), strength: 100))
        #expect(isClose(direct, viaLUT, 0.02))
    }
}

struct CameraLookTests {
    private let samples: [RGB] = (0..<512).map { RGB(Double($0 & 7), Double($0 >> 3 & 7), Double($0 >> 6 & 7)) / 7 * 0.8 + 0.1 }

    @Test func learnsAColorChange() throws {
        func film(_ c: RGB) -> RGB { RGB(c.x * 0.9 + 0.05, c.y * c.y * 0.4 + c.y * 0.6, c.z * 0.8 + c.x * 0.1) }
        let look = try #require(CameraLook(from: samples, to: samples.map(film)))
        #expect(look.isReliable)
        #expect(isClose(look.cube.sample(RGB(0.3, 0.6, 0.5)), film(RGB(0.3, 0.6, 0.5)), 0.02))
    }

    @Test func rejectsPicturesThatDoNotBelongTogether() throws {
        let look = try #require(CameraLook(from: samples, to: samples.indices.map { samples[($0 * 197 + 31) % 512] }))
        #expect(!look.isReliable)
    }
}

struct SocialCropTests {
    @Test(arguments: SocialCrop.allCases) func cropsHaveTheRightShapeAndStayInside(crop: SocialCrop) {
        for focus in [0.0, 0.3, 1.0] {
            for frame in [UnitRect.full, UnitRect(x: 0.1, y: 0.2, width: 0.6, height: 0.7)] {
                let rect = crop.rect(width: 6000, height: 4000, focusX: focus, focusY: focus, within: frame)
                #expect(abs(rect.width * 6000 / (rect.height * 4000) - crop.aspect) < 1e-6)
                #expect(rect.x >= frame.x - 1e-9 && rect.x + rect.width <= frame.x + frame.width + 1e-9)
                #expect(rect.y >= frame.y - 1e-9 && rect.y + rect.height <= frame.y + frame.height + 1e-9)
            }
        }
    }
}

struct FallbackDecoderTests {
    @Test func aPhotoStaysWithItsDecoder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try DemoShoot.write(to: folder, width: 600)
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let raw = try #require(files.first { $0.pathExtension == "DNG" })
        #expect(try RAWDeveloper.open(raw: raw, jpeg: nil).decoder.hasPrefix("Apple RAW"))
        let other = try RAWDeveloper.open(raw: raw, jpeg: nil, pinned: RAWDeveloper.libRawDecoder, longEdge: 200)
        #expect(other.decoder == RAWDeveloper.libRawDecoder)
        #expect(abs(other.image.extent.width - 200) <= 1)
        // The demo camera has no lens in the database.
        #expect(other.lens == nil && other.uncorrected == nil)
    }
}

struct BlankImageTests {
    @Test func recognizesAFailedDecoder() {
        #expect(RAWDeveloper.isBlank(solid(0.7, 0.7, 0.7, width: 600, height: 400)))
        let spot = solid(0.8, 0.6, 0.6, width: 120, height: 120).transformed(by: CGAffineTransform(translationX: 200, y: 150))
        #expect(!RAWDeveloper.isBlank(spot.composited(over: solid(0.7, 0.7, 0.7, width: 600, height: 400))))
    }
}

struct AutoCorrectionTests {
    /// Gray wall, brighter and darker areas, and optionally a face in the middle.
    private func scene(_ gain: (Double, Double, Double) = (1, 1, 1), skin: (Double, Double, Double)? = nil) -> CIImage {
        func patch(_ v: (Double, Double, Double), _ rect: CGRect) -> CIImage {
            solid(v.0 * gain.0, v.1 * gain.1, v.2 * gain.2, width: Int(rect.width), height: Int(rect.height)).transformed(by: .init(translationX: rect.minX, y: rect.minY))
        }
        var image = patch((0.46, 0.46, 0.46), CGRect(x: 0, y: 0, width: 300, height: 200))
        image = patch((0.8, 0.8, 0.8), CGRect(x: 0, y: 0, width: 60, height: 60)).composited(over: image)
        if let skin { image = patch(skin, CGRect(x: 100, y: 50, width: 100, height: 100)).composited(over: image) }
        return image
    }
    private let face = UnitRect(x: 1 / 3, y: 0.25, width: 1 / 3, height: 0.5)

    @Test func leavesAGoodPhotoAlone() throws {
        let result = try #require(AutoCorrection.suggest(for: scene(), faces: []))
        #expect(abs(result.temperature) <= 2 && abs(result.tint) <= 2 && abs(result.exposure) <= 0.1)
    }

    @Test func removesMostOfACast() throws {
        let warm = try #require(AutoCorrection.suggest(for: scene((1.08, 1, 0.9)), faces: []))
        #expect(warm.temperature < -5)
        let green = try #require(AutoCorrection.suggest(for: scene((0.95, 1.05, 0.95)), faces: []))
        #expect(green.tint > 5)
    }

    @Test func brightensAndDarkens() throws {
        #expect(try #require(AutoCorrection.suggest(for: scene((0.5, 0.5, 0.5)), faces: [])).exposure > 0.4)
        #expect(try #require(AutoCorrection.suggest(for: scene((1.2, 1.2, 1.2)), faces: [])).exposure < 0)
    }

    /// Light and dark skin are both fine as they are.
    @Test(arguments: [(0.87, 0.70, 0.60), (0.76, 0.57, 0.45), (0.45, 0.31, 0.24)])
    func leavesEverySkinToneAlone(skin: (Double, Double, Double)) throws {
        let result = try #require(AutoCorrection.suggest(for: scene(skin: skin), faces: [face]))
        #expect(abs(result.temperature) <= 6 && abs(result.tint) <= 6 && abs(result.exposure) <= 0.15)
    }

    @Test func keepsTheRestOfTheEdit() throws {
        var edit = Adjustments()
        edit.contrast = 20; edit.exposure = 3
        let result = try #require(AutoCorrection.suggest(for: scene(), faces: [], keeping: edit))
        #expect(result.contrast == 20 && result.exposure < 1)
    }
}

struct MaskTests {
    private func pixel(_ image: CIImage, x: Int, y: Int) throws -> [Int] {
        let picture = try #require(Renderer.cgImage(image)), data = try #require(picture.dataProvider?.data as Data?)
        let i = y * picture.bytesPerRow + x * 4
        return (0..<3).map { Int(data[i + $0]) }
    }
    /// Subject on the left half; the mask is smaller than the picture on purpose.
    private var mask: CIImage {
        solid(1, 1, 1, width: 50, height: 100).composited(over: solid(0, 0, 0, width: 100, height: 100))
    }

    @Test func changesOnlyTheChosenSide() throws {
        let gray = solid(0.4, 0.4, 0.4, width: 200, height: 200)
        var a = Adjustments()
        a.subjectExposure = 1
        let brighter = Renderer.render(gray, a, mask: mask), before = try pixel(gray, x: 150, y: 100)
        #expect(try pixel(brighter, x: 40, y: 100)[0] > before[0] + 30)
        #expect(try abs(pixel(brighter, x: 160, y: 100)[0] - before[0]) <= 1)
        a = Adjustments(); a.backgroundExposure = -1
        let darker = Renderer.render(gray, a, mask: mask)
        #expect(try abs(pixel(darker, x: 40, y: 100)[0] - before[0]) <= 1)
        #expect(try pixel(darker, x: 160, y: 100)[0] < before[0] - 20)
    }

    @Test func blurredBackgroundHasNoHalo() throws {
        let picture = solid(0.9, 0.1, 0.1, width: 100, height: 200).composited(over: solid(0.2, 0.2, 0.8, width: 200, height: 200))
        var a = Adjustments()
        a.backgroundBlur = 100
        let result = Renderer.render(picture, a, mask: mask)
        // Right next to the subject the background stays blue.
        let color = try pixel(result, x: 104, y: 100)
        #expect(color[0] < 80 && color[2] > 180)
        #expect(try pixel(result, x: 40, y: 100)[0] > 200)
    }

    @Test func putsAColorOrAPictureBehindTheSubject() throws {
        let picture = solid(0.9, 0.1, 0.1, width: 100, height: 200).composited(over: solid(0.2, 0.2, 0.8, width: 200, height: 200))
        var a = Adjustments()
        a.backdrop = Backdrop(red: 0.5, green: 0.5, blue: 0.5, shadow: 0)
        var result = Renderer.render(picture, a, mask: mask)
        #expect(try pixel(result, x: 40, y: 100)[0] > 200)
        #expect(try pixel(result, x: 180, y: 100).allSatisfy { abs($0 - 128) <= 2 })
        // Nothing of the old background remains at the edge.
        #expect(try stride(from: 90, to: 125, by: 1).allSatisfy { x in try pixel(result, x: x, y: 100)[2] < 140 })
        a.backdrop?.shadow = 100
        result = Renderer.render(picture, a, mask: mask)
        #expect(try pixel(result, x: 102, y: 100)[1] < pixel(result, x: 190, y: 100)[1] - 15)
        // Without a subject the photo stays as it is.
        #expect(try pixel(Renderer.render(picture, a), x: 180, y: 100)[2] > 180)
        // The picture fills the photo and stays in place when it is cropped.
        let wide = solid(0, 0.8, 0, width: 300, height: 100).composited(over: solid(0.8, 0.8, 0, width: 600, height: 100))
        a.backdrop = Backdrop(image: "x.jpg", shadow: 0)
        result = Renderer.render(picture, a, mask: mask, backdrop: wide)
        #expect(result.extent == picture.extent)
        #expect(try pixel(result, x: 180, y: 100)[0] > 180)
        a.crop = UnitRect(x: 0.5, y: 0, width: 0.5, height: 1)
        #expect(try pixel(Renderer.render(picture, a, mask: mask, backdrop: wide), x: 80, y: 100) == pixel(result, x: 180, y: 100))
    }

    @Test func readsEditsFromOlderVersions() throws {
        let old = try JSONDecoder().decode(Adjustments.self, from: Data(#"{"exposure":1.5,"contrast":10}"#.utf8))
        #expect(old.exposure == 1.5 && old.backgroundBlur == 0 && old.bands.count == 8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Adjustments.self, from: Data(#"{"curve":[0,1]}"#.utf8)) }
        #expect(try JSONDecoder().decode(Adjustments.self, from: JSONEncoder().encode(old)) == old)
    }
}

struct SceneTests {
    private func item(_ id: String, camera: String = "A", temperature: Double, exposure: Double = 0, edit: Adjustments = .neutral) -> SceneMatching.Item {
        var neutral = Adjustments(); neutral.temperature = temperature; neutral.exposure = exposure
        return SceneMatching.Item(photoID: id, camera: camera, edit: edit, neutral: neutral)
    }

    @Test func carriesTheLookAndEvensTheDifferences() throws {
        var look = Adjustments(); look.contrast = 25; look.temperature = 10; look.exposure = 0.3
        var own = Adjustments(); own.crop = UnitRect(x: 0.1, y: 0, width: 0.5, height: 1); own.spots = [RetouchSpot(x: 0.5, y: 0.5, radius: 0.01, sourceX: 0.6, sourceY: 0.5)]
        let reference = item("r", temperature: 0, edit: look)
        let result = SceneMatching.match([item("same", temperature: 0, edit: own), item("cold", camera: "B", temperature: 20, exposure: 0.5)], to: reference)
        let same = try #require(result["same"]), cold = try #require(result["cold"])
        #expect(same.contrast == 25 && same.temperature == 10 && same.exposure == 0.3 && same.crop == own.crop && same.spots == own.spots)
        #expect(cold.temperature == 30 && cold.exposure == 0.8 && cold.contrast == 25)
    }

    @Test func oneOutlierDoesNotPullACamera() throws {
        let others = [item("a", temperature: 0), item("b", temperature: 2), item("c", temperature: -2), item("odd", temperature: 40)]
        let result = SceneMatching.match(others, to: item("r", temperature: 0))
        #expect(abs(try #require(result["odd"]).temperature) <= 20)
    }

    @Test func whiteWithoutDetailStaysWhite() throws {
        let white = solid(1, 1, 1), bright = solid(0.8, 0.8, 0.8)
        let mixed = bright.composited(over: white.transformed(by: CGAffineTransform(translationX: 30, y: 0)))
        #expect(try #require(AutoCorrection.suggest(for: bright, faces: [])).exposure < 0)
        #expect(try #require(AutoCorrection.suggest(for: mixed, faces: [])).exposure == 0)
    }

    @Test func reportsCastsOnFacesOnly() {
        let face = [UnitRect(x: 0, y: 0, width: 1, height: 1)]
        #expect(SkinCast.detect(in: solid(0.8, 0.6, 0.5), faces: face) == nil)
        #expect(SkinCast.detect(in: solid(0.35, 0.24, 0.18), faces: face) == nil)
        #expect(SkinCast.detect(in: solid(0.6, 0.75, 0.5), faces: face) == .green)
        #expect(SkinCast.detect(in: solid(0.5, 0.55, 0.8), faces: face) == .blue)
        #expect(SkinCast.detect(in: solid(0.6, 0.75, 0.5), faces: []) == nil)
        #expect(SkinCast.detect(in: solid(0.6, 0.6, 0.6), faces: face) == nil)
    }

    @Test func referenceLookTakesOverTheMood() throws {
        func stripes(_ a: CIImage, _ b: CIImage) -> CIImage { a.composited(over: b.transformed(by: CGAffineTransform(translationX: 60, y: 0))) }
        let image = stripes(solid(0.3, 0.3, 0.3), solid(0.7, 0.7, 0.7)), warm = stripes(solid(0.35, 0.25, 0.15), solid(0.85, 0.7, 0.5))
        let cube = try #require(ReferenceLook.cube(from: image, to: warm))
        let middle = cube.sample(RGB(0.5, 0.5, 0.5))
        #expect(isClose(middle, RGB(0.6, 0.475, 0.325), 0.03))
        let same = try #require(ReferenceLook.cube(from: warm, to: warm))
        #expect(isClose(same.sample(RGB(0.5, 0.4, 0.3)), RGB(0.5, 0.4, 0.3), 0.01))
        let root = ReferenceLook.squareRoot(simd_double3x3(diagonal: RGB(4, 9, 0.25)))
        #expect(isClose(RGB(root[0][0], root[1][1], root[2][2]), RGB(2, 3, 0.5), 1e-6))
    }
}
