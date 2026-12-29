@_exported import AnalysisKit
@_exported import CullingKit
@_exported import DevelopKit
@_exported import ExportKit
@_exported import FramIQCore
@_exported import ImportKit
@_exported import PerformanceKit
@_exported import ProjectStore
import CoreImage
import Foundation

/// Connects the modules: everything the app and the command line tool do with a project.
public final class ProjectEngine: Sendable {
    public let store: ProjectStore
    public let previews: PreviewStore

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
        let photos = FolderScanner.shots(in: folder).map {
            CameraMetadata.read(into: Photo(sourceID: source.id, rawPath: $0.rawPath, jpegPath: $0.jpegPath), root: source.url)
        }
        return try store.add(photos)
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

    public func regroup(settings: GroupingSettings = .init()) throws {
        let snapshot = try store.snapshot(), embeddings = try store.embeddings()
        let items = snapshot.photos.map { GroupingItem(photo: $0, scores: snapshot.scores[$0.id], embedding: embeddings[$0.id]) }
        try store.replaceGroups(Grouping.groups(for: items, settings: settings))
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
        public func render(_ adjustments: Adjustments, lut: PreparedLUT?, applyCrop: Bool = true) -> CIImage {
            Renderer.render(developed.image, adjustments, look: look, lut: lut, applyCrop: applyCrop)
        }
    }

    public func open(_ photo: Photo, source: Source, longEdge: Double? = nil, flat: Bool = false) throws -> Opened {
        let raw = photo.rawPath.map { source.url.appending(path: $0) }, jpeg = photo.jpegPath.map { source.url.appending(path: $0) }
        let developed = try RAWDeveloper.open(raw: raw, jpeg: jpeg, pinned: photo.rawDecoder, longEdge: longEdge, flat: flat)
        if photo.rawDecoder == nil { try store.setDecoder(developed.decoder, for: photo.id) }
        var look: CameraLook?
        if let raw, developed.decoder != RAWDeveloper.jpegDecoder, let reference = EmbeddedPreview.load(jpeg ?? raw, maxPixel: 512) {
            let scale = 512 / max(developed.image.extent.width, developed.image.extent.height)
            look = Renderer.cgImage(developed.image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
                .flatMap { CameraLook(raw: $0, jpeg: reference) }
        }
        return Opened(developed: developed, look: look)
    }

    public func importLUT(_ file: URL, input: LUTInput) throws -> LUTRecord {
        _ = try ColorCube(contentsOf: file)
        let record = LUTRecord(name: file.deletingPathExtension().lastPathComponent, fileName: "\(UUID().uuidString).cube", input: input)
        try FileManager.default.copyItem(at: file, to: store.lutsURL.appending(path: record.fileName))
        try store.add(record)
        return record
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
                try autoreleasepool {
                    let photo = item.photo
                    guard let source = snapshot.sources[photo.sourceID] else { throw DevelopError.unsupported }
                    let adjustments = snapshot.edits[photo.id]?.adjustments ?? .neutral
                    let lut = adjustments.lutID.flatMap { luts[$0] }
                    let opened = try open(photo, source: source, flat: lut.map { $0.input != .rec709 } ?? false)
                    let original = source.url.appending(path: photo.primaryPath)
                    let name = settings.name(for: photo, number: item.number)
                    try Exporter.write(opened.render(adjustments, lut: lut), original: original, name: name, to: folder, settings: settings)
                    let size = opened.developed.image.extent
                    for crop in settings.socialCrops {
                        var framed = adjustments
                        framed.crop = crop.rect(width: Int(size.width), height: Int(size.height), focusX: snapshot.scores[photo.id]?.focusX ?? 0.5,
                                                focusY: snapshot.scores[photo.id]?.focusY ?? 0.5, within: adjustments.crop)
                        try Exporter.write(opened.render(framed, lut: lut), original: original,
                                           name: name + "_" + crop.rawValue.replacing(":", with: "x"), to: folder, settings: settings)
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
        var failures: [ExportFailure] = []
        for (index, photo) in snapshot.photos.filter({ wanted.contains($0.id) }).enumerated() {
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

    /// Moves originals to the Trash. Photos whose files could not be moved stay in the project.
    public func trash(_ photoIDs: [String]) throws -> [ExportFailure] {
        let snapshot = try store.snapshot(), wanted = Set(photoIDs)
        var gone: [String] = [], failures: [ExportFailure] = []
        for photo in snapshot.photos where wanted.contains(photo.id) {
            guard let source = snapshot.sources[photo.sourceID] else { continue }
            do {
                for path in [photo.rawPath, photo.jpegPath].compactMap(\.self) {
                    let file = source.url.appending(path: path)
                    if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
                }
                gone.append(photo.id)
                for size in PreviewStore.Size.allCases { try? FileManager.default.removeItem(at: previews.url(photo.id, size)) }
            } catch { failures.append(ExportFailure(photoID: photo.id, message: error.localizedDescription)) }
        }
        try store.remove(photoIDs: gone)
        return failures
    }
}
