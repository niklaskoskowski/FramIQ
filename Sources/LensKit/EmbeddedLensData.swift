import Foundation

/// Lens data some cameras write into the RAW. So far Sony, whose data Apple leaves unused; Apple applies the data in DNG files itself.
///
/// All values belong to distances from the center, 0 in the middle and 1 in the corner.
struct EmbeddedLensData {
    /// How much further out than in the finished picture a color is found.
    var red: [Double], green: [Double], blue: [Double]
    var gains: [Double]

    init?(_ file: URL) {
        guard file.pathExtension.lowercased() == "arw", let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        // The directories sit at the start of the file, the picture data follows.
        guard let data = try? handle.read(upToCount: 1 << 20), let tags = TIFFTags(data) else { return nil }
        self.init(distortion: tags.values[0x7037] ?? [], fringes: tags.values[0x7035] ?? [], shading: tags.values[0x7032] ?? [])
    }

    /// Each list starts with the number of values.
    init?(distortion: [Int], fringes: [Int], shading: [Int]) {
        func list(_ values: [Int]) -> [Double]? {
            guard let count = values.first, count >= 2, values.count > count else { return nil }
            return values[1...count].map(Double.init)
        }
        guard let bends = list(distortion) else { return nil }
        let shape = bends.map { 1 + $0 / 16384 }
        (red, green, blue) = (shape, shape, shape)
        if let pairs = list(fringes), pairs.count == shape.count * 2 {
            red = zip(shape, pairs[..<shape.count]).map { $0 * (1 + $1 / 2_097_152) }
            blue = zip(shape, pairs[shape.count...]).map { $0 * (1 + $1 / 2_097_152) }
        }
        gains = list(shading)?.map { pow(2, 2 * pow(2, $0 / 8192 - 1) - 1) } ?? [1, 1]
        let all = red + green + blue
        guard all.allSatisfy({ (0.5...2).contains($0) }), gains.allSatisfy({ (0.5...16).contains($0) }) else { return nil }
    }

    /// Value at a distance from the center. The camera measures in the middle of equal steps.
    static func value(_ list: [Double], at distance: Double) -> Double {
        let position = min(max(distance * Double(list.count - 1) - 0.5, 0), Double(list.count - 1))
        let index = min(Int(position), list.count - 2)
        return list[index] + (list[index + 1] - list[index]) * (position - Double(index))
    }

    func correction(width: Double, height: Double) -> LensCorrection {
        let half = (x: width / 2, y: height / 2), corner = hypot(half.x, half.y)
        func furthest(_ x: Double, _ y: Double, _ zoom: Double) -> Double {
            let r = hypot(x * half.x, y * half.y) / corner / zoom
            return [red, green, blue].map { Self.value($0, at: r) / zoom * max(abs(x), abs(y)) }.max()!
        }
        // Enlarge just enough that no empty border shows.
        let edge = stride(from: -1.0, through: 1, by: 0.05).flatMap { [($0, 1.0), (1.0, $0)] }
        var zoom = 1.0
        for _ in 0..<6 { zoom *= max(edge.map { furthest($0.0, $0.1, zoom) }.max()!, 0.5) }

        var positions: [Float] = [], bright: [Float] = []
        for row in 0..<LensCorrection.rows {
            for column in 0..<LensCorrection.columns {
                let x = (Double(column) / Double(LensCorrection.columns - 1) * 2 - 1) / zoom, y = (Double(row) / Double(LensCorrection.rows - 1) * 2 - 1) / zoom
                let r = hypot(x * half.x, y * half.y) / corner
                for color in [red, green, blue] {
                    let scale = Self.value(color, at: r)
                    positions += [Float((x * scale + 1) / 2), Float((y * scale + 1) / 2)]
                }
                bright.append(Float(Self.value(gains, at: r * Self.value(green, at: r))))
            }
        }
        return LensCorrection(source: .file, positions: positions, gains: bright)
    }
}

/// Reads number lists out of a TIFF based file. Damaged files give fewer values, never an error.
struct TIFFTags {
    private(set) var values: [Int: [Int]] = [:]

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count > 8, bytes[0] == bytes[1], bytes[0] == 0x49 || bytes[0] == 0x4D else { return nil }
        let isLittle = bytes[0] == 0x49
        func number(_ at: Int, _ size: Int) -> Int? {
            guard at >= 0, at + size <= bytes.count else { return nil }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * (isLittle ? $1 : size - 1 - $1)) }
        }
        guard number(2, 2) == 42, let first = number(4, 4) else { return nil }
        var open = [first], seen: Set<Int> = []
        while let directory = open.popLast(), seen.count < 64 {
            guard directory > 0, seen.insert(directory).inserted, let count = number(directory, 2) else { continue }
            for entry in 0..<count {
                let at = directory + 2 + entry * 12
                guard let tag = number(at, 2), let type = number(at + 2, 2), let length = number(at + 4, 4), length > 0, length <= 4096,
                      let size = [3: 2, 4: 4, 8: 2, 9: 4, 13: 4][type], let offset = length * size <= 4 ? at + 8 : number(at + 8, 4) else { continue }
                let list = (0..<length).compactMap { number(offset + $0 * size, size) }
                    .map { type == 8 ? Int(Int16(truncatingIfNeeded: $0)) : type == 9 ? Int(Int32(truncatingIfNeeded: $0)) : $0 }
                guard list.count == length else { continue }
                if tag == 0x14A || tag == 0x8769 { open += list }
                if values[tag] == nil { values[tag] = list }
            }
            if let next = number(directory + 2 + count * 12, 4) { open.insert(next, at: 0) }
        }
    }
}
