import CoreGraphics
import CoreML
import Foundation
import FramIQCore
import Vision

public struct AnalysisResult: Sendable {
    public var scores: Scores
    public var faces: [Face]
    public var embedding: Embedding?
}

/// Measures one upright preview. Every value is optional: a failing model leaves a gap instead of failing the photo.
public struct PhotoAnalyzer: Sendable {
    /// Raise when any measurement changes, so existing projects recompute exactly this step.
    public static let version = "vision-2"
    private let devices: DevicePlan

    public init(devices: DevicePlan = .stored) { self.devices = devices }

    public func analyze(_ image: CGImage, photoID: String,
                        markMainFaces: ([Face]) -> [Face], eyes: ([Face]) -> Double?) async -> AnalysisResult {
        var printRequest = GenerateImageFeaturePrintRequest()
        printRequest.setComputeDevice(devices.device(for: .featurePrint), for: .main)
        var aestheticsRequest = CalculateImageAestheticsScoresRequest()
        aestheticsRequest.setComputeDevice(devices.device(for: .aesthetics), for: .main)

        let print = try? await printRequest.perform(on: image)
        let aesthetics = try? await aestheticsRequest.perform(on: image)
        let gray = GrayImage(image)
        let faces = markMainFaces(await self.faces(in: image, gray: gray, photoID: photoID))
        let main = faces.filter(\.isMain).sorted { $0.height > $1.height }

        var scores = Scores(photoID: photoID, modelVersion: Self.version)
        // Vision reports −1…1.
        scores.aesthetics = aesthetics.map { (Double($0.overallScore) + 1) / 2 }
        scores.isUtility = aesthetics?.isUtility ?? false
        scores.imageHash = PixelMeasures.hash(image).map(Int64.init(bitPattern:))
        scores.mainFaceCount = main.count
        scores.eyesOpen = eyes(faces)
        let qualities = main.compactMap(\.captureQuality)
        if !qualities.isEmpty { scores.faceQuality = qualities.reduce(0, +) / Double(qualities.count) }
        if let gray {
            let exposure = PixelMeasures.exposure(gray)
            scores.exposure = exposure.score
            scores.clippedHighlights = exposure.clippedHighlights
            scores.clippedShadows = exposure.clippedShadows
        }
        if let face = main.first {
            (scores.focusX, scores.focusY) = (face.rect.midX, face.rect.midY)
            scores.sharpness = face.sharpness
        } else {
            let subject = await subject(in: image)
            if let subject { (scores.focusX, scores.focusY) = (subject.midX, subject.midY) }
            scores.sharpness = gray.flatMap { gray in
                subject.flatMap { PixelMeasures.sharpness(gray, in: $0) } ?? PixelMeasures.sharpness(gray)
            }
        }
        return AnalysisResult(scores: scores, faces: faces, embedding: print.flatMap { embedding($0, photoID: photoID) })
    }

    private func embedding(_ print: FeaturePrintObservation, photoID: String) -> Embedding? {
        guard print.elementType == .float else { return nil }
        let values = [Float](unsafeUninitializedCapacity: print.elementCount) { buffer, count in
            count = print.data.copyBytes(to: buffer) / MemoryLayout<Float>.stride
        }
        return Embedding(photoID: photoID, modelVersion: Self.version, values: values)
    }

    private func faces(in image: CGImage, gray: GrayImage?, photoID: String) async -> [Face] {
        guard let found = try? await DetectFaceRectanglesRequest().perform(on: image), !found.isEmpty else { return [] }
        var landmarks = DetectFaceLandmarksRequest()
        landmarks.inputFaceObservations = found
        var quality = DetectFaceCaptureQualityRequest()
        quality.inputFaceObservations = found
        let marked = (try? await landmarks.perform(on: image)) ?? []
        let rated = (try? await quality.perform(on: image)) ?? []

        return found.map { observation in
            let rect = observation.boundingBox.unitRect
            func match(_ others: [FaceObservation]) -> FaceObservation? {
                others.max { $0.boundingBox.unitRect.intersectionOverUnion(rect) < $1.boundingBox.unitRect.intersectionOverUnion(rect) }
                    .flatMap { $0.boundingBox.unitRect.intersectionOverUnion(rect) > 0.5 ? $0 : nil }
            }
            var face = Face(photoID: photoID, rect: rect)
            face.captureQuality = match(rated)?.captureQuality.map { Double($0.score) }
            let size = CGSize(width: image.width, height: image.height)
            let eyes = match(marked)?.landmarks.map { [$0.leftEye, $0.rightEye] } ?? []
            let outlines = eyes.map { $0.pointsInImageCoordinates(size, origin: .upperLeft) }.filter { !$0.isEmpty }
            // Turned heads hide one eye, so the more open one decides.
            face.eyesOpen = outlines.compactMap(PixelMeasures.eyeOpenness).max()
            if let gray {
                let nearEyes = outlines.compactMap { outline -> Double? in
                    let xs = outline.map(\.x), ys = outline.map(\.y)
                    guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return nil }
                    let pad = (right - left) * 0.5
                    return PixelMeasures.sharpness(gray, in: UnitRect(
                        x: (left - pad) / size.width, y: (top - pad) / size.height,
                        width: (right - left + 2 * pad) / size.width, height: (bottom - top + 2 * pad) / size.height))
                }
                face.sharpness = nearEyes.max() ?? PixelMeasures.sharpness(gray, in: rect)
            }
            return face
        }
    }

    private func subject(in image: CGImage) async -> UnitRect? {
        let saliency = try? await GenerateAttentionBasedSaliencyImageRequest().perform(on: image)
        guard let box = saliency?.salientObjects.first?.boundingBox else { return nil }
        return box.unitRect
    }
}

extension NormalizedRect {
    /// Vision counts from the bottom, everything else in the app from the top.
    var unitRect: UnitRect {
        UnitRect(x: Double(cgRect.minX), y: 1 - Double(cgRect.maxY), width: Double(cgRect.width), height: Double(cgRect.height))
    }
}
