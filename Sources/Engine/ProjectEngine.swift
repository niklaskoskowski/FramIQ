@_exported import AnalysisKit
@_exported import CameraKit
@_exported import CaptionKit
@_exported import CullingKit
@_exported import DevelopKit
@_exported import ExportKit
@_exported import FramIQCore
@_exported import ImportKit
@_exported import LensKit
@_exported import ModelKit
@_exported import PeopleKit
@_exported import PerformanceKit
@_exported import ProjectStore
@_exported import RetouchKit
@_exported import SiteKit
@_exported import StyleKit
@_exported import WebServer
import CoreImage
import Foundation
import Synchronization
import ImageIO

/// Connects the modules: everything the app and the command line tool do with a project.
public final class ProjectEngine: Sendable {
    public let store: ProjectStore
    public let previews: PreviewStore
    let faceMaps = FaceMapCache()
    let removals = RemovalCache()
    let finished = FinishedImageCache()

    public init(store: ProjectStore) {
        self.store = store
        previews = PreviewStore(folder: store.previewsURL)
    }

    // MARK: Import

    public struct CopyFailure: Sendable, Hashable { public var name: String; public var message: String }

    /// Copies photos from a card, optionally to a second place, and confirms each copy by checksum.
    public func copyPhotos(from card: URL, to folder: URL, backup: URL? = nil, progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async -> [CopyFailure] {
        let files = FolderScanner.shots(in: card).flatMap { [$0.rawPath, $0.jpegPath].compactMap(\.self) }
        var failures: [CopyFailure] = []
        for (index, path) in files.enumerated() {
            if Task.isCancelled { break }
            let subfolder = (path as NSString).deletingLastPathComponent
            for root in [folder, backup].compactMap(\.self) {
                do { try VerifiedCopy.copy(card.appending(path: path), to: root.appending(path: subfolder)) }
                catch { failures.append(CopyFailure(name: path, message: error.localizedDescription)) }
            }
            progress(index + 1, files.count)
        }
        return failures
    }

    /// Adds all photos of a folder. The files stay where they are. Returns the number of new photos.
    @discardableResult
    public func addFolder(_ folder: URL) throws -> Int {
        let source = try store.source(for: folder)
        return try store.add(try newShots(in: source).map { CameraMetadata.read(into: Photo(sourceID: source.id, rawPath: $0.rawPath, jpegPath: $0.jpegPath), root: source.url) })
    }

    /// Files in a folder of the project that are not in it yet.
    private func newShots(in source: Source) throws -> [FolderScanner.Shot] {
        let known = Set(try store.snapshot().photos.filter { $0.sourceID == source.id && $0.copyOf == nil }.map { FolderScanner.Shot(rawPath: $0.rawPath, jpegPath: $0.jpegPath) })
        return FolderScanner.shots(in: source.url).filter { !known.contains($0) }
    }

    /// Adds what arrived in the folders of the project, once the files are complete.
    /// - Returns: the new photos, oldest first.
    public func addArrivals() async throws -> [Photo] {
        func sizes() throws -> [URL: Int] {
            var sizes: [URL: Int] = [:]
            for source in try store.snapshot().sources.values {
                for path in try newShots(in: source).flatMap({ [$0.rawPath, $0.jpegPath] }).compactMap(\.self) {
                    let file = source.url.appending(path: path)
                    sizes[file] = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int ?? 0
                }
            }
            return sizes
        }
        // A camera or a copy still writes as long as something grows or joins.
        var last = try sizes()
        guard !last.isEmpty else { return [] }
        for _ in 0..<120 {
            try await Task.sleep(for: .milliseconds(700))
            let now = try sizes()
            if now == last, !now.values.contains(0) { break }
            last = now
        }
        let before = Set(try store.snapshot().photos.map(\.id))
        for source in try store.snapshot().sources.values where FileManager.default.fileExists(atPath: source.path) { _ = try addFolder(source.url) }
        return try store.snapshot().photos.filter { !before.contains($0.id) }
    }

    // MARK: Analysis

    /// Builds missing previews, measures photos and groups them. Can be cancelled and resumed at any time.
    public func process(mode: PowerMode, progress: @escaping @Sendable (_ photoID: String, _ remaining: Int) -> Void = { _, _ in }) async throws {
        try store.discardAnalyses(notMatching: PhotoAnalyzer.version)
        let snapshot = try store.snapshot()
        let needPreview = Set(try store.openPhotos(for: .preview).map(\.id))
        let failed = Set(snapshot.failures.filter { $0.kind == .preview }.map(\.photoID))
        let needAnalysis = try store.openPhotos(for: .analysis).filter { !failed.contains($0.id) }
        let remaining = Counter(needAnalysis.count)
        let analyzer = PhotoAnalyzer()

        await JobRunner.run(needAnalysis, reason: "Fotos werden bewertet", limit: JobRunner.backgroundLimit(mode: mode)) { [self] photo in
            do {
                if needPreview.contains(photo.id) || previews.load(photo.id, .thumbnail) == nil {
                    try buildPreview(photo, root: snapshot.sources[photo.sourceID])
                }
                try store.finish(.preview, photoID: photo.id)
            } catch {
                try? store.finish(.preview, photoID: photo.id, error: error.localizedDescription)
                progress(photo.id, remaining.decrement())
                return
            }
            do {
                guard let image = previews.load(photo.id, .preview) else { throw ImportError.unreadable }
                let result = await analyzer.analyze(image, photoID: photo.id, markMainFaces: Scoring.markMainFaces, eyes: Scoring.eyesOpen)
                try store.save(scores: result.scores, faces: result.faces, embedding: result.embedding)
            } catch {
                try? store.finish(.analysis, photoID: photo.id, error: error.localizedDescription)
            }
            progress(photo.id, remaining.decrement())
        }
        if !needAnalysis.isEmpty || snapshot.groups.isEmpty { try regroup() }
    }

    /// Recognizes what is in the photos, for the search. Can be cancelled and resumed.
    public func readContents(mode: PowerMode, progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws {
        try store.discardContents(notMatching: ContentReader.version)
        let analyzed = try store.snapshot().scores
        let open = try store.openPhotos(for: .content).filter { analyzed[$0.id] != nil }
        let done = Counter(0), reader = ContentReader()
        await JobRunner.run(open, reason: "Bildinhalte werden erkannt", limit: JobRunner.backgroundLimit(mode: mode)) { [self] photo in
            if let image = previews.load(photo.id, .preview) { try? store.save(await reader.read(image, photoID: photo.id)) }
            progress(done.increment(), open.count)
        }
    }

    /// Measures new faces and sorts them into people. Does nothing unless the user turned this on for the project.
    public func recognizePeople(progress: @escaping @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }) async throws {
        let snapshot = try store.snapshot()
        guard snapshot.info.recognizesPeople else { return }
        let measured = Set(try store.faceprints().keys)
        let open = snapshot.photos.compactMap { photo -> (photoID: String, faces: [Face])? in
            let faces = (snapshot.faces[photo.id] ?? []).filter { !measured.contains($0.id) }
            return faces.isEmpty ? nil : (photo.id, faces)
        }
        if !open.isEmpty {
            let recognizer = try FaceRecognizer(model: await FaceModel.load())
            for (index, item) in open.enumerated() {
                try Task.checkCancellation()
                guard let image = previews.load(item.photoID, .preview) else { continue }
                let size = CGSize(width: image.width, height: image.height)
                var prints: [Faceprint] = []
                for face in item.faces {
                    let vector = FaceRecognizer.isUsable(face, in: size) ? await recognizer.vector(for: face.rect, in: image) : nil
                    prints.append(Faceprint(faceID: face.id, values: vector ?? []))
                }
                try store.save(prints)
                progress(index + 1, open.count)
            }
        }

        let vectors = try store.faceprints().filter { !$0.value.isEmpty }
        let faces = try store.snapshot().faces.values.joined()
        var known: [String: [[Float]]] = [:], new: [String: [Float]] = [:]
        for face in faces {
            guard let vector = vectors[face.id] else { continue }
            if let person = face.personID { known[person, default: []].append(vector) } else { new[face.id] = vector }
        }
        let sorted = FaceClustering.sort(new: new, known: known)
        let people = sorted.groups.map { _ in Person() }
        let tags = sorted.joined.flatMap { person, faces in faces.map { PersonTag(faceID: $0, personID: person) } }
            + zip(people, sorted.groups).flatMap { person, faces in faces.map { PersonTag(faceID: $0, personID: person.id) } }
        // The user may have turned people off in the meantime.
        guard try store.snapshot().info.recognizesPeople else { return }
        try store.assign(tags, newPeople: people)
    }

    public func regroup(settings: GroupingSettings = .init()) throws {
        let snapshot = try store.snapshot(), embeddings = try store.embeddings()
        let items = snapshot.photos.filter { $0.copyOf == nil }.map { GroupingItem(photo: $0, scores: snapshot.scores[$0.id], embedding: embeddings[$0.id]) }
        let copies = Dictionary(grouping: snapshot.photos.filter { $0.copyOf != nil }, by: { $0.copyOf ?? "" }).mapValues { $0.map(\.id) }
        let groups = Grouping.groups(for: items, shifts: shifts(for: Grouping.panCandidates(in: items, settings: settings)), settings: settings)
        // Copies stay next to their photo.
        try store.replaceGroups(copies.isEmpty ? groups : groups.map { group in
            var group = group
            group.photoIDs = group.photoIDs.flatMap { [$0] + (copies[$0] ?? []) }
            return group
        })
    }

    /// Measures how far the view moved between neighboring photos, to recognize panoramas.
    private func shifts(for pairs: [(previous: String, next: String)]) -> [String: ImageShift] {
        guard !pairs.isEmpty else { return [:] }
        let result = Mutex<[String: ImageShift]>([:]), previews = previews
        DispatchQueue.concurrentPerform(iterations: pairs.count) { index in
            autoreleasepool {
                let pair = pairs[index]
                guard let first = previews.load(pair.previous, .thumbnail).flatMap(ShiftImage.init), let second = previews.load(pair.next, .thumbnail).flatMap(ShiftImage.init),
                      let shift = first.shift(to: second) else { return }
                result.withLock { $0[pair.next] = shift }
            }
        }
        return result.withLock { $0 }
    }

    /// Where the subject of a photo without faces is, for a close look at it.
    public func subject(of photoID: String) async -> UnitRect? {
        guard let image = previews.load(photoID, .preview) else { return nil }
        return await SubjectFinder.find(in: image)
    }

    private func buildPreview(_ photo: Photo, root: Source?) throws {
        guard let root else { throw ImportError.unreadable }
        let raw = photo.rawPath.map { root.url.appending(path: $0) }, jpeg = photo.jpegPath.map { root.url.appending(path: $0) }
        // The camera JPEG is the fastest preview, then the one inside the RAW.
        var image = [jpeg, raw].compactMap(\.self).lazy.compactMap { EmbeddedPreview.load($0) }.first
        let edge = image.map { max($0.width, $0.height) } ?? 0
        if edge < PreviewStore.minimumForAnalysis, edge < max(photo.width, photo.height, 1), let raw {
            let developed = try? RAWDeveloper.open(raw: raw, jpeg: nil, longEdge: Double(PreviewStore.Size.preview.rawValue))
            image = developed.flatMap { Renderer.cgImage($0.image) } ?? image
        }
        guard let image else { throw ImportError.unreadable }
        try previews.write(image, for: photo.id)
    }

    // MARK: Look

    /// A photo opened for editing or export. Opening is slow, `render` is fast.
    public struct Opened: Sendable {
        public let developed: DevelopedImage
        public let look: CameraLook?
        private func base(_ adjustments: Adjustments) -> CIImage { adjustments.keepsLensErrors ? developed.uncorrected ?? developed.image : developed.image }
        /// The photo before any edit, for the white balance and for painted areas.
        public func unedited(_ adjustments: Adjustments) -> CIImage { base(adjustments) }
        public func render(_ adjustments: Adjustments, lut: PreparedLUT?, aids: RenderAids = .none, applyCrop: Bool = true) -> CIImage {
            Renderer.render(aids.retouched(base(adjustments), adjustments), adjustments, look: look, lut: lut, mask: aids.subject(adjustments), sky: aids.sky(adjustments), backdrop: aids.backdrop, applyCrop: applyCrop)
        }
    }

    public func open(_ photo: Photo, source: Source, longEdge: Double? = nil, flat: Bool = false) throws -> Opened {
        let raw = photo.rawPath.map { source.url.appending(path: $0) }, jpeg = photo.jpegPath.map { source.url.appending(path: $0) }
        var developed = try RAWDeveloper.open(raw: raw, jpeg: jpeg, pinned: photo.rawDecoder, longEdge: longEdge, flat: flat)
        if photo.rawDecoder == nil { try store.setDecoder(developed.decoder, for: photo.id) }
        var look: CameraLook?
        if let raw, developed.decoder != RAWDeveloper.jpegDecoder, let reference = EmbeddedPreview.load(jpeg ?? raw, maxPixel: 512) {
            let scale = 512 / max(developed.image.extent.width, developed.image.extent.height)
            look = Renderer.cgImage(developed.image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
                .flatMap { CameraLook(raw: $0, jpeg: reference) }
        }
        // LibRaw knows no camera's colors and brightness. The camera JPEG shows how the photo is meant.
        // Both start further apart than with Apple's decoder, so a larger remaining difference is normal.
        if developed.decoder == RAWDeveloper.libRawDecoder, !flat, let own = look, own.error < 0.12 {
            developed = developed.mapped(own.apply)
            look = nil
        }
        return Opened(developed: developed, look: look)
    }

    /// Subject mask of a photo, computed once. `nil` if the photo has no clear subject.
    public func mask(for photoID: String) async throws -> CIImage? {
        let file = store.masksURL.appending(path: "\(photoID).png")
        // The values are amounts, not colors.
        if let known = CIImage(contentsOf: file, options: [.colorSpace: NSNull()]) { return known }
        guard let preview = previews.load(photoID, .preview), let mask = try await SubjectMask.create(for: preview) else { return nil }
        if let target = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(target, mask, nil)
            CGImageDestinationFinalize(target)
        }
        return CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
    }

    /// Exposure and white balance for each photo. Photos that cannot be opened are left out.
    public func autoCorrect(_ photoIDs: [String], mode: PowerMode, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> [Edit] {
        let snapshot = try store.snapshot(), wanted = Set(photoIDs)
        let edits = Collector<Edit>(), done = Counter(0)
        await JobRunner.run(snapshot.photos.filter { wanted.contains($0.id) }, reason: "Fotos werden korrigiert", limit: JobRunner.backgroundLimit(mode: mode)) { [self] photo in
            autoreleasepool {
                var edit = snapshot.edits[photo.id] ?? Edit(photoID: photo.id)
                let faces = (snapshot.faces[photo.id] ?? []).filter(\.isMain).map(\.rect)
                if let image = unedited(photo, snapshot), let suggestion = AutoCorrection.suggest(for: image, faces: faces, keeping: edit.adjustments) {
                    edit.adjustments = suggestion
                    edits.append(edit)
                }
            }
            progress(done.increment())
        }
        return edits.values
    }

    /// Small picture of the photo before any edit. A camera JPEG looks like its preview, a RAW has to be developed.
    func unedited(_ photo: Photo, _ snapshot: ProjectStore.Snapshot) -> CIImage? {
        photo.rawPath == nil ? previews.load(photo.id, .preview).map { CIImage(cgImage: $0) }
            : snapshot.sources[photo.sourceID].flatMap { try? open(photo, source: $0, longEdge: 512).developed.image }
    }

    public func importLUT(_ file: URL, input: LUTInput) throws -> LUTRecord {
        _ = try ColorCube(contentsOf: file)
        let record = LUTRecord(name: file.deletingPathExtension().lastPathComponent, fileName: "\(UUID().uuidString).cube", input: input)
        try FileManager.default.copyItem(at: file, to: store.lutsURL.appending(path: record.fileName))
        try store.add(record)
        return record
    }

    /// Makes sure the project has the LUT of a preset. Returns its ID in this project.
    public func addLUT(of preset: Preset) throws -> String? {
        guard let lut = preset.lut else { return nil }
        if try store.snapshot().luts.contains(where: { $0.id == lut.record.id }) { return lut.record.id }
        _ = try ColorCube(text: lut.cube)
        var record = lut.record
        record.fileName = "\(UUID().uuidString).cube"
        try lut.cube.write(to: store.lutsURL.appending(path: record.fileName), atomically: true, encoding: .utf8)
        try store.add(record)
        return record.id
    }

    public func preset(named name: String, parts: Set<AdjustmentPart>, from adjustments: Adjustments) throws -> Preset {
        var preset = Preset(name: name, parts: parts, adjustments: adjustments)
        if let id = preset.adjustments.lutID, let record = try store.snapshot().luts.first(where: { $0.id == id }) {
            preset.lut = .init(record: record, cube: try String(contentsOf: store.lutsURL.appending(path: record.fileName), encoding: .utf8))
        } else { preset.adjustments.lutID = nil }
        // The picture belongs to the project. Elsewhere its color is used.
        preset.adjustments.backdrop?.image = nil
        return preset
    }

    public func cube(for lut: LUTRecord) throws -> ColorCube { try ColorCube(contentsOf: store.lutsURL.appending(path: lut.fileName)) }

    // MARK: Export

    public struct ExportFailure: Sendable, Hashable { public var photoID: String; public var message: String }

    public func export(_ photoIDs: [String], to folder: URL, settings: ExportSettings, mode: PowerMode,
                       progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> [ExportFailure] {
        let snapshot = try store.snapshot()
        let photos = Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0) })
        let luts = Dictionary(uniqueKeysWithValues: try snapshot.luts.map { ($0.id, PreparedLUT(try cube(for: $0), input: $0.input)) })
        let failures = Collector<ExportFailure>(), done = Counter(0)
        let items = photoIDs.enumerated().compactMap { index, id in photos[id].map { (number: index + 1, photo: $0) } }
        await JobRunner.run(items, reason: "Fotos werden exportiert", limit: JobRunner.backgroundLimit(mode: mode)) { [self] item in
            do {
                let photo = item.photo, adjustments = snapshot.edits[photo.id]?.adjustments ?? .neutral
                let aids = try await aids(for: photo.id, adjustments, snapshot)
                let caption = settings.writesCaptions == true ? snapshot.captions[photo.id] : nil
                try autoreleasepool {
                    guard let source = snapshot.sources[photo.sourceID] else { throw DevelopError.unsupported }
                    let lut = adjustments.lutID.flatMap { luts[$0] }
                    let opened = try open(photo, source: source, flat: lut.map { $0.input != .rec709 } ?? false)
                    let original = source.url.appending(path: photo.primaryPath)
                    let name = settings.name(for: photo, number: item.number)
                    try Exporter.write(opened.render(adjustments, lut: lut, aids: aids), original: original, name: name, to: folder, settings: settings, caption: caption)
                    let size = opened.developed.image.extent, width = adjustments.isOnItsSide ? size.height : size.width, height = adjustments.isOnItsSide ? size.width : size.height
                    let scores = snapshot.scores[photo.id], focus = adjustments.turned(x: scores?.focusX ?? 0.5, y: scores?.focusY ?? 0.5)
                    for crop in settings.socialCrops {
                        var framed = adjustments
                        framed.crop = crop.rect(width: Int(width), height: Int(height), focusX: focus.x, focusY: focus.y, within: adjustments.crop)
                        try Exporter.write(opened.render(framed, lut: lut, aids: aids), original: original,
                                           name: name + "_" + crop.rawValue.replacing(":", with: "x"), to: folder, settings: settings, caption: caption)
                    }
                }
            } catch { failures.append(ExportFailure(photoID: item.photo.id, message: error.localizedDescription)) }
            progress(done.increment())
        }
        return failures.values
    }

