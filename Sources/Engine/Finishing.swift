import CoreImage
import CryptoKit
import Foundation

public enum SkyError: LocalizedError {
    case noModel
    public var errorDescription: String? { "Die Himmelserkennung fehlt auf diesem Mac. Lade sie in „Bearbeiten“ unter „Himmel“." }
}

/// What has to be found in a photo before some adjustments can be applied.
public struct RenderAids: Sendable {
    public var mask: CIImage?
    public var sky: CIImage?
    public var faces: FaceMap?
    /// Picture for behind the subject.
    public var backdrop: CIImage?
    /// Percent per face.
    public var strengths: [String: Double]
    public var removal: Removal?
    public init(mask: CIImage? = nil, faces: FaceMap? = nil, backdrop: CIImage? = nil, strengths: [String: Double] = [:], removal: Removal? = nil, sky: CIImage? = nil) {
        self.mask = mask; self.faces = faces; self.backdrop = backdrop; self.strengths = strengths; self.removal = removal; self.sky = sky
    }
    public static let none = RenderAids()
    public func retouched(_ image: CIImage, _ a: Adjustments) -> CIImage { Retoucher.apply(to: removed(image, a), a, map: faces, strengths: strengths) }
    /// The mask was made before something was removed. What covers it belongs to the subject only if its source does.
    public func subject(_ a: Adjustments) -> CIImage? { mask.map { removed($0, a, keepsLight: false) } }
    public func sky(_ a: Adjustments) -> CIImage? { sky.map { removed($0, a, keepsLight: false) } }
    private func removed(_ image: CIImage, _ a: Adjustments, keepsLight: Bool = true) -> CIImage {
        guard let removal, !a.removals.isEmpty else { return image }
        return ObjectRemover.apply(removal, to: image, keepsLight: keepsLight)
    }
}

actor FaceMapCache {
    private var known: [(id: String, map: FaceMap)] = []
    func map(for id: String) -> FaceMap? { known.first { $0.id == id }?.map }
    /// Only the latest ones: a map holds several masks.
    func keep(_ map: FaceMap, for id: String) { known.removeAll { $0.id == id }; known.append((id, map)); if known.count > 12 { known.removeFirst() } }
}

/// Searching what covers a removed object takes about a second, so the latest results are kept.
actor RemovalCache {
    private struct Key: Hashable { var photoID: String; var strokes: [BrushStroke] }
    private var known: [(key: Key, task: Task<Removal?, Never>)] = []
    func removal(for photoID: String, _ strokes: [BrushStroke], find: @escaping @Sendable () -> Removal?) async -> Removal? {
        let key = Key(photoID: photoID, strokes: strokes)
        if let task = known.first(where: { $0.key == key })?.task { return await task.value }
        let task = Task.detached(priority: .userInitiated) { find() }
        known.append((key, task))
        if known.count > 24 { known.removeFirst() }
        let found = await task.value
        // The preview may have been missing only for now.
        if found == nil { known.removeAll { $0.key == key } }
        return found
    }
}

/// Finished JPEGs for the browser, so scrolling back does not compute them again.
final class FinishedImageCache: @unchecked Sendable {
    // `NSCache` is safe to use from several threads.
    private let cache = NSCache<NSString, NSData>()
    init() { cache.totalCostLimit = 150_000_000 }
    func data(for key: String) -> Data? { cache.object(forKey: key as NSString) as Data? }
    func keep(_ data: Data, for key: String) { cache.setObject(data as NSData, forKey: key as NSString, cost: data.count) }
}

extension ProjectEngine {
    /// Skin, eyes and teeth in a photo.
    public func faceMap(for photoID: String, faces: [Face]) async -> FaceMap {
        if let known = await faceMaps.map(for: photoID) { return known }
        guard let preview = previews.load(photoID, .preview) else { return FaceMap(parts: []) }
        let map = await FaceMap.create(for: preview, faces: faces)
        await faceMaps.keep(map, for: photoID)
        return map
    }

    public func aids(for photoID: String, _ a: Adjustments, _ snapshot: ProjectStore.Snapshot) async throws -> RenderAids {
        let faces = snapshot.faces[photoID] ?? []
        return RenderAids(mask: a.needsMask ? try await mask(for: photoID) : nil, faces: a.needsFaces ? await faceMap(for: photoID, faces: faces) : nil,
                          backdrop: a.backdrop?.image.flatMap(backdrop), strengths: Self.strengths(faces, people: snapshot.people), removal: try await removal(for: photoID, a.removals),
                          sky: a.needsSky ? try await sky(for: photoID) : nil)
    }

