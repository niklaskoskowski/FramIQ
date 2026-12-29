import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An artificial shoot with known content: bursts, one blurred and one overexposed shot,
/// an exposure bracket, RAW + JPEG pairs and one broken file.
public enum DemoShoot {
    /// Names of files with a known role, for tests.
    public static let burst = ["DEMO0001", "DEMO0002", "DEMO0003", "DEMO0004"]
    public static let blurred = "DEMO0002"
    public static let overexposed = "DEMO0003"
    public static let bracket = ["DEMO0005", "DEMO0006", "DEMO0007"]
    public static let rawPair = "DEMO0008"
    public static let secondBurst = ["DEMO0009", "DEMO0010", "DEMO0011"]
    public static let single = "DEMO0012"
    public static let broken = "DEMO0013"

    public static func write(to folder: URL, width: Int = 2400) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func shot(_ name: String, _ scene: Scene, second: Double, shutter: Double = 1.0 / 250, stops: Double = 0, blur: Double = 0, raw: Bool = false) throws {
            let image = scene.image(width: width, stops: stops, blur: blur)
            let date = dateText(second)
            let subseconds = String(format: "%02d", Int((second * 100).rounded()) % 100)
            try writeJPEG(image, to: folder.appending(path: name + ".JPG"), date: date, subseconds: subseconds, shutter: shutter)
            if raw {
                let camera = DNGWriter.Camera(date: date, subseconds: subseconds, iso: 200, aperture: 4, shutter: shutter)
                try DNGWriter.data(from: scene.image(width: width, stops: stops, blur: blur), camera: camera)
                    .write(to: folder.appending(path: name + ".DNG"))
            }
        }
        let lake = Scene(seed: 1, sky: (0.35, 0.58, 0.85), ground: (0.16, 0.36, 0.25), sun: (0.72, 0.30))
        let dunes = Scene(seed: 7, sky: (0.93, 0.62, 0.42), ground: (0.55, 0.30, 0.20), sun: (0.30, 0.42))
        let night = Scene(seed: 23, sky: (0.10, 0.12, 0.28), ground: (0.05, 0.08, 0.13), sun: (0.60, 0.22))
        try shot(burst[0], lake, second: 0, raw: true)
        try shot(burst[1], lake.moved(0.004), second: 1.2, blur: 9)
        try shot(burst[2], lake.moved(0.008), second: 2.4, stops: 1.6)
        try shot(burst[3], lake.moved(0.012), second: 3.6)
        for (index, name) in bracket.enumerated() {
            let stops = Double(index - 1) * 2
            try shot(name, dunes, second: 600 + Double(index) * 0.5, shutter: [1.0 / 500, 1.0 / 125, 1.0 / 30][index], stops: stops)
        }
        try shot(rawPair, dunes.moved(0.3), second: 900, raw: true)
        for (index, name) in secondBurst.enumerated() {
            try shot(name, night.moved(Double(index) * 0.01), second: 7200 + Double(index) * 0.3, blur: index == 1 ? 0 : 4)
        }
        try shot(single, Scene(seed: 99, sky: (0.70, 0.76, 0.80), ground: (0.42, 0.45, 0.20), sun: (0.15, 0.15)), second: 7500)
        try Data("not a photo".utf8).write(to: folder.appending(path: broken + ".JPG"))
    }

    private static func dateText(_ second: Double) -> String {
        let s = Int(second)
        return String(format: "2026:06:20 %02d:%02d:%02d", 14 + s / 3600, s / 60 % 60, s % 60)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL, date: String, subseconds: String, shutter: Double) throws {
        let properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: date, kCGImagePropertyExifSubsecTimeOriginal: subseconds,
                kCGImagePropertyExifISOSpeedRatings: [200], kCGImagePropertyExifFNumber: 4,
                kCGImagePropertyExifExposureTime: shutter, kCGImagePropertyExifFocalLength: 35,
            ] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FramIQ", kCGImagePropertyTIFFModel: "Demo Camera"],
            // A made-up location, so tests can prove that exports drop it.
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 10.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 20.0, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any],
        ]
        guard let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
    }
}

struct Scene {
    typealias Color = (Double, Double, Double)
    var seed: UInt64
    var sky: Color
    var ground: Color
    var sun: (Double, Double)
    var shift = 0.0
    private static let context = CIContext()

    init(seed: UInt64, sky: Color, ground: Color, sun: (Double, Double)) { self.seed = seed; self.sky = sky; self.ground = ground; self.sun = sun }
    func moved(_ amount: Double) -> Scene { var copy = self; copy.shift = amount; return copy }

    func image(width: Int, stops: Double, blur: Double) -> CGImage {
        let height = width * 2 / 3, w = Double(width), h = Double(height)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        var random = Generator(state: seed)
        func color(_ c: Color, _ light: Double) -> CGColor {
            CGColor(srgbRed: min(c.0 * light, 1), green: min(c.1 * light, 1), blue: min(c.2 * light, 1), alpha: 1)
        }
        let gradient = CGGradient(colorsSpace: space, colors: [color(sky, 0.75), color(sky, 1.25)] as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.35), options: [.drawsAfterEndLocation])
        context.setFillColor(CGColor(srgbRed: 1, green: 0.95, blue: 0.82, alpha: 1))
        let radius = h * 0.05
        context.fillEllipse(in: CGRect(x: (sun.0 + shift) * w - radius, y: (1 - sun.1) * h - radius, width: 2 * radius, height: 2 * radius))

        for layer in 0..<4 {
            let depth = Double(layer) / 3, base = h * (0.52 - 0.15 * depth)
            let phase = random.next() * 6, frequency = 1.5 + random.next() * 2
            func ridge(_ x: Double) -> Double {
                base + h * 0.07 * sin((x / w - shift * (1 + depth)) * frequency * 3 + phase) + h * 0.02 * sin((x / w - shift * (1 + depth)) * 23 + phase * 2)
            }
            context.beginPath()
            context.move(to: .zero)
            for x in stride(from: 0, through: w, by: 8) { context.addLine(to: CGPoint(x: x, y: ridge(x))) }
            context.addLine(to: CGPoint(x: w, y: 0))
            context.setFillColor(color(ground, 1.7 - 0.8 * depth))
            context.fillPath()
            // Trees give the picture fine edges to measure sharpness on.
            for _ in 0..<(60 + layer * 60) {
                let x = (random.next() * 1.4 - 0.2 + shift * (1 + depth)) * w, size = h * (0.015 + 0.05 * depth) * (0.6 + random.next())
                let y = ridge(x) - random.next() * h * 0.12 * depth
                context.setFillColor(color(ground, (1.3 - 0.8 * depth) * (0.6 + 0.6 * random.next())))
                for step in 0..<3 {
                    let s = Double(step), half = size * (0.38 - 0.09 * s)
                    context.move(to: CGPoint(x: x - half, y: y + size * 0.28 * s))
                    context.addLine(to: CGPoint(x: x + half, y: y + size * 0.28 * s))
                    context.addLine(to: CGPoint(x: x, y: y + size * (0.28 * s + 0.5)))
                    context.fillPath()
                }
            }
        }
        let drawn = context.makeImage()!
        guard stops != 0 || blur > 0 else { return drawn }
        var image = CIImage(cgImage: drawn)
        let extent = image.extent
        if stops != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: stops]) }
        if blur > 0 { image = image.clampedToExtent().applyingGaussianBlur(sigma: blur * w / 2400) }
        return Self.context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: space)!
    }
}

/// Fixed random numbers, so every run draws the same pictures (SplitMix64).
private struct Generator {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}
