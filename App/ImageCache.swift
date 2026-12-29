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

extension ImageCache {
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
    @State private var image: CGImage?

    var body: some View {
        // Reserve the space, so nothing moves when the picture arrives.
        Rectangle().fill(.quaternary)
            .overlay {
                if let image = image ?? model.thumbnails.cached(photoID, .thumbnail) {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                }
            }
            .clipShape(.rect(cornerRadius: 6))
            // Runs again once a freshly imported photo has been analyzed.
            .task(id: "\(photoID)\(model.data.scores[photoID] != nil)") {
                image = await model.thumbnails.image(photoID, .thumbnail)
            }
            .accessibilityHidden(true)
    }
}