    /// What covers the painted places. It is found in the preview, so it is the same in every size.
    public func removal(for photoID: String, _ strokes: [BrushStroke]) async throws -> Removal? {
        guard !strokes.isEmpty else { return nil }
        // The first result stays, so later the photo looks the same with or without the model and in the export.
        let sum = SHA256.hash(data: try JSONEncoder().encode(strokes)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = store.masksURL.appending(path: "\(photoID)-\(sum).fill"), previews = previews
        let found = await removals.removal(for: photoID, strokes) {
            if let known = (try? Data(contentsOf: file)).flatMap(Removal.init(data:)) { return known }
            guard let preview = previews.load(photoID, .preview), let painted = BrushRaster.image(for: strokes, width: Double(preview.width), height: Double(preview.height)) else { return nil }
            let found = ObjectRemover.find(in: preview, painted: painted, imagine: Imagination.isAvailable ? { Imagination.fill($0, hole: $1) } : nil)
            Self.keepLatestFills(of: photoID, next: file)
            if let data = try? found?.data() { try? data.write(to: file, options: .atomic) }
            return found
        }
        // Without it the object would silently be back in the export.
        guard let found else { throw ImportError.unreadable }
        return found
    }

    /// Every further stroke leaves a file. Older ones are only needed for undo, and can be computed again.
    private static func keepLatestFills(of photoID: String, next file: URL) {
        let folder = file.deletingLastPathComponent()
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(photoID + "-") && $0.pathExtension == "fill" }
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        for old in files.sorted(by: { date($0) > date($1) }).dropFirst(9) { try? FileManager.default.removeItem(at: old) }
    }

    /// White where the sky is, computed once. `nil` if there is none.
    public func sky(for photoID: String) async throws -> CIImage? {
        let file = store.masksURL.appending(path: "\(photoID)-sky.png")
        if let known = CIImage(contentsOf: file, options: [.colorSpace: NSNull()]) { return known }
        // On another Mac the edit must not silently lose its sky.
        guard LocalModel.sky.isInstalled else { throw SkyError.noModel }
        guard let preview = previews.load(photoID, .preview) else { throw ImportError.unreadable }
        guard let mask = await Task.detached(priority: .userInitiated, operation: { SkyFinder.mask(for: preview) }).value else { return nil }
        if let target = CGImageDestinationCreateWithURL(file as CFURL, "public.png" as CFString, 1, nil) {
            CGImageDestinationAddImage(target, mask, nil)
            CGImageDestinationFinalize(target)
        }
        return CIImage(cgImage: mask, options: [.colorSpace: NSNull()])
    }

    // MARK: New backgrounds

