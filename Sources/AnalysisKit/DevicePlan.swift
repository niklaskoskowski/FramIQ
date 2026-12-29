import CoreGraphics
import CoreML
import Foundation
import Vision

/// Which processor runs which model fastest on this Mac. Measured, not guessed from the chip name.
public struct DevicePlan: Codable, Sendable, Hashable {
    public enum Model: String, Codable, Sendable, CaseIterable { case featurePrint, aesthetics }
    public enum Processor: String, Codable, Sendable, CaseIterable { case neuralEngine, gpu, cpu }

    public var systemVersion = ProcessInfo.processInfo.operatingSystemVersionString
    /// Milliseconds per image.
    public var timings: [Model: [Processor: Double]] = [:]
    private static let key = "devicePlan"

    public init() {}

    /// Last measurement, or an empty plan (the system decides) if there is none for this macOS version.
    public static var stored: DevicePlan {
        guard let data = UserDefaults.standard.data(forKey: key), let plan = try? JSONDecoder().decode(DevicePlan.self, from: data),
              plan.systemVersion == ProcessInfo.processInfo.operatingSystemVersionString else { return DevicePlan() }
        return plan
    }
    public var isMeasured: Bool { !timings.isEmpty }
    public func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }

    public func fastest(for model: Model) -> Processor? { timings[model]?.min { $0.value < $1.value }?.key }

    // Vision's own `supportedComputeStageDevices` compiles for macOS 26 with the macOS 27 SDK but is
    // missing there at launch. So all devices are tried, and those that fail are left out.
    func device(for model: Model) -> MLComputeDevice? {
        guard let fastest = fastest(for: model) else { return nil }
        return MLComputeDevice.allComputeDevices.first { $0.processor == fastest }
    }

    public static func measure() async -> DevicePlan {
        var plan = DevicePlan()
        guard let image = testImage() else { return plan }
        let prints = GenerateImageFeaturePrintRequest(), aesthetics = CalculateImageAestheticsScoresRequest()
        for device in MLComputeDevice.allComputeDevices {
            var request = prints
            request.setComputeDevice(device, for: .main)
            plan.timings[.featurePrint, default: [:]][device.processor] = await time { [request] in _ = try await request.perform(on: image) }
        }
        for device in MLComputeDevice.allComputeDevices {
            var request = aesthetics
            request.setComputeDevice(device, for: .main)
            plan.timings[.aesthetics, default: [:]][device.processor] = await time { [request] in _ = try await request.perform(on: image) }
        }
        return plan
    }

    /// Median of five runs after one warm-up. `nil` if the model does not run on this processor.
    private static func time(_ work: () async throws -> Void) async -> Double? {
        do {
            try await work()
            var runs: [Double] = []
            for _ in 0..<5 {
                let start = ContinuousClock.now
                try await work()
                runs.append(start.duration(to: .now) / .milliseconds(1))
            }
            return runs.sorted()[2]
        } catch { return nil }
    }

    private static func testImage() -> CGImage? {
        guard let context = CGContext(data: nil, width: 1024, height: 768, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        for i in 0..<200 {
            let v = CGFloat(i)
            context.setFillColor(red: (v * 0.37).truncatingRemainder(dividingBy: 1), green: (v * 0.61).truncatingRemainder(dividingBy: 1),
                                 blue: (v * 0.83).truncatingRemainder(dividingBy: 1), alpha: 1)
            context.fillEllipse(in: CGRect(x: (v * 97).truncatingRemainder(dividingBy: 1000), y: (v * 53).truncatingRemainder(dividingBy: 740), width: 90, height: 60))
        }
        return context.makeImage()
    }
}

extension MLComputeDevice {
    var processor: DevicePlan.Processor {
        switch self {
        case .neuralEngine: .neuralEngine
        case .gpu: .gpu
        case .cpu: .cpu
        @unknown default: .cpu
        }
    }
}
