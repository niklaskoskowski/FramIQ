import CoreGraphics
import Foundation
import FramIQCore
import Vision

/// Turns faces into vectors: similar vectors, same person. Knows no names and no identities.
public actor FaceRecognizer {
    private let network: FaceNetwork

    public init(model: Data) throws { network = try FaceNetwork(ONNXModel(model)) }

    /// Tiny or unusable faces would only produce wrong groups.
    public static func isUsable(_ face: Face, in size: CGSize) -> Bool {
        face.width * size.width >= 80 && (face.captureQuality ?? 0) >= 0.2
    }

    /// `nil` if eyes, nose or mouth cannot be found.
    public func vector(for face: UnitRect, in image: CGImage) async -> [Float]? {
        var request = DetectFaceLandmarksRequest()
        // Vision counts from the bottom.
        request.inputFaceObservations = [FaceObservation(boundingBox: NormalizedRect(x: face.x, y: 1 - face.y - face.height, width: face.width, height: face.height))]
        guard let landmarks = try? await request.perform(on: image).first?.landmarks,
              let points = FaceAligner.points(landmarks, size: CGSize(width: image.width, height: image.height)),
              let picture = FaceAligner.picture(image, points: points) else { return nil }
        return network.vectors(for: [picture]).first
    }
}