    /// Copies a picture into the project, so it stays usable when the original moves. Returns its file name.
    public func addBackdrop(_ file: URL) throws -> String {
        guard let picture = EmbeddedPreview.load(file, maxPixel: 6000) else { throw DevelopError.unsupported }
        let name = "\(UUID().uuidString).jpg"
        try FileManager.default.createDirectory(at: store.backdropsURL, withIntermediateDirectories: true)
        guard let target = CGImageDestinationCreateWithURL(store.backdropsURL.appending(path: name) as CFURL, "public.jpeg" as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(target, picture, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw CocoaError(.fileWriteUnknown) }
        return name
    }

    public func backdrop(_ name: String) -> CIImage? { Self.isBackdropName(name) ? CIImage(contentsOf: store.backdropsURL.appending(path: name)) : nil }

    /// Edits can come from a project file of someone else, so the name must not lead anywhere else.
    static func isBackdropName(_ name: String) -> Bool { name.hasSuffix(".jpg") && UUID(uuidString: String(name.dropLast(4))) != nil }

    /// How strongly each face is retouched, as set for the person.
    public static func strengths(_ faces: [Face], people: [String: Person]) -> [String: Double] {
        Dictionary(faces.compactMap { face in face.personID.flatMap { people[$0]?.retouch }.map { (face.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// Blemishes that could be covered. The user decides which ones.
    public func suggestSpots(for photoID: String, faces: [Face]) async -> [RetouchSpot] {
        let map = await faceMap(for: photoID, faces: faces)
        guard !map.parts.isEmpty, let preview = previews.load(photoID, .preview), let pixels = PixelGrid(preview) else { return [] }
        return SpotFinder.suggest(in: pixels, map: map)
    }

    /// Lint on clothes that could be covered. The user decides here as well.
    public func suggestLint(for photoID: String, faces: [Face]) async -> [RetouchSpot] {
        let map = await faceMap(for: photoID, faces: faces)
        guard map.clothes != nil, let preview = previews.load(photoID, .preview) else { return [] }
        return await Task.detached(priority: .userInitiated) { PixelGrid(preview).map { SpotFinder.lint(in: $0, map: map) } ?? [] }.value
    }

    public func spot(in photoID: String, x: Double, y: Double, radius: Double) -> RetouchSpot? {
        previews.load(photoID, .preview).flatMap { PixelGrid($0) }.flatMap { SpotFinder.spot(x: x, y: y, radius: radius, in: $0) }
    }

    // MARK: Scenes

    /// Photos taken in the same scene, without exposure brackets, whose differences are intended.
    public static func scene(of photoID: String, in snapshot: ProjectStore.Snapshot) -> [String] {
        let brackets = Set(snapshot.groups.filter { $0.kind == .bracket }.flatMap(\.photoIDs))
        return (snapshot.groups.first { $0.kind == .scene && $0.photoIDs.contains(photoID) }?.photoIDs ?? []).filter { $0 != photoID && !brackets.contains($0) }
    }

    /// Brings photos to the look of one photo. Each gets the exposure and white balance it needs for that.
    public func matchScene(_ photoIDs: [String], to referenceID: String, mode: PowerMode, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> [Edit] {
        let snapshot = try store.snapshot(), wanted = Set(photoIDs + [referenceID])
        let items = Collector<(id: String, item: SceneMatching.Item)>(), done = Counter(0)
        await JobRunner.run(snapshot.photos.filter { wanted.contains($0.id) }, reason: "Fotos werden angeglichen", limit: JobRunner.backgroundLimit(mode: mode)) { [self] photo in
            autoreleasepool {
                let faces = (snapshot.faces[photo.id] ?? []).filter(\.isMain).map(\.rect), edit = snapshot.edits[photo.id]?.adjustments ?? .neutral
                if let image = unedited(photo, snapshot), let item = SceneMatching.Item(photoID: photo.id, camera: photo.cameraModel, edit: edit, image: image, faces: faces) {
                    items.append((photo.id, item))
                }
            }
            progress(done.increment())
        }
        guard let reference = items.values.first(where: { $0.id == referenceID })?.item else { throw DevelopError.unsupported }
        let matched = SceneMatching.match(items.values.filter { $0.id != referenceID }.map(\.item), to: reference)
        return matched.map { id, adjustments in
            var edit = snapshot.edits[id] ?? Edit(photoID: id)
            edit.adjustments = adjustments
            return edit
        }
    }

    /// Turns the color mood of any picture into a LUT that fits this photo.
    public func importReference(_ file: URL, for photoID: String) throws -> LUTRecord {
        let snapshot = try store.snapshot()
        guard let photo = snapshot.photos.first(where: { $0.id == photoID }), let image = unedited(photo, snapshot),
              let reference = EmbeddedPreview.load(file, maxPixel: 512), let cube = ReferenceLook.cube(from: image, to: CIImage(cgImage: reference)) else { throw DevelopError.unsupported }
        let name = file.deletingPathExtension().lastPathComponent
        let record = LUTRecord(name: name, fileName: "\(UUID().uuidString).cube", input: .rec709)
        try cube.text(title: name.filter { $0 != "\"" && !$0.isNewline }).write(to: store.lutsURL.appending(path: record.fileName), atomically: true, encoding: .utf8)
        try store.add(record)
        return record
    }

    // MARK: Captions

    /// Writes captions for photos that have none, or none of the user's own.
    public func writeCaptions(_ photoIDs: [String], progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        let snapshot = try store.snapshot()
        for (index, id) in photoIDs.enumerated() {
            try Task.checkCancellation()
            if snapshot.captions[id]?.byUser != true {
                let faces = (snapshot.faces[id] ?? []).filter(\.isMain), content = snapshot.contents[id]
                var names: [String] = []
                for face in faces { if let name = face.personID.flatMap({ snapshot.people[$0]?.name }), !names.contains(name) { names.append(name) } }
                let facts = CaptionFacts(labels: content?.labels ?? [], text: content?.text ?? "", names: names, faceCount: faces.count, location: snapshot.info.location)
                try store.save([await CaptionWriter.write(for: CaptionWriter.seesPhotos ? previews.load(id, .preview) : nil, photoID: id, facts: facts)])
            }
            progress(index + 1)
        }
    }

    /// Deletes all face data, and suggested captions that mention someone.
    public func deletePeople() throws {
        let snapshot = try store.snapshot(), names = snapshot.people.values.compactMap(\.name)
        try store.save(snapshot.captions.values.filter { !$0.byUser && $0.mentions(names) }.map { Caption(photoID: $0.photoID, text: "") })
        try store.deletePeople()
    }

    // MARK: Finished pictures

    /// A reduced JPEG with all edits and without any metadata, for browsers and offline galleries.
    public func finishedJPEG(_ photoID: String, longEdge: Int, watermark: String = "", snapshot given: ProjectStore.Snapshot? = nil) async throws -> Data? {
        let snapshot = try given ?? store.snapshot(), a = snapshot.edits[photoID]?.adjustments ?? .neutral
        let strengths = Self.strengths(snapshot.faces[photoID] ?? [], people: snapshot.people)
        let key = "\(photoID)-\(longEdge)-\(a.hashValue)-\(strengths.hashValue)-\(watermark)"
        if let known = finished.data(for: key) { return known }
        guard var image = try await finished(photoID, a, longEdge: longEdge, snapshot) else { return nil }
        let scale = Double(longEdge) / max(image.extent.width, image.extent.height)
        if scale < 1 { image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale]) }
        guard let data = Self.jpeg(watermark.isEmpty ? image : Exporter.watermarked(image, watermark, isLarge: true), quality: 0.82) else { return nil }
        finished.keep(data, for: key)
        return data
    }

    /// The finished photo for a client to keep, from the original file and without any metadata.
    /// - Parameter longEdge: `nil` for the full size.
    public func deliverable(_ photoID: String, longEdge: Int?) async throws -> Data? {
        let snapshot = try store.snapshot(), a = snapshot.edits[photoID]?.adjustments ?? .neutral
        guard let photo = snapshot.photos.first(where: { $0.id == photoID }), let source = snapshot.sources[photo.sourceID] else { return nil }
        let lut = try a.lutID.flatMap { id in snapshot.luts.first { $0.id == id } }.map { PreparedLUT(try cube(for: $0), input: $0.input) }
        let aids = try await aids(for: photoID, a, snapshot)
        var image = try open(photo, source: source, flat: lut.map { $0.input != .rec709 } ?? false).render(a, lut: lut, aids: aids)
        let scale: Double = longEdge.map { Double($0) / max(image.extent.width, image.extent.height) } ?? 1
        if scale < 1 { image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale]) }
        return Self.jpeg(image, quality: 0.92)
    }

    /// sRGB, because browsers and phones of clients handle nothing else reliably.
    private static func jpeg(_ image: CIImage, quality: Double) -> Data? {
        guard let pixels = Renderer.cgImage(image.cropped(to: image.extent.insetBy(dx: 0.01, dy: 0.01).integral), space: CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, pixels, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    private func finished(_ photoID: String, _ a: Adjustments, longEdge: Int, _ snapshot: ProjectStore.Snapshot) async throws -> CIImage? {
        let aids = try await aids(for: photoID, a, snapshot)
        let record = a.lutID.flatMap { id in snapshot.luts.first { $0.id == id } }
        let lut = try record.map { PreparedLUT(try cube(for: $0), input: $0.input) }
        // Edits of a RAW are made for the RAW, its camera JPEG would look different.
        if !a.isNeutral, let photo = snapshot.photos.first(where: { $0.id == photoID }), photo.rawPath != nil, let source = snapshot.sources[photo.sourceID],
           let opened = try? open(photo, source: source, longEdge: Double(max(longEdge, 512)), flat: lut.map { $0.input != .rec709 } ?? false) {
            return opened.render(a, lut: lut, aids: aids)
        }
        let isSmall = longEdge <= PreviewStore.Size.thumbnail.rawValue && a.crop == .full
        guard let preview = previews.load(photoID, isSmall ? .thumbnail : .preview) else { return nil }
        return Renderer.render(aids.retouched(CIImage(cgImage: preview), a), a, lut: lut, mask: aids.subject(a), sky: aids.sky(a), backdrop: aids.backdrop)
    }

    /// Small picture of a photo as it looks after editing, for grids and lists.
    public func editedThumbnail(_ photoID: String, _ a: Adjustments, _ snapshot: ProjectStore.Snapshot) async -> CGImage? {
        guard let image = try? await finished(photoID, a, longEdge: PreviewStore.Size.thumbnail.rawValue, snapshot) else { return nil }
        let scale = min(1, Double(PreviewStore.Size.thumbnail.rawValue) / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        return Renderer.cgImage(small.cropped(to: small.extent.insetBy(dx: 0.01, dy: 0.01).integral))
    }
}
