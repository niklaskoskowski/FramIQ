import Foundation
import Metal
import MetalPerformanceShadersGraph

/// Runs the SFace network on the GPU, straight from the original ONNX file.
/// Only the eight layer types that SFace uses are supported.
final class FaceNetwork {
    static let side = 112
    static let dimensions = 128
    private let graph: MPSGraph
    private let input: MPSGraphTensor
    private let output: MPSGraphTensor
    private let device: MPSGraphDevice

    enum Failure: Error { case unsupported(String), noGPU }

    init(_ model: ONNXModel) throws {
        guard let metal = MTLCreateSystemDefaultDevice() else { throw Failure.noGPU }
        device = MPSGraphDevice(mtlDevice: metal)
        let graph = MPSGraph()
        self.graph = graph
        guard model.inputs.count == 1, let result = model.outputs.first else { throw Failure.unsupported("inputs") }
        let side = NSNumber(value: Self.side)
        input = graph.placeholder(shape: [-1, 3, side, side], dataType: .float32, name: nil)
        var tensors = [model.inputs[0]: input]

        for node in model.nodes {
            guard let first = node.inputs.first, let x = tensors[first], let name = node.outputs.first else { throw Failure.unsupported(node.type) }
            func weight(_ index: Int, channels: Bool = false) throws -> MPSGraphTensor {
                guard node.inputs.indices.contains(index), let tensor = model.tensors[node.inputs[index]] else { throw Failure.unsupported(node.type) }
                // Per-channel weights must line up with the channel axis.
                let shape = channels ? [1, tensor.values.count] + [Int](repeating: 1, count: (x.shape?.count ?? 4) - 2) : tensor.shape
                return graph.constant(tensor.values.withUnsafeBytes { Data($0) }, shape: shape.map { NSNumber(value: $0) }, dataType: .float32)
            }
            switch node.type {
            case "Sub": tensors[name] = graph.subtraction(x, try weight(1), name: nil)
            case "Mul": tensors[name] = graph.multiplication(x, try weight(1), name: nil)
            case "Dropout": tensors[name] = x
            case "Flatten": tensors[name] = graph.flatten2D(x, axis: 1, name: nil)
            case "Conv":
                let strides = node.integers["strides"] ?? [1, 1], pads = node.integers["pads"] ?? [0, 0, 0, 0]
                guard strides.count == 2, pads.count == 4, node.integers["dilations"] ?? [1, 1] == [1, 1],
                      let descriptor = MPSGraphConvolution2DOpDescriptor(
                        strideInX: strides[1], strideInY: strides[0], dilationRateInX: 1, dilationRateInY: 1, groups: node.integers["group"]?.first ?? 1,
                        paddingLeft: pads[1], paddingRight: pads[3], paddingTop: pads[0], paddingBottom: pads[2],
                        paddingStyle: .explicit, dataLayout: .NCHW, weightsLayout: .OIHW) else { throw Failure.unsupported("Conv") }
                var y = graph.convolution2D(x, weights: try weight(1), descriptor: descriptor, name: nil)
                if node.inputs.count > 2, let bias = model.tensors[node.inputs[2]] {
                    let constant = graph.constant(bias.values.withUnsafeBytes { Data($0) }, shape: [1, NSNumber(value: bias.values.count), 1, 1], dataType: .float32)
                    y = graph.addition(y, constant, name: nil)
                }
                tensors[name] = y
            case "BatchNormalization":
                let epsilon = graph.constant(Double(node.floats["epsilon"] ?? 1e-5), dataType: .float32)
                let deviation = graph.squareRoot(with: graph.addition(try weight(4, channels: true), epsilon, name: nil), name: nil)
                let centered = graph.division(graph.subtraction(x, try weight(3, channels: true), name: nil), deviation, name: nil)
                tensors[name] = graph.addition(graph.multiplication(centered, try weight(1, channels: true), name: nil), try weight(2, channels: true), name: nil)
            case "PRelu":
                let zero = graph.constant(0, dataType: .float32)
                let negative = graph.multiplication(graph.minimum(x, zero, name: nil), try weight(1, channels: true), name: nil)
                tensors[name] = graph.addition(graph.maximum(x, zero, name: nil), negative, name: nil)
            case "Gemm":
                guard node.integers["transB"]?.first == 1 else { throw Failure.unsupported("Gemm") }
                let weights = graph.transposeTensor(try weight(1), dimension: 0, withDimension: 1, name: nil)
                tensors[name] = graph.addition(graph.matrixMultiplication(primary: x, secondary: weights, name: nil), try weight(2, channels: true), name: nil)
            default: throw Failure.unsupported(node.type)
            }
        }
        guard let last = tensors[result] else { throw Failure.unsupported("output") }
        output = last
    }

    /// Takes RGB pictures as planes of values 0…255 and returns one unit vector per picture.
    func vectors(for pictures: [[Float]]) -> [[Float]] {
        guard !pictures.isEmpty else { return [] }
        let side = NSNumber(value: Self.side), values = pictures.flatMap(\.self)
        let data = MPSGraphTensorData(device: device, data: values.withUnsafeBytes { Data($0) },
                                      shape: [NSNumber(value: pictures.count), 3, side, side], dataType: .float32)
        guard let result = graph.run(feeds: [input: data], targetTensors: [output], targetOperations: nil)[output] else { return [] }
        var flat = [Float](repeating: 0, count: pictures.count * Self.dimensions)
        result.mpsndarray().readBytes(&flat, strideBytes: nil)
        return stride(from: 0, to: flat.count, by: Self.dimensions).map { start in
            let vector = flat[start..<(start + Self.dimensions)]
            let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return vector.map { length > 0 ? $0 / length : 0 }
        }
    }
}
