import CoreImage
import Foundation
import FramIQCore

public struct DevelopedImage: @unchecked Sendable {
    // CIImage is immutable; the SDK just does not say so.
    public let image: CIImage
    /// Which path opened the file, for example "Apple RAW 8" or "JPEG".
    public let decoder: String
}

public enum DevelopError: LocalizedError {
    case unsupported
    public var errorDescription: String? { "Das Bild kann nicht geöffnet werden." }
}

public enum RAWDeveloper {
    public static let jpegDecoder = "JPEG"

    /// Tries every decoder for this very file, best first: the pinned version, then the newest Apple
    /// version (RAW 9 from macOS 27, RAW 8 on macOS 26), older versions, and finally the camera JPEG.
    /// - Parameter flat: leaves out Apple's contrast curve, which log LUTs require.
    public static func open(raw: URL?, jpeg: URL?, pinned: String? = nil, longEdge: Double? = nil, flat: Bool = false) throws -> DevelopedImage {
        if pinned != jpegDecoder, let raw, let filter = CIRAWFilter(imageURL: raw) {
            func label(_ version: CIRAWDecoderVersion) -> String { "Apple RAW \(version.rawValue)" }
            let versions = filter.supportedDecoderVersions
                .sorted { $0.rawValue.localizedStandardCompare($1.rawValue) == .orderedDescending }
            for version in versions.filter({ label($0) == pinned }) + versions.filter({ label($0) != pinned }) {
                filter.decoderVersion = version
                if flat { filter.boostAmount = 0 }
                let native = max(filter.nativeSize.width, filter.nativeSize.height)
                if let longEdge, native > longEdge { filter.scaleFactor = Float(longEdge / native) }
                if let image = filter.outputImage, !image.extent.isEmpty, !image.extent.isInfinite {
                    return DevelopedImage(image: atOrigin(image), decoder: label(version))
                }
            }
        }
        if let jpeg, let image = CIImage(contentsOf: jpeg, options: [.applyOrientationProperty: true]), !image.extent.isEmpty {
            let scale = longEdge.map { min(1, $0 / max(image.extent.width, image.extent.height)) } ?? 1
            let scaled = scale < 1 ? image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale]) : image
            return DevelopedImage(image: atOrigin(scaled), decoder: jpegDecoder)
        }
        throw DevelopError.unsupported
    }

    private static func atOrigin(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }
}
