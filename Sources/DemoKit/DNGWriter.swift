import CoreGraphics
import Foundation

/// Writes a minimal uncompressed Bayer DNG, so RAW development can be tested without real photos.
enum DNGWriter {
    struct Camera { var date: String; var subseconds: String; var iso: Int; var aperture: Double; var shutter: Double }

    static func data(from image: CGImage, camera: Camera) -> Data {
        let width = image.width & ~1, height = image.height & ~1
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
                .draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let linear = (0...255).map { value -> UInt16 in
            let v = Double(value) / 255
            return UInt16((v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)) * 50000)
        }
        var mosaic = Data(capacity: width * height * 2)
        for y in 0..<height { for x in 0..<width {
            let channel = (y & 1) + (x & 1) // RGGB
            append(linear[Int(rgba[(y * width + x) * 4 + channel])], to: &mosaic)
        } }

        var exif = Directory()
        exif.rational(33434, [camera.shutter])
        exif.rational(33437, [camera.aperture])
        exif.short(34855, [camera.iso])
        exif.ascii(36867, camera.date)
        exif.ascii(37521, camera.subseconds)

        var main = Directory()
        main.long(254, [0])
        main.long(256, [width])
        main.long(257, [height])
        main.short(258, [16])
        main.short(259, [1])
        main.short(262, [32803])
        main.ascii(271, "FramIQ")
        main.ascii(272, "Demo Camera")
        main.long(273, [0])
        main.short(274, [1])
        main.short(277, [1])
        main.long(278, [height])
        main.long(279, [mosaic.count])
        main.short(33421, [2, 2])
        main.bytes(33422, [0, 1, 1, 2])
        main.long(34665, [0])
        main.bytes(50706, [1, 4, 0, 0])
        main.bytes(50707, [1, 1, 0, 0])
        main.ascii(50708, "FramIQ Demo Camera")
        main.long(50717, [50000])
        // XYZ → linear sRGB: the pretend sensor sees exactly sRGB.
        main.rational(50721, [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570], signed: true)
        main.rational(50728, [1, 1, 1])
        main.short(50778, [21])

        let exifOffset = 8 + main.size, imageOffset = exifOffset + exif.size
        main.long(273, [imageOffset])
        main.long(34665, [exifOffset])
        var file = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
        file += main.encoded(at: 8) + exif.encoded(at: exifOffset) + mosaic
        return file
    }

    static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    /// One TIFF directory. Setting a tag again replaces it.
    private struct Directory {
        private var entries: [Int: (type: UInt16, count: Int, payload: Data)] = [:]
        private static func padded(_ data: Data) -> Data { data.count.isMultiple(of: 2) ? data : data + [0] }

        mutating func bytes(_ tag: Int, _ values: [UInt8]) { entries[tag] = (1, values.count, Data(values)) }
        mutating func ascii(_ tag: Int, _ text: String) { let data = Data(text.utf8) + [0]; entries[tag] = (2, data.count, data) }
        mutating func short(_ tag: Int, _ values: [Int]) {
            entries[tag] = (3, values.count, values.reduce(into: Data()) { append(UInt16($1), to: &$0) })
        }
        mutating func long(_ tag: Int, _ values: [Int]) {
            entries[tag] = (4, values.count, values.reduce(into: Data()) { append(UInt32($1), to: &$0) })
        }
        mutating func rational(_ tag: Int, _ values: [Double], signed: Bool = false) {
            entries[tag] = (signed ? 10 : 5, values.count, values.reduce(into: Data()) {
                append(Int32(($1 * 100_000).rounded()), to: &$0); append(Int32(100_000), to: &$0)
            })
        }

        var size: Int { 6 + entries.count * 12 + entries.values.reduce(0) { $0 + ($1.payload.count > 4 ? Self.padded($1.payload).count : 0) } }

        func encoded(at offset: Int) -> Data {
            var table = Data(), extra = Data()
            let extraOffset = offset + 6 + entries.count * 12
            append(UInt16(entries.count), to: &table)
            for (tag, entry) in entries.sorted(by: { $0.key < $1.key }) {
                append(UInt16(tag), to: &table); append(entry.type, to: &table); append(UInt32(entry.count), to: &table)
                if entry.payload.count > 4 {
                    append(UInt32(extraOffset + extra.count), to: &table)
                    extra += Self.padded(entry.payload)
                } else {
                    table += entry.payload + Data(repeating: 0, count: 4 - entry.payload.count)
                }
            }
            append(UInt32(0), to: &table)
            return table + extra
        }
    }
}
