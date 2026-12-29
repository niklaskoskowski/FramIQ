import AppKit
import Engine
import SwiftUI

/// Previews in memory, limited by the Mac's RAM tier. `NSCache` also shrinks by itself under memory pressure.
@MainActor
final class ImageCache {
    var store: PreviewStore?
    private let cache = NSCache<NSString, CGImage>()

    init() { cache.totalCostLimit = PerformanceTier.current.previewCacheBytes }
    func clear() { cache.removeAllObjects(); store = nil }

    func cached(_ id: String, _ size: PreviewStore.Size) -> CGImage? { cache.object(forKey: "\(id)-\(size.rawValue)" as NSString) }

    func image(_ id: String, _ size: PreviewStore.Size) async -> CGImage? {
        if let image = cached(id, size) { return image }
        guard let store else { return nil }
        let image = await Task.detached(priority: .userInitiated) { store.load(id, size) }.value
        if let image { cache.setObject(image, forKey: "\(id)-\(size.rawValue)" as NSString, cost: image.bytesPerRow * image.height) }
        return image
    }
}

/// Lets only a few pictures be computed at the same time.
private actor Gate {
    private var free = 3
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func enter() async { if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } } }
    func leave() { if waiting.isEmpty { free += 1 } else { waiting.removeLast().resume() } }
}

extension ImageCache {
    private static let gate = Gate()
    private static func key(_ id: String, _ adjustments: Adjustments) -> NSString { "edited-\(id)-\(adjustments.hashValue)" as NSString }

    func cachedEdited(_ id: String, _ adjustments: Adjustments) -> CGImage? { cache.object(forKey: Self.key(id, adjustments)) }

    /// The photo as it looks after editing.
    func edited(_ id: String, _ adjustments: Adjustments, _ engine: ProjectEngine, _ data: ProjectStore.Snapshot) async -> CGImage? {
        if let known = cachedEdited(id, adjustments) { return known }
        await Self.gate.enter()
        // Scrolled past in the meantime.
        let image = Task.isCancelled ? nil : await Task.detached(priority: .utility) { await engine.editedThumbnail(id, adjustments, data) }.value
        await Self.gate.leave()
        if let image { cache.setObject(image, forKey: Self.key(id, adjustments), cost: image.bytesPerRow * image.height) }
        return image
    }

    func face(_ face: Face) async -> CGImage? {
        let key = "face-\(face.id)" as NSString
        if let known = cache.object(forKey: key) { return known }
        guard let store else { return nil }
        let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let photo = store.load(face.photoID, .preview), let crop = photo.cropping(to: face.square(in: photo)) else { return nil }
            // A small copy, so the large picture can be released.
            let side = min(crop.width, 256)
            guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.interpolationQuality = .high
            context.draw(crop, in: CGRect(x: 0, y: 0, width: side, height: side))
            return context.makeImage()
        }.value
        if let image { cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
        return image
    }
}

extension Face {
    /// Square around the face, moved inward at the edges so it stays square.
    nonisolated func square(in image: CGImage) -> CGRect {
        let w = Double(image.width), h = Double(image.height), side = min(max(width * w, height * h) * 1.4, w, h)
        return CGRect(x: min(max(rect.midX * w - side / 2, 0), w - side), y: min(max(rect.midY * h - side / 2, 0), h - side), width: side, height: side)
    }
}

struct FacePicture: View {
    @Environment(AppModel.self) private var model
    let face: Face
    @State private var image: CGImage?

    var body: some View {
        Circle().fill(.quaternary)
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .clipShape(.circle)
            .task(id: face.id) { image = await model.thumbnails.face(face) }
            .accessibilityHidden(true)
    }
}

struct Thumbnail: View {
    @Environment(AppModel.self) private var model
    let photoID: String
    /// Shows these adjustments instead of the saved ones.
    var preview: Adjustments?
    /// Shows the whole picture instead of filling the space.
    var showsAll = false
    @State private var image: CGImage?

    private struct Key: Equatable { var id: String; var isAnalyzed: Bool; var adjustments: Adjustments? }

    var body: some View {
        let edit = (preview ?? model.data.edits[photoID]?.adjustments).flatMap { $0.isNeutral ? nil : $0 }
        // Reserve the space, so nothing moves when the picture arrives.
        Rectangle().fill(showsAll ? AnyShapeStyle(.clear) : AnyShapeStyle(.quaternary))
            .overlay {
                if let image = image ?? edit.flatMap({ model.thumbnails.cachedEdited(photoID, $0) }) ?? model.thumbnails.cached(photoID, .thumbnail) {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: showsAll ? .fit : .fill)
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            // Runs again once a freshly imported photo has been analyzed.
            .task(id: Key(id: photoID, isAnalyzed: model.data.scores[photoID] != nil, adjustments: edit)) {
                guard let edit, let engine = model.engine else { image = await model.thumbnails.image(photoID, .thumbnail); return }
                if image == nil { image = await model.thumbnails.image(photoID, .thumbnail) }
                if let edited = await model.thumbnails.edited(photoID, edit, engine, model.data), !Task.isCancelled { image = edited }
            }
            .accessibilityHidden(true)
    }
}
