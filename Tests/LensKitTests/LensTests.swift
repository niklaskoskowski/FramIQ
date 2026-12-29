import CoreImage
import DemoKit
import Foundation
@testable import LensKit
@testable import RAWFallback
import Testing

private let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .workingFormat: CIFormat.RGBAf])

/// Red, green and blue of one pixel, counted from the top left corner.
private func color(_ image: CIImage, _ x: Int, _ y: Int) -> [Float] {
    var v = [Float](repeating: 0, count: 4)
    context.render(image, toBitmap: &v, rowBytes: 16, bounds: CGRect(x: x, y: Int(image.extent.height) - 1 - y, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
    return Array(v[..<3])
}

private func info(_ make: String, _ model: String, _ lens: String, _ focalLength: Double, _ aperture: Double, crop: Double = 0) -> LensInfo {
    var info = LensInfo(URL(fileURLWithPath: "/nonexistent"))
    (info.make, info.model, info.lens, info.focalLength, info.aperture, info.cropFactor) = (make, model, lens, focalLength, aperture, crop)
    return info
}

struct LensDatabaseTests {
    private func lens(_ info: LensInfo) -> LensCorrection? { LensDatabase.shared?.correction(for: info, width: 6000, height: 4000) }

    @Test func findsLenses() {
        #expect(lens(info("SONY", "ILCE-7M3", "FE 50mm F1.8", 50, 1.8))?.source == .database("Sony FE 50mm f/1.8"))
        #expect(lens(info("NIKON CORPORATION", "NIKON Z 6", "NIKKOR Z 24-70mm f/4 S", 24, 4))?.source == .database("Nikon NIKKOR Z 24-70mm f/4 S"))
        // A lens that is built in has no name in the file.
        #expect(lens(info("FUJIFILM", "X100V", "", 23, 2)) != nil)
    }

    @Test func aNewCameraNeedsOnlyItsSensorSize() {
        #expect(lens(info("Canon", "Canon EOS R99", "RF24-105mm F4 L IS USM", 24, 4, crop: 1))?.source == .database("Canon RF 24-105mm F4L IS USM"))
        #expect(lens(info("Canon", "Canon EOS R99", "RF24-105mm F4 L IS USM", 24, 4)) == nil)
    }

    @Test func neverGuesses() {
        #expect(lens(info("Canon", "Canon EOS R8", "VILTROX AF 85/1.8 RF", 85, 1.8, crop: 1)) == nil)
        #expect(lens(info("Canon", "Canon EOS R8", "", 50, 1.8, crop: 1)) == nil)
        #expect(lens(info("SONY", "ILCE-7M3", "FE 50mm F1.8", 0, 1.8)) == nil)
        // Similar names of lenses that do not exist.
        #expect(lens(info("SONY", "ILCE-7M3", "FE 50mm F1.9", 50, 1.8)) == nil)
        #expect(lens(info("Canon", "Canon EOS R", "RF24-105mm F2 L IS USM", 24, 4)) == nil)
    }

    @Test func fillsTheFrame() throws {
        let found = try #require(lens(info("Canon", "Canon EOS R", "RF24-105mm F4 L IS USM", 24, 4)))
        #expect(found.positions.allSatisfy { (-0.0005...1.0005).contains($0) })
        // The lens bends outwards at 24 mm, so corners are found further in than they belong.
        #expect(found.positions[0] > 0.005 && found.positions[1] > 0.005)
    }

    @Test func worksOnSeveralThreads() async {
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<40 {
                group.addTask {
                    i % 2 == 0 ? lens(info("SONY", "ILCE-7M3", "FE 50mm F1.8", 50, 1.8))?.source == .database("Sony FE 50mm f/1.8")
                        : lens(info("Canon", "Canon EOS R", "RF24-105mm F4 L IS USM", 50, 4))?.source == .database("Canon RF 24-105mm F4L IS USM")
                }
            }
            for await isRight in group { #expect(isRight) }
        }
    }

    @Test func readsTheSensorSize() {
        #expect(abs(LensInfo.cropFactor(focalLength: 24, equivalent: 0, pixelsPerUnit: 4234.3, unit: 2, width: 6000, height: 4000) - 1) < 0.01)
        #expect(LensInfo.cropFactor(focalLength: 23, equivalent: 35, pixelsPerUnit: 0, unit: 0, width: 6000, height: 4000) == 35.0 / 23)
        #expect(LensInfo.cropFactor(focalLength: 0, equivalent: 35, pixelsPerUnit: 0, unit: 7, width: 0, height: 0) == 0)
    }
}

struct EmbeddedLensDataTests {
    private func list(_ count: Int, _ value: (Int) -> Int) -> [Int] { [count] + (0..<count).map(value) }

    @Test func noErrorsMeansNoChange() throws {
        let data = try #require(EmbeddedLensData(distortion: list(16) { _ in 0 }, fringes: list(32) { _ in 0 }, shading: list(16) { _ in 0 }))
        let grid = data.correction(width: 600, height: 400)
        #expect(grid.gains.allSatisfy { abs($0 - 1) < 1e-6 })
        for i in grid.gains.indices {
            #expect(abs(grid.positions[i * 6 + 2] - Float(i % LensCorrection.columns) / Float(LensCorrection.columns - 1)) < 1e-5)
            #expect(abs(grid.positions[i * 6 + 3] - Float(i / LensCorrection.columns) / Float(LensCorrection.rows - 1)) < 1e-5)
        }
    }

    @Test func straightensAndBrightens() throws {
        for direction in [-1, 1] {
            let data = try #require(EmbeddedLensData(distortion: list(16) { $0 * $0 * 4 * direction }, fringes: list(32) { $0 < 16 ? 400 : -400 }, shading: list(16) { $0 * 800 }))
            let grid = data.correction(width: 600, height: 400)
            #expect(grid.positions.allSatisfy { (-0.001...1.001).contains($0) })
            #expect(grid.positions[0] < grid.positions[4]) // red further out than blue
            #expect(grid.gains[0] > 2.5 && abs(grid.gains[grid.gains.count / 2] - 1) < 0.05)
        }
    }

    @Test func rejectsNonsense() {
        #expect(EmbeddedLensData(distortion: [], fringes: [], shading: []) == nil)
        #expect(EmbeddedLensData(distortion: [16, 1, 2], fringes: [], shading: []) == nil)
        #expect(EmbeddedLensData(distortion: list(16) { _ in 30000 }, fringes: [], shading: []) == nil)
    }

    @Test func damagedFilesAreHarmless() {
        // One directory that points to itself, with a list that ends outside of the file.
        let loop: [UInt8] = [0x49, 0x49, 42, 0, 8, 0, 0, 0, 1, 0, 0x37, 0x70, 8, 0, 17, 0, 0, 0, 0xF0, 0xFF, 0xFF, 0x7F, 8, 0, 0, 0]
        #expect(TIFFTags(Data(loop))?.values.isEmpty == true)
        var random = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            let noise = (0..<400).map { _ in UInt8.random(in: 0...255, using: &random) }
            _ = TIFFTags(Data([0x49, 0x49, 42, 0, 8, 0, 0, 0] + noise))
            _ = TIFFTags(Data([0x4D, 0x4D, 0, 42, 0, 0, 0, 8] + noise))
        }
    }
}

struct LensRenderingTests {
    /// Every color of the grid is found `shift` away from where it belongs.
    private func correction(_ shift: (Float, Float), gain: Float = 1) -> LensCorrection {
        var positions: [Float] = []
        for row in 0..<LensCorrection.rows { for column in 0..<LensCorrection.columns { for _ in 0..<3 {
            positions += [Float(column) / Float(LensCorrection.columns - 1) + shift.0, Float(row) / Float(LensCorrection.rows - 1) + shift.1]
        } } }
        return LensCorrection(source: .file, positions: positions, gains: [Float](repeating: gain, count: LensCorrection.columns * LensCorrection.rows))
    }

    private var picture: CIImage {
        let dot = CIImage(color: CIColor(red: 0.9, green: 0.5, blue: 0.2)).cropped(to: CGRect(x: 100, y: 200, width: 6, height: 6))
        return dot.composited(over: CIImage(color: CIColor(red: 0.2, green: 0.2, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300)))
    }

    @Test func noShiftKeepsEveryPixel() {
        let result = correction((0, 0)).apply(to: picture)
        #expect(result.extent == picture.extent)
        for (x, y) in [(0, 0), (99, 96), (100, 96), (103, 97), (105, 99), (106, 99), (399, 299)] {
            #expect(zip(color(result, x, y), color(picture, x, y)).allSatisfy { abs($0 - $1) < 0.002 })
        }
    }

    @Test func movesInTheRightDirection() {
        // The dot covers x 100…105 and, counted from the top, y 94…99. It is found 40 to the right and 30 further down.
        let result = correction((40.0 / 400, 30.0 / 300)).apply(to: picture)
        #expect(color(result, 62, 67)[0] > 0.7)
        #expect(color(result, 102, 97)[0] < 0.1)
    }

    @Test func drawsNothingOutsideOfThePhoto() {
        // As the app draws it: smaller, on a background, into a picture of its own.
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 300)
        let result = correction((0.01, 0.01)).apply(to: picture)
            .transformed(by: CGAffineTransform(a: 0.5, b: 0, c: 0, d: 0.5, tx: 50, ty: 75), highQualityDownsample: true)
            .composited(over: CIImage(color: .blue).cropped(to: bounds)).cropped(to: bounds)
        var pixels = [Float](repeating: 0, count: 300 * 300 * 4)
        context.render(result, toBitmap: &pixels, rowBytes: 300 * 16, bounds: bounds, format: .RGBAf, colorSpace: nil)
        func red(_ x: Int, _ y: Int) -> Float { pixels[(y * 300 + x) * 4] }
        for (x, y) in [(150, 40), (150, 260), (20, 150), (280, 150)] { #expect(red(x, y) == 0) }
        #expect(red(150, 150) > 0.02)
    }

    @Test func brightens() {
        #expect(abs(color(correction((0, 0), gain: 2).apply(to: picture), 10, 10)[1] - 2 * color(picture, 10, 10)[1]) < 0.002)
    }
}

struct LibRawTests {
    private func demo() throws -> (folder: URL, raw: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try DemoShoot.write(to: folder, width: 600)
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }
        return (folder, try #require(files.first { $0.pathExtension == "DNG" }))
    }

    @Test func opensARAW() throws {
        let (folder, raw) = try demo()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = LibRawFile(raw), info = try file.info()
        #expect(info.model?.contains("Demo Camera") == true)
        #expect(info.iso == 200 && info.width == 600)
        let image = try file.developed()
        #expect(image.extent.width == 600)
        #expect(try file.developed(isHalfSize: true).extent.width == 300)
        // Both decoders see the same scene, apart from the contrast curve Apple adds.
        let filter = try #require(CIRAWFilter(imageURL: raw))
        filter.boostAmount = 0
        let apple = try #require(filter.outputImage)
        func average(_ image: CIImage) -> [Float] {
            color(image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)]), 0, 0)
        }
        let a = average(image), b = average(apple)
        #expect(abs(a[0] / a[1] - b[0] / b[1]) < 0.2 && abs(a[2] / a[1] - b[2] / b[1]) < 0.2)
    }

    @Test func damagedFilesAreHarmless() throws {
        let (folder, raw) = try demo()
        defer { try? FileManager.default.removeItem(at: folder) }
        let good = try Data(contentsOf: raw), broken = folder.appending(path: "broken.dng")
        #expect(throws: (any Error).self) { try LibRawFile(folder.appending(path: "missing.dng")).info() }
        var random = SystemRandomNumberGenerator()
        for _ in 0..<60 {
            var data = good
            for _ in 0..<12 { data[Int.random(in: 8..<700, using: &random)] = .random(in: 0...255, using: &random) }
            try data.write(to: broken)
            _ = try? LibRawFile(broken).info()
            _ = try? LibRawFile(broken).developed(isHalfSize: true)
            _ = LibRawFile(broken).preview(maxPixel: 512)
        }
        try good.prefix(good.count / 2).write(to: broken)
        _ = try? LibRawFile(broken).developed()
    }
}
