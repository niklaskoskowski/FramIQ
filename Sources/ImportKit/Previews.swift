import CoreGraphics
import Foundation
import FramIQCore
import ImageIO
import RAWFallback
import UniformTypeIdentifiers

public struct PreviewStore: Sendable {
    public enum Size: Int, Sendable, CaseIterable { case thumbnail = 400, preview = 2048 }
    /// Below this long edge an embedded preview is too small to judge sharpness.
    public static let minimumForAnalysis = 1600
    let folder: URL
    public init(folder: URL) { self.folder = folder }

    public func url(_ photoID: String, _ size: Size) -> URL {
        folder.appending(path: size == .thumbnail ? "\(photoID)-s.jpg" : "\(photoID).jpg")
    }

    public func write(_ image: CGImage, for photoID: String) throws {
        for size in Size.allCases {
            let options: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: 0.85, kCGImageDestinationImageMaxPixelSize: size.rawValue,
            ]
            guard let target = CGImageDestinationCreateWithURL(url(photoID, size) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw ImportError.cannotWritePreview
            }
            CGImageDestinationAddImage(target, image, options as CFDictionary)
            guard CGImageDestinationFinalize(target) else { throw ImportError.cannotWritePreview }
        }
    }

    public func load(_ photoID: String, _ size: Size) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url(photoID, size) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

public enum EmbeddedPreview {
    /// Upright preview of an image file, or the JPEG embedded in a RAW. Never develops a RAW.
    public static func load(_ url: URL, maxPixel: Int = PreviewStore.Size.preview.rawValue) -> CGImage? {
        fromMacOS(url, maxPixel) ?? (FileKind(url: url) == .raw ? LibRawFile(url).preview(maxPixel: maxPixel) : nil)
    }

    private static func fromMacOS(_ url: URL, _ maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let fromImage = FileKind(url: url) == .image ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            fromImage: FileKind(url: url) == .image,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary)
    }
}

public enum ImportError: LocalizedError {
    case unreadable, cannotWritePreview, checksumMismatch(String)
    public var errorDescription: String? {
        switch self {
        case .unreadable: "Die Datei ist beschädigt oder wird nicht unterstützt."
        case .cannotWritePreview: "Die Vorschau konnte nicht gespeichert werden."
        case .checksumMismatch(let name): "Die Kopie von „\(name)“ stimmt nicht mit dem Original überein."
        }
    }
}
