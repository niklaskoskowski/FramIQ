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
