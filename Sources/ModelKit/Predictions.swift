import CoreGraphics
import CoreImage
import CoreML
import CoreVideo
import Foundation

/// Keeps a model ready while it is used, and lets go of its memory a minute later.
private final class Holder: @unchecked Sendable {
    private let lock = NSLock(), model: LocalModel
    private var opened: MLModel?
    private var uses = 0
    init(_ model: LocalModel) { self.model = model }

    /// One prediction at a time: large models need several hundred megabytes.
    func predict(_ inputs: [String: CVPixelBuffer]) -> CVPixelBuffer? {
        lock.withLock {
            guard model.isInstalled else { return nil }
            if opened == nil { opened = try? model.open() }
            guard let opened, let provider = try? MLDictionaryFeatureProvider(dictionary: inputs.mapValues { MLFeatureValue(pixelBuffer: $0) }), let result = try? opened.prediction(from: provider) else { return nil }
            uses += 1
            let use = uses
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 60) { [weak self] in self?.lock.withLock { if self?.uses == use { self?.opened = nil } } }
            return result.featureNames.lazy.compactMap { result.featureValue(for: $0)?.imageBufferValue }.first
        }
    }
}

private func buffer(_ image: CGImage, size: Int, isGray: Bool) -> CVPixelBuffer? {
    var created: CVPixelBuffer?
    CVPixelBufferCreate(nil, size, size, isGray ? kCVPixelFormatType_OneComponent8 : kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &created)
    guard let buffer = created else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: size, height: size, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: isGray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: isGray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    context.interpolationQuality = isGray ? .none : .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    return buffer
}

private let plain = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

public enum Imagination {
    private static let holder = Holder(.inpainting)
    /// Whether the model is on this Mac.
    public static var isAvailable: Bool { LocalModel.inpainting.isInstalled }

    /// Part of a photo as it could look without what lies in the white area of the mask. 800 × 800 pixels.
    public static func fill(_ part: CGImage, hole: CGImage) -> CGImage? {
        guard let image = buffer(part, size: 800, isGray: false), let mask = buffer(hole, size: 800, isGray: true), let output = holder.predict(["image": image, "mask": mask]) else { return nil }
        let result = CIImage(cvPixelBuffer: output, options: [.colorSpace: NSNull()])
        return plain.createCGImage(result, from: result.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }
}

public enum SkyFinder {
    private static let holder = Holder(.sky)

    /// White where the sky is, with edges that follow the photo. `nil` if there is none.
    public static func mask(for photo: CGImage) -> CGImage? {
        guard let image = buffer(photo, size: 384, isGray: false), let output = holder.predict(["image": image]) else { return nil }
        let long = Double(max(photo.width, photo.height)), scale = min(1, 1536 / long)
        let guide = CIImage(cgImage: photo, options: [.colorSpace: NSNull()]).transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        let area = CGRect(x: 0, y: 0, width: (Double(photo.width) * scale).rounded(.down), height: (Double(photo.height) * scale).rounded(.down))
        let coarse = CIImage(cvPixelBuffer: output, options: [.colorSpace: NSNull()])
        let large = coarse.clampedToExtent().transformed(by: CGAffineTransform(scaleX: area.width / 384, y: area.height / 384)).cropped(to: area)
        // The model only knows 384 pixels. The photo itself shows where leaves and roofs begin.
        // This filter returns nothing for endless pictures.
        let fine = large.applyingFilter("CIGuidedFilter", parameters: ["inputGuideImage": guide.cropped(to: area), "inputRadius": 12, "inputEpsilon": 0.0008]).cropped(to: area)
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 1.4, y: 0, z: 0), "inputGVector": CIVector(x: 1.4, y: 0, z: 0), "inputBVector": CIVector(x: 1.4, y: 0, z: 0), "inputBiasVector": CIVector(x: -0.2, y: -0.2, z: -0.2, w: 0)])
            .applyingFilter("CIColorClamp")
        // One channel is written directly: `createCGImage` offers no gray picture without color management.
        let width = Int(area.width), height = Int(area.height)
        var data = [UInt8](repeating: 0, count: width * height)
        plain.render(fine, toBitmap: &data, rowBytes: width, bounds: area, format: .R8, colorSpace: nil)
        guard let provider = CGDataProvider(data: Data(data) as CFData),
              let mask = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return share(of: mask) > 0.01 ? mask : nil
    }

    static func share(of mask: CGImage) -> Double {
        let side = 64
        var data = [UInt8](repeating: 0, count: side * side)
        data.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .draw(mask, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return Double(data.count { $0 > 127 }) / Double(data.count)
    }
}
