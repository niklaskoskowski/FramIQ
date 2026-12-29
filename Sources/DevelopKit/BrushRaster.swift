import CoreGraphics
import Foundation
import FramIQCore
import Synchronization

/// Turns brush strokes into a picture of amounts. Always the same size, so preview and export use the very same mask.
public enum BrushRaster {
    private static let longEdge = 1536.0
    private struct Key: Hashable { var strokes: [BrushStroke]; var width: Int; var height: Int }
    private static let cache = Mutex<[(key: Key, image: CGImage)]>([])

    public static func image(for strokes: [BrushStroke], width: Double, height: Double) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let scale = longEdge / max(width, height), key = Key(strokes: strokes, width: max(1, Int((width * scale).rounded())), height: max(1, Int((height * scale).rounded())))
        if let known = find(key) { return known }
        guard let context = CGContext(data: nil, width: key.width, height: key.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        // While painting only the newest stroke changes.
        var open = strokes[...]
        if strokes.count > 1, let before = find(Key(strokes: Array(strokes.dropLast()), width: key.width, height: key.height)) {
            context.draw(before, in: CGRect(x: 0, y: 0, width: key.width, height: key.height))
            open = strokes.suffix(1)
        }
        for (index, stroke) in open.enumerated() {
            draw(stroke, in: context, width: Double(key.width), height: Double(key.height))
            if index == open.count - 2, let image = context.makeImage() { keep(image, Key(strokes: Array(strokes.dropLast()), width: key.width, height: key.height)) }
        }
        guard let image = context.makeImage() else { return nil }
        keep(image, key)
        return image
    }

    private static func find(_ key: Key) -> CGImage? { cache.withLock { $0.first { $0.key == key }?.image } }
    private static func keep(_ image: CGImage, _ key: Key) {
        cache.withLock { $0.removeAll { $0.key == key }; $0.append((key, image)); if $0.count > 16 { $0.removeFirst() } }
    }

    /// Dabs along the way. The lighter value wins, so overlapping dabs do not add up; erasing works the other way round.
    private static func draw(_ stroke: BrushStroke, in context: CGContext, width: Double, height: Double) {
        let radius = max(stroke.radius * max(width, height), 1), softness = min(max(stroke.softness, 0), 1), space = CGColorSpaceCreateDeviceGray()
        let steps = 12, start = 1 - max(softness, 0.05)
        var components: [CGFloat] = [], places: [CGFloat] = []
        for index in 0...steps {
            let t = Double(index) / Double(steps), value = 1 - t * t * (3 - 2 * t)
            places.append(start + (1 - start) * t)
            components += [stroke.erases ? 1 - value : value, 1]
        }
        guard let gradient = CGGradient(colorSpace: space, colorComponents: components, locations: places, count: places.count) else { return }
        context.setBlendMode(stroke.erases ? .darken : .lighten)
        func dab(_ x: Double, _ y: Double) {
            let center = CGPoint(x: x, y: height - y)
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: .drawsBeforeStartLocation)
        }
        var last: (x: Double, y: Double)?
        for index in stride(from: 0, to: stroke.points.count - 1, by: 2) {
            // Far outside nothing shows, but the way there would take forever.
            let point = (x: min(max(stroke.points[index], -1), 2) * width, y: min(max(stroke.points[index + 1], -1), 2) * height)
            if let last {
                let distance = hypot(point.x - last.x, point.y - last.y), count = max(1, Int((distance / max(radius * 0.15, 1)).rounded(.up)))
                for step in 1...count { dab(last.x + (point.x - last.x) * Double(step) / Double(count), last.y + (point.y - last.y) * Double(step) / Double(count)) }
            } else { dab(point.x, point.y) }
            last = point
        }
    }
}
