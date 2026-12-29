import CoreImage
import CoreImage.CIFilterBuiltins
import FramIQCore
import Metal
import simd

public enum Renderer {
    public static let context: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: true,
        ]
        guard let device = MTLCreateSystemDefaultDevice() else { return CIContext(options: options) }
        return CIContext(mtlDevice: device, options: options)
    }()

    /// Order: RAW → noise and sharpness → framing → exposure and white balance → camera look → sliders → LUT → subject and background → painted areas → vignette and grain.
    /// - Parameter mask: white where the subject is, any size.
    public static func render(_ base: CIImage, _ a: Adjustments, look: CameraLook? = nil, lut: PreparedLUT? = nil, mask: CIImage? = nil, applyCrop: Bool = true) -> CIImage {
        var image = frame(Detail.apply(to: base, sharpening: a.sharpening, noiseReduction: a.noiseReduction), a, applyCrop: applyCrop)
        let extent = image.extent
        image = exposed(image, a)
        if a.useCameraLook, let look, look.isReliable { image = look.cube.apply(to: image, in: displayP3) }
        image = toned(image, a)
        if let lut { image = lut.apply(to: image, strength: a.lutStrength) }
        if a.needsMask, let mask, !mask.extent.isEmpty {
            let fitted = mask.transformed(by: CGAffineTransform(scaleX: base.extent.width / mask.extent.width, y: base.extent.height / mask.extent.height))
            image = separated(image, a, mask: frame(fitted, a, applyCrop: applyCrop), extent: extent)
        }
        for brush in a.brushes where brush.hasEffect {
            guard let mask = Self.mask(of: brush, for: base, a, applyCrop: applyCrop) else { continue }
            var own = Adjustments()
            (own.exposure, own.temperature, own.contrast, own.saturation) = (brush.exposure, brush.temperature, brush.contrast, brush.saturation)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = toned(exposed(image, own), own)
            blend.backgroundImage = image
            blend.maskImage = mask
            image = blend.outputImage ?? image
        }
        if a.vignette != 0 {
            let vignette = CIFilter.vignetteEffect()
            vignette.inputImage = image
            vignette.center = CGPoint(x: extent.midX, y: extent.midY)
            vignette.radius = Float(hypot(extent.width, extent.height) / 2)
            vignette.intensity = Float(a.vignette / 100)
            vignette.falloff = 0.5
            image = vignette.outputImage ?? image
        }
        if a.grain > 0 { image = grained(image, amount: a.grain / 100, extent: extent) }
        return image.cropped(to: extent)
    }

    private static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    private static func exposed(_ image: CIImage, _ a: Adjustments) -> CIImage {
        guard a.exposure != 0 || a.temperature != 0 || a.tint != 0 else { return image }
        let gain = LinearGain(a)
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: gain.red, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: gain.green, z: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: gain.blue),
        ])
    }

    private static func toned(_ image: CIImage, _ a: Adjustments) -> CIImage {
        let transform = ColorTransform(a)
        return transform.isIdentity ? image : ColorCube.cached(transform).apply(to: image, in: displayP3)
    }

    /// White where a painted area applies, framed like the finished picture.
    private static func mask(of brush: BrushMask, for base: CIImage, _ a: Adjustments, applyCrop: Bool) -> CIImage? {
        guard let painted = BrushRaster.image(for: brush.strokes, width: base.extent.width, height: base.extent.height) else { return nil }
        var mask = CIImage(cgImage: painted, options: [.colorSpace: NSNull()])
        if brush.isInverted {
            mask = mask.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: -1, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: -1, z: 0),
                                                                     "inputBVector": CIVector(x: 0, y: 0, z: -1), "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)])
        }
        return frame(mask.transformed(by: CGAffineTransform(scaleX: base.extent.width / mask.extent.width, y: base.extent.height / mask.extent.height)), a, applyCrop: applyCrop)
    }

    /// Tints a painted area red, to see where it is.
    public static func showing(_ brush: BrushMask, on image: CIImage, base: CIImage, _ a: Adjustments, applyCrop: Bool = true) -> CIImage {
        guard let mask = mask(of: brush, for: base, a, applyCrop: applyCrop) else { return image }
        let blend = CIFilter.blendWithMask()
        let red = CIImage(color: CIColor(red: 0.9, green: 0.05, blue: 0.05, alpha: 0.5)).cropped(to: image.extent)
        blend.inputImage = red.composited(over: image)
        blend.backgroundImage = image
        blend.maskImage = mask
        return blend.outputImage ?? image
    }

    /// Paints areas without detail: red where a channel is fully bright, blue where one is fully dark.
    public static func showingClipping(_ image: CIImage) -> CIImage { Detail.clipping(image) }

    private static func separated(_ image: CIImage, _ a: Adjustments, mask: CIImage, extent: CGRect) -> CIImage {
        func brightened(_ image: CIImage, _ stops: Double) -> CIImage {
            stops == 0 ? image : image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: stops])
        }
        var background = image
        if a.backgroundBlur > 0 {
            // Cut the subject out first, otherwise its colors bleed into the background as a halo.
            let hole = CIFilter.blendWithMask()
            hole.inputImage = CIImage.empty()
            hole.backgroundImage = image
            hole.maskImage = mask
            let radius = a.backgroundBlur / 100 * max(extent.width, extent.height) * 0.012
            background = (hole.outputImage ?? image).clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
                // Opaque again: spreads the surrounding colors into the hole.
                .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
                .cropped(to: extent)
        }
        if a.backgroundSaturation != 0 {
            background = background.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 + a.backgroundSaturation / 100])
        }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = brightened(image, a.subjectExposure)
        blend.backgroundImage = brightened(background, a.backgroundExposure)
        blend.maskImage = mask
        return blend.outputImage ?? image
    }

    static func frame(_ image: CIImage, _ a: Adjustments, applyCrop: Bool) -> CIImage {
        var image = image
        if a.isTurned {
            image = image.oriented([.up, .right, .down, .left][a.quarterTurns])
            if a.isMirrored { image = image.oriented(.upMirrored) }
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        }
        let e = image.extent
        if a.straighten != 0 {
            let angle = -a.straighten * .pi / 180
            // Enlarge just enough that no empty corners appear.
            let zoom = cos(abs(angle)) + sin(abs(angle)) * max(e.width / e.height, e.height / e.width)
            image = image.clampedToExtent().transformed(by: CGAffineTransform(translationX: e.midX, y: e.midY)
                .rotated(by: angle).scaledBy(x: zoom, y: zoom).translatedBy(x: -e.midX, y: -e.midY)).cropped(to: e)
        }
        guard applyCrop, a.crop != .full else { return image }
        let rect = CGRect(x: e.width * a.crop.x, y: e.height * (1 - a.crop.y - a.crop.height),
                          width: e.width * a.crop.width, height: e.height * a.crop.height).integral.intersection(e)
        guard !rect.isEmpty else { return image }
        return image.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    private static func grained(_ image: CIImage, amount: Double, extent: CGRect) -> CIImage {
        // Grain size follows the picture, so preview and export look alike.
        let size = max(1, max(extent.width, extent.height) / 2400)
        guard let noise = CIFilter.randomGenerator().outputImage?
            .transformed(by: CGAffineTransform(scaleX: size, y: size))
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: amount * 0.25, y: 0, z: 0), "inputGVector": CIVector(x: amount * 0.25, y: 0, z: 0),
                "inputBVector": CIVector(x: amount * 0.25, y: 0, z: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0.5 - amount * 0.125, y: 0.5 - amount * 0.125, z: 0.5 - amount * 0.125, w: 1),
            ]).cropped(to: extent) else { return image }
        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = noise
        blend.backgroundImage = image
        return blend.outputImage ?? image
    }

    public static func cgImage(_ image: CIImage, space: CGColorSpace = CGColorSpace(name: CGColorSpace.displayP3)!, deep: Bool = false) -> CGImage? {
        context.createCGImage(image, from: image.extent, format: deep ? .RGBA16 : .RGBA8, colorSpace: space)
    }

    /// The color part of an edit as a LUT for sRGB images. Framing, vignette and grain do not fit into a LUT.
    public static func lut(from a: Adjustments, look: CameraLook? = nil, lut: ColorCube? = nil, size: Int = 33) -> ColorCube {
        let gain = LinearGain(a), transform = ColorTransform(a)
        return ColorCube(size: size) { input in
            let linear = ColorMath.decode(input) * RGB(gain.red, gain.green, gain.blue)
            var color = ColorMath.encode(ColorMath.clamp(ColorMath.sRGBToP3 * linear))
            if a.useCameraLook, let look, look.isReliable { color = look.cube.sample(color) }
            color = transform(color)
            let output = ColorMath.encode(ColorMath.clamp(ColorMath.p3ToSRGB * ColorMath.decode(color)))
            guard let lut else { return output }
            return simd_mix(output, lut.sample(output), RGB(repeating: a.lutStrength / 100))
        }
    }
}

