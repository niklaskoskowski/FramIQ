import Foundation
import FramIQCore
import ImageIO
import RAWFallback

public enum CameraMetadata {
    /// Fills in camera data. A file that cannot be read leaves the photo as it was.
    public static func read(into photo: Photo, root: URL) -> Photo {
        var photo = photo
        for path in [photo.rawPath, photo.jpegPath].compactMap(\.self) {
            guard let source = CGImageSourceCreateWithURL(root.appending(path: path) as CFURL, nil),
                  let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { continue }
            let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

            photo.capturedAt = photo.capturedAt ?? date(exif)
            photo.cameraMake = photo.cameraMake ?? (tiff[kCGImagePropertyTIFFMake] as? String)?.trimmingCharacters(in: .whitespaces)
            photo.cameraModel = photo.cameraModel ?? (tiff[kCGImagePropertyTIFFModel] as? String)?.trimmingCharacters(in: .whitespaces)
            photo.lens = photo.lens ?? exif[kCGImagePropertyExifLensModel] as? String
            photo.iso = photo.iso ?? number((exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first)
            photo.aperture = photo.aperture ?? number(exif[kCGImagePropertyExifFNumber])
            photo.shutter = photo.shutter ?? number(exif[kCGImagePropertyExifExposureTime])
            photo.focalLength = photo.focalLength ?? number(exif[kCGImagePropertyExifFocalLength])
            if photo.width == 0 {
                let size = (Int(number(all[kCGImagePropertyPixelWidth]) ?? 0), Int(number(all[kCGImagePropertyPixelHeight]) ?? 0))
                let rotated = (number(all[kCGImagePropertyOrientation]) ?? 1) >= 5
                (photo.width, photo.height) = rotated ? (size.1, size.0) : size
            }
        }
        // macOS does not know this RAW.
        if photo.width == 0, let path = photo.rawPath, let info = try? LibRawFile(root.appending(path: path)).info() {
            photo.capturedAt = photo.capturedAt ?? info.capturedAt
            photo.cameraMake = photo.cameraMake ?? info.make
            photo.cameraModel = photo.cameraModel ?? info.model
            photo.lens = photo.lens ?? info.lens
            photo.iso = photo.iso ?? info.iso
            photo.aperture = photo.aperture ?? info.aperture
            photo.shutter = photo.shutter ?? info.shutter
            photo.focalLength = photo.focalLength ?? info.focalLength
            (photo.width, photo.height) = (info.width, info.height)
        }
        return photo
    }

    static func date(_ exif: [CFString: Any]) -> Date? {
        guard let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String {
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ssxxx"
            if let date = formatter.date(from: text + offset) { return addSubseconds(to: date, exif) }
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: text).map { addSubseconds(to: $0, exif) }
    }

    private static func addSubseconds(to date: Date, _ exif: [CFString: Any]) -> Date {
        guard let digits = exif[kCGImagePropertyExifSubsecTimeOriginal] as? String,
              let fraction = Double("0." + digits.trimmingCharacters(in: .whitespaces)) else { return date }
        return date.addingTimeInterval(fraction)
    }
}
