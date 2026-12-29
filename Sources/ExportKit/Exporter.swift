import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import DevelopKit
import Foundation
import FramIQCore
import ImageIO
import UniformTypeIdentifiers

public struct ExportSettings: Codable, Sendable, Hashable {
    public enum Format: String, Codable, Sendable, CaseIterable, Identifiable {
        case jpeg, heif, tiff
        public var id: String { rawValue }
        var type: UTType { switch self { case .jpeg: .jpeg; case .heif: .heic; case .tiff: .tiff } }
        public var fileExtension: String { switch self { case .jpeg: "jpg"; case .heif: "heic"; case .tiff: "tif" } }
    }
    public enum Space: String, Codable, Sendable, CaseIterable, Identifiable {
        case sRGB, displayP3
        public var id: String { rawValue }
        var colorSpace: CGColorSpace { CGColorSpace(name: self == .sRGB ? CGColorSpace.sRGB : CGColorSpace.displayP3)! }
    }
    public enum Metadata: String, Codable, Sendable, CaseIterable, Identifiable {
        case withoutLocation, all, none
        public var id: String { rawValue }
    }

    public var format = Format.jpeg
    public var space = Space.sRGB
    public var quality = 0.9
    /// Pixels; `nil` keeps the full size.
    public var longEdge: Int?
    public var sharpening = 0.0
    public var watermark = ""
    /// `{name}`, `{nr}` and `{datum}` are replaced.
    public var fileName = "{name}"
    public var metadata = Metadata.withoutLocation
    public var socialCrops: Set<SocialCrop> = []
    /// Writes caption and keywords into the file. Optional, so settings from older versions stay readable.
    public var writesCaptions: Bool?
    public init() {}

    public func name(for photo: Photo, number: Int) -> String {
        let day = photo.capturedAt.map { $0.formatted(.iso8601.year().month().day()) } ?? "ohne-datum"
        let name = fileName.replacing("{name}", with: photo.baseName).replacing("{nr}", with: String(format: "%04d", number))
            .replacing("{datum}", with: day)
            // Names must not lead into other folders.
            .replacing("/", with: "-").replacing(":", with: "-").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return name.isEmpty ? photo.baseName : name
    }
}

public enum ExportError: LocalizedError {
    case cannotRender, cannotWrite
    public var errorDescription: String? {
        switch self {
        case .cannotRender: "Das Bild konnte nicht berechnet werden."
        case .cannotWrite: "Die Datei konnte nicht geschrieben werden."
        }
    }
}

