import Foundation

/// Reads the parts of an ONNX file that small convolutional networks use.
struct ONNXModel {
    struct Tensor { var shape: [Int]; var values: [Float] }
    struct Node {
        var type = ""
        var inputs: [String] = []
        var outputs: [String] = []
        var integers: [String: [Int]] = [:]
        var floats: [String: Float] = [:]
    }

    private(set) var nodes: [Node] = []
    private(set) var tensors: [String: Tensor] = [:]
    /// Inputs that are fed at run time, not weights stored in the file.
    private(set) var inputs: [String] = []
    private(set) var outputs: [String] = []

    enum Failure: Error { case malformed }

    init(_ data: Data) throws {
        var names: [String] = []
        try Reader(data).forEach { field, value in
            guard field == 7 else { return }
            try Reader(value.bytes()).forEach { field, value in
                switch field {
                case 1: nodes.append(try Self.node(value.bytes()))
                case 5: let (name, tensor) = try Self.tensor(value.bytes()); if let tensor { tensors[name] = tensor }
                case 11: names.append(try Self.name(value.bytes()))
                case 12: outputs.append(try Self.name(value.bytes()))
                default: break
                }
            }
        }
        inputs = names.filter { tensors[$0] == nil }
        guard !nodes.isEmpty, !outputs.isEmpty else { throw Failure.malformed }
    }

    private static func name(_ data: Data) throws -> String {
        var name = ""
        try Reader(data).forEach { if $0 == 1 { name = try $1.text() } }
        return name
    }

    private static func node(_ data: Data) throws -> Node {
        var node = Node()
        try Reader(data).forEach { field, value in
            switch field {
            case 1: node.inputs.append(try value.text())
            case 2: node.outputs.append(try value.text())
            case 4: node.type = try value.text()
            case 5:
                var name = "", integers: [Int] = []
                var float: Float?
                try Reader(value.bytes()).forEach { field, value in
                    switch (field, value) {
                    case (1, _): name = try value.text()
                    case (2, .fixed32(let bits)): float = Float(bitPattern: bits)
                    case (3, .integer(let number)): integers = [Int(Int64(bitPattern: number))]
                    case (8, .integer(let number)): integers.append(Int(Int64(bitPattern: number)))
                    case (8, .data(let packed)): integers += try Reader(packed).packedIntegers()
                    default: break
                    }
                }
                if let float { node.floats[name] = float }
                if !integers.isEmpty { node.integers[name] = integers }
            default: break
            }
        }
        return node
    }

    private static func tensor(_ data: Data) throws -> (String, Tensor?) {
        var name = "", shape: [Int] = [], type = 0
        var raw = Data()
        try Reader(data).forEach { field, value in
            switch (field, value) {
            case (1, .integer(let size)): shape.append(Int(truncatingIfNeeded: size))
            case (1, .data(let packed)): shape += try Reader(packed).packedIntegers()
            case (2, .integer(let number)): type = Int(truncatingIfNeeded: number)
            // `float_data` and `raw_data` are both little-endian floats.
            case (4, .data(let bytes)), (9, .data(let bytes)): raw = bytes
            case (8, _): name = try value.text()
            default: break
            }
        }
        // Only float weights matter here; shape constants are handled by the operators that need them.
        guard type == 1 else { return (name, nil) }
        guard shape.allSatisfy({ (0...1 << 24).contains($0) }), raw.count == shape.reduce(1, *) * 4 else { throw Failure.malformed }
        let values = [Float](unsafeUninitializedCapacity: raw.count / 4) { buffer, count in count = raw.copyBytes(to: buffer) / 4 }
        return (name, Tensor(shape: shape, values: values))
    }
}

/// Minimal protobuf reader. Every length is checked, because the file comes from the network.
private struct Reader {
    enum Value {
        case integer(UInt64), fixed32(UInt32), fixed64, data(Data)
        func bytes() throws -> Data { if case .data(let data) = self { return data }; throw ONNXModel.Failure.malformed }
        func text() throws -> String { String(decoding: try bytes(), as: UTF8.self) }
    }
    private let data: Data
    init(_ data: Data) { self.data = data }

    private func varint(_ position: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        for shift in stride(from: 0, to: 64, by: 7) {
            guard position < data.endIndex else { throw ONNXModel.Failure.malformed }
            let byte = data[position]
            position += 1
            result |= UInt64(byte & 0x7F) << UInt64(shift)
            if byte & 0x80 == 0 { return result }
        }
        throw ONNXModel.Failure.malformed
    }

    private func take(_ count: Int, _ position: inout Int) throws -> Data {
        guard count >= 0, count <= data.endIndex - position else { throw ONNXModel.Failure.malformed }
        defer { position += count }
        return data[position..<(position + count)]
    }

    func forEach(_ body: (Int, Value) throws -> Void) throws {
        var position = data.startIndex
        while position < data.endIndex {
            let key = try varint(&position), field = Int(truncatingIfNeeded: key >> 3)
            switch key & 7 {
            case 0: try body(field, .integer(try varint(&position)))
            case 1: _ = try take(8, &position); try body(field, .fixed64)
            case 2:
                guard let length = Int(exactly: try varint(&position)) else { throw ONNXModel.Failure.malformed }
                try body(field, .data(try take(length, &position)))
            case 5: try body(field, .fixed32(try take(4, &position).reversed().reduce(0) { $0 << 8 | UInt32($1) }))
            default: throw ONNXModel.Failure.malformed
            }
        }
    }

    func packedIntegers() throws -> [Int] {
        var position = data.startIndex, result: [Int] = []
        while position < data.endIndex { result.append(Int(Int64(bitPattern: try varint(&position)))) }
        return result
    }
}
