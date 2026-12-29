import CoreImage
import Foundation

extension ProjectEngine {
    /// What the user's own decisions in this project say about their taste.
    public func tasteSeries() throws -> [Taste.Series] {
        let snapshot = try store.snapshot()
        return snapshot.ownGroups.filter { $0.kind == .burst && $0.photoIDs.count > 1 }.compactMap { group in
            Taste.Series(id: group.photoIDs[0], photos: group.photoIDs.compactMap { id in
                snapshot.scores[id].map { ($0, snapshot.decisions[id] ?? Decision(photoID: id)) }
            })
        }
    }

    /// Finished edits of this project, compared with what automatic correction would have done.
    public func styleExamples(progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> [String: Style.Example] {
        let snapshot = try store.snapshot(), embeddings = try store.embeddings()
        let finished = snapshot.photos.filter { snapshot.edits[$0.id]?.finished == true && embeddings[$0.id] != nil }
        let examples = Collector<(String, Style.Example)>(), done = Counter(0)
        await JobRunner.run(finished, reason: "Stil wird gelernt", limit: JobRunner.backgroundLimit(mode: .quiet)) { [self] photo in
            autoreleasepool {
                let faces = (snapshot.faces[photo.id] ?? []).filter(\.isMain).map(\.rect)
                if let final = snapshot.edits[photo.id]?.adjustments, let vector = embeddings[photo.id]?.values, let image = unedited(photo, snapshot),
                   let auto = AutoCorrection.suggest(for: image, faces: faces) {
                    let day = photo.capturedAt.map { Calendar.current.startOfDay(for: $0).formatted(.iso8601.year().month().day()) } ?? ""
                    examples.append((photo.id, Style.Example(shoot: "\(snapshot.info.id)/\(day)", embedding: vector, final: final, auto: auto)))
                }
            }
            progress(done.increment(), finished.count)
        }
        return Dictionary(examples.values, uniquingKeysWith: { first, _ in first })
    }

    /// Automatic correction plus the learned style. Framing, spots, LUT and everything not learned stay as they are.
    public func applyStyle(_ style: Style, to photoIDs: [String], mode: PowerMode, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> [Edit] {
        let embeddings = try store.embeddings(), old = try store.snapshot().edits
        return try await autoCorrect(photoIDs, mode: mode, progress: progress).map { corrected in
            guard let vector = embeddings[corrected.photoID]?.values else { return corrected }
            var auto = Adjustments()
            (auto.exposure, auto.temperature, auto.tint) = (corrected.adjustments.exposure, corrected.adjustments.temperature, corrected.adjustments.tint)
            let own = style.apply(to: auto, embedding: vector)
            var edit = old[corrected.photoID] ?? Edit(photoID: corrected.photoID)
            var a = edit.adjustments
            (a.exposure, a.temperature, a.tint, a.contrast, a.highlights, a.shadows, a.saturation) = (own.exposure, own.temperature, own.tint, own.contrast, own.highlights, own.shadows, own.saturation)
            (a.curve, a.bands, a.grain, a.vignette) = (own.curve, own.bands, own.grain, own.vignette)
            (a.whites, a.blacks, a.vibrance, a.sharpening, a.noiseReduction, a.grading) = (own.whites, own.blacks, own.vibrance, own.sharpening, own.noiseReduction, own.grading)
            edit.adjustments = a
            return edit
        }
    }
}
