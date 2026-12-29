import CoreGraphics
import FramIQCore
import Vision

public enum SubjectFinder {
    /// The box around an animal, a product or another subject that stands out from its background.
    public static func find(in image: CGImage) async -> UnitRect? {
        if let mask = try? await GenerateForegroundInstanceMaskRequest().perform(on: image), let box = box(of: mask, in: image) { return box }
        guard let saliency = try? await GenerateObjectnessBasedSaliencyImageRequest().perform(on: image) else { return nil }
        return saliency.salientObjects.map(\.boundingBox.unitRect).max { $0.width * $0.height < $1.width * $1.height }
    }

    /// With several subjects the largest one counts.
    private static func box(of mask: InstanceMaskObservation, in image: CGImage) -> UnitRect? {
        let boxes = mask.allInstances.compactMap { instance -> UnitRect? in
            guard let buffer = try? mask.generateMask(for: [instance]) else { return nil }
            return bounds(of: buffer)
        }
        return boxes.max { $0.width * $0.height < $1.width * $1.height }
    }

    private static func bounds(of buffer: CVPixelBuffer) -> UnitRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            let row = (base + y * stride).assumingMemoryBound(to: Float.self)
            for x in 0..<width where row[x] > 0.5 { left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y) }
        }
        guard right >= left, bottom >= top else { return nil }
        return UnitRect(x: Double(left) / Double(width), y: Double(top) / Double(height), width: Double(right - left + 1) / Double(width), height: Double(bottom - top + 1) / Double(height))
    }
}
