import CoreGraphics
import CoreImage
import Foundation

extension ProjectEngine {
    // MARK: Framing

    /// Levels photos and crops them around people. No head is ever cut. Photos where nothing changes are left out.
    /// - Parameter edits: the edits to build on, for example from automatic correction.
    public func reframe(_ edits: [Edit], straightens: Bool, portrait: PortraitCrop?, mode: PowerMode, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> [Edit] {
        let snapshot = try store.snapshot(), photos = Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0) })
        let result = Collector<Edit>(), done = Counter(0)
        await JobRunner.run(edits, reason: "Fotos werden zugeschnitten", limit: JobRunner.backgroundLimit(mode: mode)) { [self] edit in
            if let photo = photos[edit.photoID], let framed = await reframed(edit.adjustments, photo, faces: snapshot.faces[photo.id] ?? [], straightens: straightens, portrait: portrait), framed != edit.adjustments {
                var edit = edit
                edit.adjustments = framed
                result.append(edit)
            }
            progress(done.increment())
        }
        return result.values
    }

    private func reframed(_ start: Adjustments, _ photo: Photo, faces: [Face], straightens: Bool, portrait: PortraitCrop?) async -> Adjustments? {
        guard photo.width > 0, photo.height > 0, let image = previews.load(photo.id, .preview) else { return nil }
        var a = start
        let width = Double(a.isOnItsSide ? photo.height : photo.width), height = Double(a.isOnItsSide ? photo.width : photo.height)
        let bodies = faces.isEmpty && portrait == nil ? [] : await BodyFinder.find(in: image)
        let heads = Self.heads(faces: faces.map(\.rect), bodies: bodies)
        if straightens, let tilt = await TiltFinder.find(in: image) {
            var level = a
            level.straighten = a.isMirrored ? tilt : -tilt
            // Straightening cuts the corners off. A person there matters more than a level horizon.
            if !heads.contains(where: { Self.isLost($0, from: a, to: level, width: width, height: height) }) { a = level }
        }
        if let portrait {
            func framed(_ rects: [UnitRect]) -> [UnitRect] { rects.map { a.framed($0, width: width, height: height) } }
            // A format that was chosen before stays.
            let aspect = a.crop == .full ? width / height : a.crop.width * width / (a.crop.height * height)
            if let crop = portrait.rect(people: framed(faces.filter(\.isMain).map(\.rect)), heads: framed(heads), bodies: framed(bodies), width: width, height: height, aspect: aspect) { a.crop = crop }
        } else if straightens, a.straighten != start.straighten, a.crop != .full, heads.contains(where: { a.crop.cuts(a.framed($0, width: width, height: height)) && !start.crop.cuts(start.framed($0, width: width, height: height)) }) {
            // An existing crop no longer fits.
            a.straighten = start.straighten
        }
        return a
    }

    /// Heads of recognized faces, and of people whose face is not visible.
    static func heads(faces: [UnitRect], bodies: [UnitRect]) -> [UnitRect] {
        faces.map(PortraitCrop.head) + bodies.compactMap { body in
            guard !faces.contains(where: { $0.midX >= body.x && $0.midX <= body.x + body.width && $0.midY >= body.y && $0.midY <= body.midY }) else { return nil }
            return UnitRect(x: body.x + body.width * 0.15, y: body.y, width: body.width * 0.7, height: body.height * 0.25)
        }
    }

    static func isLost(_ head: UnitRect, from old: Adjustments, to new: Adjustments, width: Double, height: Double) -> Bool {
        guard let before = old.framed(head, width: width, height: height).visible, let known = head.visible else { return false }
        let after = new.framed(known, width: width, height: height)
        guard let left = after.visible else { return before.width > 0 }
        return left.width * left.height < after.width * after.height * 0.97
    }

    // MARK: Style from finished photos

    public struct FinishedPhotos: Sendable {
        public var examples: [String: Style.Example] = [:]
        /// What was found out per photo, to check it.
        public var edits: [String: Adjustments] = [:]
        public var fileCount = 0
    }

    /// Compares finished exports with their originals in this project and works out how they were edited.
    public func learnFromExports(in folder: URL, mode: PowerMode, progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws -> FinishedPhotos {
        let snapshot = try store.snapshot(), embeddings = try store.embeddings()
        let own = Set(snapshot.photos.flatMap { photo in [photo.rawPath, photo.jpegPath].compactMap { path in snapshot.sources[photo.sourceID].flatMap { source in path.map { source.url.appending(path: $0).standardizedFileURL.path } } } })
        let originals = snapshot.photos.filter { $0.copyOf == nil && embeddings[$0.id] != nil }
        let bySecond = Dictionary(grouping: originals.filter { $0.capturedAt != nil }) { Int($0.capturedAt!.timeIntervalSince1970) }
        let files = FolderScanner.shots(in: folder).compactMap(\.jpegPath).filter { !own.contains(folder.appending(path: $0).standardizedFileURL.path) }
        let found = Collector<(id: String, match: EditFinder.Match, example: Style.Example)>(), done = Counter(0)
        await JobRunner.run(files, reason: "Fertige Fotos werden verglichen", limit: JobRunner.backgroundLimit(mode: mode)) { [self] path in
            autoreleasepool {
                let file = CameraMetadata.read(into: Photo(sourceID: "", jpegPath: path), root: folder), name = file.baseName.lowercased()
                let named = originals.filter { let own = $0.baseName.lowercased(); return own.count > 3 && name.contains(own) }
                // Editing programs keep the time of the photo, even when files are renamed.
                let timed = file.capturedAt.flatMap { bySecond[Int($0.timeIntervalSince1970)] } ?? [], both = named.filter { photo in timed.contains { $0.id == photo.id } }
                // Counters start over at 9999, and several photos may fall into one second.
                let candidates = both.isEmpty ? named.isEmpty ? timed : named : both
                guard !candidates.isEmpty, let finished = EmbeddedPreview.load(folder.appending(path: path), maxPixel: 512) else { return }
                var best: (photo: Photo, match: EditFinder.Match, image: CIImage)?
                for photo in candidates.prefix(12) {
                    guard let image = unedited(photo, snapshot), let match = EditFinder.find(original: image, finished: finished), match.likeness > best?.match.likeness ?? 0 else { continue }
                    best = (photo, match, image)
                }
                let faces = best.map { (snapshot.faces[$0.photo.id] ?? []).filter(\.isMain).map(\.rect) } ?? []
                guard let best, !best.match.adjustments.isNeutral, let vector = embeddings[best.photo.id]?.values, let auto = AutoCorrection.suggest(for: best.image, faces: faces) else { return }
                found.append((best.photo.id, best.match, Style.Example(shoot: Self.shoot(of: best.photo, in: snapshot), embedding: vector, final: best.match.adjustments, auto: auto)))
            }
            progress(done.increment(), files.count)
        }
        try Task.checkCancellation()
        var result = FinishedPhotos(fileCount: files.count)
        // The same photo may have been exported more than once.
        for item in found.values.sorted(by: { $0.match.error < $1.match.error }) where result.examples[item.id] == nil {
            result.examples[item.id] = item.example
            result.edits[item.id] = item.match.adjustments
        }
        return result
    }

    static func shoot(of photo: Photo, in snapshot: ProjectStore.Snapshot) -> String {
        "\(snapshot.info.id)/\(photo.capturedAt.map { Calendar.current.startOfDay(for: $0).formatted(.iso8601.year().month().day()) } ?? "")"
    }
}
