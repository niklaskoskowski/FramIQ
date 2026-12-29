import Foundation
import ImageIO
import RAWFallback

/// What a file says about the lens and the sensor.
struct LensInfo {
    var make = "", model = "", lens = ""
    var focalLength = 0.0, aperture = 0.0
    /// How much smaller the sensor is than 24 × 36 mm, 0 if unknown.
    var cropFactor = 0.0

    init(_ file: URL) {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any] else {
            if let info = try? LibRawFile(file).info() {
                (make, model, lens) = (info.make ?? "", info.model ?? "", info.lens ?? "")
                (focalLength, aperture) = (info.focalLength ?? 0, info.aperture ?? 0)
            }
            return
        }
        let tiff = all[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        func text(_ value: Any?) -> String { (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func number(_ value: Any?) -> Double { (value as? NSNumber)?.doubleValue ?? 0 }
        make = text(tiff[kCGImagePropertyTIFFMake])
        model = text(tiff[kCGImagePropertyTIFFModel])
        lens = text(exif[kCGImagePropertyExifLensModel])
        focalLength = number(exif[kCGImagePropertyExifFocalLength])
        aperture = number(exif[kCGImagePropertyExifFNumber])
        cropFactor = Self.cropFactor(focalLength: focalLength, equivalent: number(exif[kCGImagePropertyExifFocalLenIn35mmFilm]),
                                     pixelsPerUnit: number(exif[kCGImagePropertyExifFocalPlaneXResolution]), unit: Int(number(exif[kCGImagePropertyExifFocalPlaneResolutionUnit])),
                                     width: number(all[kCGImagePropertyPixelWidth]), height: number(all[kCGImagePropertyPixelHeight]))
    }

    static func cropFactor(focalLength: Double, equivalent: Double, pixelsPerUnit: Double, unit: Int, width: Double, height: Double) -> Double {
        // The size of the sensor is exact, the equivalent focal length is rounded.
        if pixelsPerUnit > 0, let millimeters = [2: 25.4, 3: 10, 4: 1][unit], width > 0, height > 0 {
            let factor = hypot(36, 24) / (hypot(width, height) / pixelsPerUnit * millimeters)
            if (0.3...12).contains(factor) { return factor }
        }
        let factor = focalLength > 0 ? equivalent / focalLength : 0
        return (0.3...12).contains(factor) ? factor : 0
    }
}