public struct Histogram: Sendable, Equatable {
    public static let bins = 64
    public var red = [Double](repeating: 0, count: bins)
    public var green = [Double](repeating: 0, count: bins)
    public var blue = [Double](repeating: 0, count: bins)
    /// Share of pixels where at least one channel is fully bright or dark.
    public var clippedHighlights = 0.0
    public var clippedShadows = 0.0

    public init?(_ image: CIImage) {
        let scale = min(1, 320 / max(image.extent.width, image.extent.height))
        guard let small = Renderer.cgImage(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)), space: CGColorSpace(name: CGColorSpace.sRGB)!),
              let data = small.dataProvider?.data as Data? else { return nil }
        var count = 0.0
        for y in 0..<small.height {
            for x in 0..<small.width {
                let i = y * small.bytesPerRow + x * 4
                let r = Int(data[i]), g = Int(data[i + 1]), b = Int(data[i + 2])
                red[r / 4] += 1; green[g / 4] += 1; blue[b / 4] += 1
                if max(r, g, b) >= 254 { clippedHighlights += 1 }
                if min(r, g, b) <= 1 { clippedShadows += 1 }
                count += 1
            }
        }
        let peak = max((red + green + blue).max() ?? 1, 1)
        red = red.map { $0 / peak }; green = green.map { $0 / peak }; blue = blue.map { $0 / peak }
        clippedHighlights /= count; clippedShadows /= count
    }
}
