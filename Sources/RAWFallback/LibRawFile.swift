import CoreImage
import Foundation
import ImageIO
import LibRaw

/// Opens RAW files macOS cannot read. Slower than Apple's decoder, so it is only asked after that one failed.
public struct LibRawFile: Sendable {
    public struct Info: Sendable {
        public var make, model, lens: String?
        public var iso, shutter, aperture, focalLength: Double?
        public var capturedAt: Date?
        /// Upright size.
        public var width, height: Int
    }

    public struct Failure: LocalizedError { public let errorDescription: String? }

    public static let version = String(cString: fi_raw_version())
    private let path: String
    public init(_ url: URL) { path = url.path }

    public func info() throws -> Info {
        var raw = FIRawInfo()
        try check(fi_raw_info(path, &raw))
        func text<T>(_ value: T) -> String? {
            let text = withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        func number(_ value: Float) -> Double? { value.isFinite && value > 0 ? Double(value) : nil }
        return Info(make: text(raw.make), model: text(raw.model), lens: text(raw.lens), iso: number(raw.iso), shutter: number(raw.shutter),
                    aperture: number(raw.aperture), focalLength: number(raw.focalLength),
                    capturedAt: raw.capturedAt > 0 ? Date(timeIntervalSince1970: TimeInterval(raw.capturedAt)) : nil,
                    width: Int(raw.width), height: Int(raw.height))
    }

    /// The largest JPEG inside the file, upright.
    public func preview(maxPixel: Int) -> CGImage? {
        var raw = FIRawData()
        guard fi_raw_jpeg(path, &raw) == 0, let bytes = raw.bytes else { return nil }
        let data = Data(bytes: bytes, count: raw.length), orientation = raw.orientation
        fi_raw_free(&raw)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel,
              ] as CFDictionary) else { return nil }
        guard orientation != 1 else { return image }
        let upright = CIImage(cgImage: image).oriented(forExifOrientation: orientation)
        return CIContext().createCGImage(upright, from: upright.extent)
    }

    /// The developed photo, upright, in linear light.
    public func developed(isHalfSize: Bool = false) throws -> CIImage {
        var raw = FIRawData()
        try check(fi_raw_develop(path, isHalfSize ? 1 : 0, &raw))
        defer { fi_raw_free(&raw) }
        let width = Int(raw.width), height = Int(raw.height)
        guard let source = raw.bytes, width > 0, height > 0, raw.length >= width * height * 6 else { throw CocoaError(.fileReadCorruptFile) }
        // Core Image wants four values per pixel.
        var pixels = Data(count: width * height * 8)
        pixels.withUnsafeMutableBytes { target in
            source.withMemoryRebound(to: UInt16.self, capacity: width * height * 3) { source in
                let target = target.bindMemory(to: UInt16.self)
                for i in 0..<(width * height) {
                    target[i * 4] = source[i * 3]
                    target[i * 4 + 1] = source[i * 3 + 1]
                    target[i * 4 + 2] = source[i * 3 + 2]
                    target[i * 4 + 3] = .max
                }
            }
        }
        return CIImage(bitmapData: pixels, bytesPerRow: width * 8, size: CGSize(width: width, height: height), format: .RGBA16,
                       colorSpace: CGColorSpace(name: CGColorSpace.linearITUR_2020)!)
    }

    private func check(_ code: Int32) throws {
        if code != 0 { throw Failure(errorDescription: String(cString: fi_raw_message(code))) }
    }
}
