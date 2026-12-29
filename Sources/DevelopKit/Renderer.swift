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

    /// Order: RAW → noise and sharpness → framing → exposure and white balance → camera look → sliders → LUT → subject and background → sky → painted areas → vignette and grain.
    /// - Parameter mask: white where the subject is, any size.
    /// - Parameter sky: white where the sky is, any size.
    /// - Parameter backdrop: picture for behind the subject, any size.
    public static func render(_ base: CIImage, _ a: Adjustments, look: CameraLook? = nil, lut: PreparedLUT? = nil, mask: CIImage? = nil, sky: CIImage? = nil, backdrop: CIImage? = nil, applyCrop: Bool = true) -> CIImage {
        var image = frame(Detail.apply(to: base, sharpening: a.sharpening, noiseReduction: a.noiseReduction), a, applyCrop: applyCrop)
        let extent = image.extent
        image = exposed(image, a)
        if a.useCameraLook, let look, look.isReliable { image = look.cube.apply(to: image, in: displayP3) }
        image = toned(image, a)
        if let lut { image = lut.apply(to: image, strength: a.lutStrength) }
        if a.needsMask, let mask, !mask.extent.isEmpty {
            let fitted = mask.transformed(by: CGAffineTransform(scaleX: base.extent.width / mask.extent.width, y: base.extent.height / mask.extent.height))
            let new = a.backdrop.map { self.backdrop($0, picture: backdrop, for: base.extent.size, a, applyCrop: applyCrop) }
            image = separated(image, a, mask: frame(fitted, a, applyCrop: applyCrop), backdrop: new, unit: max(base.extent.width, base.extent.height), extent: extent)
        }
        func change(where mask: CIImage, _ exposure: Double, _ contrast: Double, _ temperature: Double, _ saturation: Double) {
            var own = Adjustments()
            (own.exposure, own.temperature, own.contrast, own.saturation) = (exposure, temperature, contrast, saturation)
            let blend = CIFilter.blendWithMask()
            blend.inputImage = toned(exposed(image, own), own)
            blend.backgroundImage = image
            blend.maskImage = mask
            image = blend.outputImage ?? image
        }
        if a.needsSky, let sky, !sky.extent.isEmpty {
            let fitted = sky.transformed(by: CGAffineTransform(scaleX: base.extent.width / sky.extent.width, y: base.extent.height / sky.extent.height))
            change(where: frame(fitted, a, applyCrop: applyCrop), a.skyExposure, a.skyContrast, a.skyTemperature, a.skySaturation)
        }
        for brush in a.brushes where brush.hasEffect {
            guard let mask = Self.mask(of: brush, for: base, a, applyCrop: applyCrop) else { continue }
            change(where: mask, brush.exposure, brush.contrast, brush.temperature, brush.saturation)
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

    /// The new background fills the uncropped photo, so it does not move while the crop changes.
    private static func backdrop(_ backdrop: Backdrop, picture: CIImage?, for size: CGSize, _ a: Adjustments, applyCrop: Bool) -> CIImage {
        let area = a.isOnItsSide ? CGRect(x: 0, y: 0, width: size.height, height: size.width) : CGRect(origin: .zero, size: size)
        var filled = CIImage(color: CIColor(red: backdrop.red, green: backdrop.green, blue: backdrop.blue, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) ?? .gray).cropped(to: area)
        if let picture, backdrop.image != nil, !picture.extent.isEmpty {
            let scale = max(area.width / picture.extent.width, area.height / picture.extent.height)
            let large = picture.clampedToExtent().transformed(by: CGAffineTransform(translationX: area.midX, y: area.midY).scaledBy(x: scale, y: scale)
                .translatedBy(x: -picture.extent.midX, y: -picture.extent.midY))
            filled = large.cropped(to: area)
        }
        var crop = Adjustments()
        crop.crop = a.crop
        return frame(filled, crop, applyCrop: applyCrop)
    }

    /// Soft edges like hair still show the old background. Takes its color out of them, so no fringe remains.
    private static func cleaned(_ image: CIImage, mask: CIImage, unit: Double, extent: CGRect) -> CIImage {
        let hole = CIFilter.blendWithMask()
        hole.inputImage = CIImage.empty()
        hole.backgroundImage = image
        hole.maskImage = mask
        let old = (hole.outputImage ?? image).clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: unit * 0.004])
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).cropped(to: extent)
        return Detail.withoutFringe(image, old: old, mask: mask)
    }

    /// The mask is smaller than the photo. Smooths its steps and moves the edge slightly into the subject, where nothing of the old background shows.
    private static func tightened(_ mask: CIImage, unit: Double, extent: CGRect) -> CIImage {
        mask.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: unit * 0.0009]).cropped(to: extent)
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1.7, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: 1.7, z: 0), "inputBVector": CIVector(x: 0, y: 0, z: 1.7),
                                                          "inputBiasVector": CIVector(x: -0.65, y: -0.65, z: -0.65, w: 0)])
            .applyingFilter("CIColorClamp")
    }

    /// The outline of the subject, soft and moved down to the right, darkens the new background.
    private static func shaded(_ background: CIImage, mask: CIImage, strength: Double, unit: Double, extent: CGRect) -> CIImage {
        guard strength > 0 else { return background }
        // At the border of the photo the subject continues outside of it.
        let outline = mask.clampedToExtent().transformed(by: CGAffineTransform(translationX: unit * 0.012, y: -unit * 0.012))
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: unit * 0.018]).cropped(to: extent)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = background.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -1.8 * strength / 100])
        blend.backgroundImage = background
        blend.maskImage = outline
        return blend.outputImage ?? background
    }

    private static func separated(_ image: CIImage, _ a: Adjustments, mask: CIImage, backdrop: CIImage?, unit: Double, extent: CGRect) -> CIImage {
        func brightened(_ image: CIImage, _ stops: Double) -> CIImage {
            stops == 0 ? image : image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: stops])
        }
        let mask = backdrop == nil ? mask : tightened(mask, unit: unit, extent: extent)
        var background = backdrop ?? image
        if backdrop != nil, a.backgroundBlur > 0 {
            background = background.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: a.backgroundBlur / 100 * unit * 0.012]).cropped(to: extent)
        } else if a.backgroundBlur > 0 {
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
        background = brightened(background, a.backgroundExposure)
        if let backdrop = a.backdrop { background = shaded(background, mask: mask, strength: backdrop.shadow, unit: unit, extent: extent) }
        let blend = CIFilter.blendWithMask()
        blend.inputImage = brightened(backdrop == nil ? image : cleaned(image, mask: mask, unit: unit, extent: extent), a.subjectExposure)
        blend.backgroundImage = background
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
