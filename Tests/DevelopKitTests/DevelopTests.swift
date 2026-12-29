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
