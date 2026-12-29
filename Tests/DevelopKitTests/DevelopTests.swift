import CoreImage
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

struct BlankImageTests {
    @Test func recognizesAFailedDecoder() {
        #expect(RAWDeveloper.isBlank(solid(0.7, 0.7, 0.7, width: 600, height: 400)))
        let spot = solid(0.8, 0.6, 0.6, width: 120, height: 120).transformed(by: CGAffineTransform(translationX: 200, y: 150))
        #expect(!RAWDeveloper.isBlank(spot.composited(over: solid(0.7, 0.7, 0.7, width: 600, height: 400))))
    }
}
