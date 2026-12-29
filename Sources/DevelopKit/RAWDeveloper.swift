import CoreImage
import Foundation
import FramIQCore
import LensKit
import RAWFallback

public struct DevelopedImage: @unchecked Sendable {
    // CIImage is immutable; the SDK just does not say so.
    public let image: CIImage
    /// Which path opened the file, for example "Apple RAW 8", "LibRaw" or "JPEG".
    public let decoder: String
    /// The picture as the lens drew it. `nil` if nothing was corrected.
    public let uncorrected: CIImage?
    public let lens: LensCorrection.Source?
    /// Color temperature the camera chose, in kelvin. Only known for RAWs opened by Apple.
    public var temperature: Double?

    public init(image: CIImage, decoder: String, uncorrected: CIImage? = nil, lens: LensCorrection.Source? = nil, temperature: Double? = nil) {
        self.temperature = temperature
        self.image = image; self.decoder = decoder; self.uncorrected = uncorrected; self.lens = lens
    }

    public func mapped(_ change: (CIImage) -> CIImage) -> DevelopedImage {
        DevelopedImage(image: change(image), decoder: decoder, uncorrected: uncorrected.map(change), lens: lens, temperature: temperature)
    }
}

public enum DevelopError: LocalizedError {
    case unsupported
    public var errorDescription: String? { "Das Bild kann nicht geöffnet werden." }
}

public enum RAWDeveloper {
    public static let jpegDecoder = "JPEG"
    /// Without the version, so an update of the library keeps the photos that were opened with it.
    public static let libRawDecoder = "LibRaw"

    /// Tries every decoder for this very file, best first: the pinned version, then the newest Apple
    /// version (RAW 9 from macOS 27, RAW 8 on macOS 26), older versions, LibRaw, and finally the camera JPEG.
    /// - Parameter flat: leaves out Apple's contrast curve, which log LUTs require.
    public static func open(raw: URL?, jpeg: URL?, pinned: String? = nil, longEdge: Double? = nil, flat: Bool = false) throws -> DevelopedImage {
        if pinned != jpegDecoder, let raw {
            let apple = pinned == libRawDecoder ? nil : openWithApple(raw, pinned: pinned, longEdge: longEdge, flat: flat)
            if let apple, !apple.isBlank { return apple.developed }
            if let other = openWithLibRaw(raw, longEdge: longEdge), apple == nil || !isBlank(other.image) { return other }
            // Blank with every decoder: the photo really is, for example with the lens cap on.
            if let apple { return apple.developed }
        }
        if let jpeg, let image = CIImage(contentsOf: jpeg, options: [.applyOrientationProperty: true]), !image.extent.isEmpty {
            return DevelopedImage(image: atOrigin(scaled(image, to: longEdge)), decoder: jpegDecoder)
        }
        throw DevelopError.unsupported
    }

    private static func openWithApple(_ raw: URL, pinned: String?, longEdge: Double?, flat: Bool) -> (developed: DevelopedImage, isBlank: Bool)? {
        guard let filter = CIRAWFilter(imageURL: raw) else { return nil }
        func label(_ version: CIRAWDecoderVersion) -> String { "Apple RAW \(version.rawValue)" }
        let versions = filter.supportedDecoderVersions
            .sorted { $0.rawValue.localizedStandardCompare($1.rawValue) == .orderedDescending }
        var blank: DevelopedImage?
        for version in versions.filter({ label($0) == pinned }) + versions.filter({ label($0) != pinned }) {
            filter.decoderVersion = version
            if flat { filter.boostAmount = 0 }
            let native = max(filter.nativeSize.width, filter.nativeSize.height)
            if let longEdge, native > longEdge { filter.scaleFactor = Float(longEdge / native) }
            let isCorrectedByApple = filter.isLensCorrectionSupported
            if isCorrectedByApple { filter.isLensCorrectionEnabled = true }
            guard let image = filter.outputImage, !image.extent.isEmpty, !image.extent.isInfinite else { continue }
            var developed: DevelopedImage
            if isCorrectedByApple {
                filter.isLensCorrectionEnabled = false
                developed = DevelopedImage(image: atOrigin(image), decoder: label(version), uncorrected: filter.outputImage.map(atOrigin), lens: .file)
            } else {
                developed = corrected(atOrigin(image), raw, decoder: label(version))
            }
            developed.temperature = filter.neutralTemperature > 0 ? Double(filter.neutralTemperature) : nil
            // A decoder can fail without an error and return one flat color (seen with RAW 9 on a virtual Mac).
            // The pinned decoder has already proven itself for this photo.
            if label(version) == pinned || !isBlank(developed.uncorrected ?? developed.image) { return (developed, false) }
            blank = blank ?? developed
        }
        return blank.map { ($0, true) }
    }

    private static func openWithLibRaw(_ raw: URL, longEdge: Double?) -> DevelopedImage? {
        let file = LibRawFile(raw)
        guard let info = try? file.info(),
              let image = try? file.developed(isHalfSize: longEdge.map { Double(max(info.width, info.height)) / 2 >= $0 } ?? false) else { return nil }
        return corrected(atOrigin(scaled(image, to: longEdge)), raw, decoder: libRawDecoder)
    }

    private static func corrected(_ image: CIImage, _ raw: URL, decoder: String) -> DevelopedImage {
        guard let correction = LensCorrection.find(for: raw, width: image.extent.width, height: image.extent.height) else {
            return DevelopedImage(image: image, decoder: decoder)
        }
        return DevelopedImage(image: correction.apply(to: image), decoder: decoder, uncorrected: image, lens: correction.source)
    }

    private static func scaled(_ image: CIImage, to longEdge: Double?) -> CIImage {
        let scale = longEdge.map { min(1, $0 / max(image.extent.width, image.extent.height)) } ?? 1
        return scale < 1 ? image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale]) : image
    }

    static func isBlank(_ image: CIImage) -> Bool {
        let scale = 48 / max(image.extent.width, image.extent.height)
        guard let small = Renderer.cgImage(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))), small.width > 4, small.height > 4,
              let data = small.dataProvider?.data as Data? else { return false }
        var low: [UInt8] = [255, 255, 255], high: [UInt8] = [0, 0, 0]
        // Leave out the border, which scaling blends with transparency.
        for y in 2..<(small.height - 2) {
            for x in 2..<(small.width - 2) {
                for channel in 0..<3 {
                    let value = data[y * small.bytesPerRow + x * 4 + channel]
                    low[channel] = min(low[channel], value)
                    high[channel] = max(high[channel], value)
                }
            }
        }
        return zip(high, low).allSatisfy { $0 - $1 <= 2 }
    }

    private static func atOrigin(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }
}