    /// Copies the untouched originals of a selection, confirmed by checksum.
    public func copyOriginals(_ photoIDs: [String], to folder: URL, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> [ExportFailure] {
        let snapshot = try store.snapshot(), wanted = Set(photoIDs)
        var failures: [ExportFailure] = [], copied = Set<String>()
        for (index, photo) in snapshot.photos.filter({ wanted.contains($0.id) }).enumerated() {
            // A photo and its virtual copies share one file.
            guard copied.insert(photo.copyOf ?? photo.id).inserted else { continue }
            if Task.isCancelled { break }
            guard let source = snapshot.sources[photo.sourceID] else { continue }
            for path in [photo.rawPath, photo.jpegPath].compactMap(\.self) {
                do { try VerifiedCopy.copy(source.url.appending(path: path), to: folder) }
                catch { failures.append(ExportFailure(photoID: photo.id, message: error.localizedDescription)) }
            }
            progress(index + 1)
        }
        return failures
    }

    private func removeOwnFiles(of photoID: String) {
        for size in PreviewStore.Size.allCases { try? FileManager.default.removeItem(at: previews.url(photoID, size)) }
        for file in (try? FileManager.default.contentsOfDirectory(at: store.masksURL, includingPropertiesForKeys: nil)) ?? [] where file.lastPathComponent.hasPrefix(photoID) { try? FileManager.default.removeItem(at: file) }
    }

    /// Second versions of photos, each with its own edit. The files on disk exist only once.
    public func addCopies(of photoIDs: [String]) throws -> [Photo] {
        let copies = try store.addCopies(of: photoIDs)
        for (id, copy) in zip(photoIDs, copies) {
            for size in PreviewStore.Size.allCases { try? FileManager.default.copyItem(at: previews.url(id, size), to: previews.url(copy.id, size)) }
        }
        return copies
    }

    /// Removes virtual copies from the project. Originals are never touched.
    public func removeCopies(_ photoIDs: [String]) throws {
        let wanted = Set(photoIDs), copies = try store.snapshot().photos.filter { wanted.contains($0.id) && $0.copyOf != nil }.map(\.id)
        try store.remove(photoIDs: copies)
        copies.forEach(removeOwnFiles)
    }

    /// Moves originals to the Trash. Photos whose files could not be moved stay in the project.
    public func trash(_ photoIDs: [String]) throws -> [ExportFailure] {
        let snapshot = try store.snapshot(), wanted = Set(photoIDs)
        var gone: [String] = [], failures: [ExportFailure] = []
        for photo in snapshot.photos where wanted.contains(photo.id) {
            guard let source = snapshot.sources[photo.sourceID] else { continue }
            // The files belong to the original. They stay as long as one version of the photo is still wanted.
            if photo.copyOf == nil, snapshot.photos.contains(where: { $0.copyOf == photo.id && !wanted.contains($0.id) }) {
                failures.append(ExportFailure(photoID: photo.id, message: "Eine virtuelle Kopie braucht die Datei noch."))
                continue
            }
            do {
                if photo.copyOf == nil { for path in [photo.rawPath, photo.jpegPath].compactMap(\.self) {
                    let file = source.url.appending(path: path)
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
                } }
                gone.append(photo.id)
                removeOwnFiles(of: photo.id)
            } catch { failures.append(ExportFailure(photoID: photo.id, message: error.localizedDescription)) }
        }
        try store.remove(photoIDs: gone)
        return failures
    }
}
