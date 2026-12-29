import CoreGraphics
import CoreImage
import Foundation
import FramIQCore
import Vision

/// Recognizes what is in a photo and reads text on signs, shirts and slides.
public struct ContentReader: Sendable {
    public static let version = "vision-content-2"
    public init() {}

    public func read(_ image: CGImage, photoID: String) async -> PhotoContent {
        var content = PhotoContent(photoID: photoID, modelVersion: Self.version)
        if let found = try? await ClassifyImageRequest().perform(on: image) {
            // Chosen by eye on 75 event and landscape photos: below this, wrong labels become common.
            content.labels = found.filter { $0.confidence > 0.3 }.map(\.identifier)
        }
        var request = RecognizeTextRequest()
        request.recognitionLanguages = [Locale.Language(identifier: "de-DE"), Locale.Language(identifier: "en-US")]
        request.usesLanguageCorrection = true
        if let lines = try? await request.perform(on: image) {
            content.text = lines.compactMap { $0.topCandidates(1).first }.filter { $0.confidence >= 0.5 }.map(\.string).joined(separator: "\n")
        }
        return content
    }
}

public enum SubjectMask {
    /// White where the subject is, the same size as `image`. `nil` if there is no clear subject.
    public static func create(for image: CGImage) async throws -> CGImage? {
        let handler = ImageRequestHandler(image)
        guard let found = try await handler.perform(GenerateForegroundInstanceMaskRequest()), !found.allInstances.isEmpty else { return nil }
        let buffer = try found.generateScaledMask(for: found.allInstances, scaledToImageFrom: handler)
        let mask = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        return CIContext(options: [.workingColorSpace: NSNull()]).createCGImage(mask, from: mask.extent, format: .L8, colorSpace: CGColorSpace(name: CGColorSpace.linearGray)!)
    }
}