public enum Exporter {
    /// Writes one finished image. Existing files are kept; the new one gets a number.
    @discardableResult
    public static func write(_ image: CIImage, original: URL?, name: String, to folder: URL, settings: ExportSettings, caption: Caption? = nil) throws -> URL {
        var image = image
        if let longEdge = settings.longEdge {
            let scale = Double(longEdge) / max(image.extent.width, image.extent.height)
            if scale < 1 { image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale]) }
        }
        if settings.sharpening > 0 {
            let extent = image.extent
            image = image.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
                kCIInputSharpnessKey: settings.sharpening / 100, kCIInputRadiusKey: 1.2,
            ]).cropped(to: extent)
        }
        if !settings.watermark.isEmpty { image = watermarked(image, settings.watermark) }
        image = image.cropped(to: image.extent.insetBy(dx: 0.01, dy: 0.01).integral.intersection(image.extent.integral))
        guard let pixels = Renderer.cgImage(image, space: settings.space.colorSpace, deep: settings.format == .tiff) else { throw ExportError.cannotRender }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let partial = folder.appending(path: ".\(UUID().uuidString).partial")
        guard let target = CGImageDestinationCreateWithURL(partial as CFURL, settings.format.type.identifier as CFString, 1, nil) else { throw ExportError.cannotWrite }
        var properties = metadata(of: original, mode: settings.metadata)
        if let caption, !caption.isEmpty { add(caption, to: &properties) }
        properties[kCGImageDestinationLossyCompressionQuality] = settings.quality
        CGImageDestinationAddImage(target, pixels, properties as CFDictionary)
        guard CGImageDestinationFinalize(target) else {
            try? FileManager.default.removeItem(at: partial)
            throw ExportError.cannotWrite
        }
        return try moveWithoutOverwriting(partial, to: folder, name: name, fileExtension: settings.format.fileExtension)
    }

    private static func add(_ caption: Caption, to properties: inout [CFString: Any]) {
        var iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:], tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        if !caption.text.isEmpty { iptc[kCGImagePropertyIPTCCaptionAbstract] = caption.text; tiff[kCGImagePropertyTIFFImageDescription] = caption.text }
        if !caption.keywords.isEmpty { iptc[kCGImagePropertyIPTCKeywords] = caption.keywords }
        properties[kCGImagePropertyIPTCDictionary] = iptc
        properties[kCGImagePropertyTIFFDictionary] = tiff
    }

    /// `moveItem` fails when the target exists, so parallel exports cannot overwrite each other.
    private static func moveWithoutOverwriting(_ partial: URL, to folder: URL, name: String, fileExtension: String) throws -> URL {
        for number in 1... {
            let target = folder.appending(path: name + (number == 1 ? "" : "-\(number)") + ".\(fileExtension)")
            do {
                try FileManager.default.moveItem(at: partial, to: target)
                return target
            } catch CocoaError.fileWriteFileExists { continue } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
        }
        throw ExportError.cannotWrite
    }

    static func metadata(of original: URL?, mode: ExportSettings.Metadata) -> [CFString: Any] {
        guard mode != .none, let original, let source = CGImageSourceCreateWithURL(original as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [:] }
        // An allow list: maker notes and unknown blocks may hold serial numbers or a location.
        var kept: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyTIFFDictionary, kCGImagePropertyIPTCDictionary] { kept[key] = all[key] }
        if mode == .all { kept[kCGImagePropertyGPSDictionary] = all[kCGImagePropertyGPSDictionary] }
        else if var iptc = kept[kCGImagePropertyIPTCDictionary] as? [CFString: Any] {
            for key in [kCGImagePropertyIPTCCity, kCGImagePropertyIPTCSubLocation, kCGImagePropertyIPTCProvinceState,
                        kCGImagePropertyIPTCCountryPrimaryLocationCode, kCGImagePropertyIPTCCountryPrimaryLocationName] { iptc[key] = nil }
            kept[kCGImagePropertyIPTCDictionary] = iptc
        }
        // Pixels are already upright.
        if var tiff = kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            kept[kCGImagePropertyTIFFDictionary] = tiff
        }
        kept[kCGImagePropertyOrientation] = 1
        return kept
    }

    /// - Parameter isLarge: across the middle, where it cannot be cropped away.
    public static func watermarked(_ image: CIImage, _ text: String, isLarge: Bool = false) -> CIImage {
        let edge = min(image.extent.width, image.extent.height)
        let filter = CIFilter.attributedTextImageGenerator()
        filter.text = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateUIFontForLanguage(.system, edge * (isLarge ? 0.09 : 0.03), nil) as Any,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: isLarge ? 0.38 : 0.7),
        ])
        filter.scaleFactor = 1
        guard let label = filter.outputImage, !label.extent.isEmpty else { return image }
        if isLarge {
            // Long texts still fit.
            let scale = min(1, image.extent.width * 0.85 / label.extent.width), center = CGPoint(x: image.extent.midX, y: image.extent.midY)
            let placed = label.transformed(by: CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: scale, y: scale).translatedBy(x: -label.extent.midX, y: -label.extent.midY))
            // A dark edge keeps it visible on white.
            let shade = placed.applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0, y: 0, z: 0), "inputGVector": CIVector(x: 0, y: 0, z: 0), "inputBVector": CIVector(x: 0, y: 0, z: 0)])
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: edge * 0.004])
            return placed.composited(over: shade).composited(over: image).cropped(to: image.extent)
        }
        let margin = edge * 0.03
        return label.transformed(by: CGAffineTransform(translationX: image.extent.maxX - label.extent.width - margin, y: image.extent.minY + margin))
            .composited(over: image).cropped(to: image.extent)
    }
}
