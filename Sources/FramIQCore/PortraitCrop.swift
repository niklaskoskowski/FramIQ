import Foundation

extension Adjustments {
    /// Where an area of the photo as it was taken ends up in the turned and straightened picture, before the crop.
    /// - Parameters width, height: size of the turned picture.
    public func framed(_ rect: UnitRect, width: Double, height: Double) -> UnitRect {
        let r = turned(rect)
        guard straighten != 0, width > 0, height > 0 else { return r }
        let angle = straighten * .pi / 180, zoom = cos(abs(angle)) + sin(abs(angle)) * max(width / height, height / width)
        let corners = [(r.x, r.y), (r.x + r.width, r.y), (r.x, r.y + r.height), (r.x + r.width, r.y + r.height)].map { x, y in
            let dx = (x - 0.5) * width, dy = (y - 0.5) * height
            return (x: (dx * cos(angle) - dy * sin(angle)) * zoom / width + 0.5, y: (dx * sin(angle) + dy * cos(angle)) * zoom / height + 0.5)
        }
        let left = corners.map(\.x).min()!, right = corners.map(\.x).max()!, top = corners.map(\.y).min()!, bottom = corners.map(\.y).max()!
        return UnitRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

extension UnitRect {
    /// The part inside the picture, `nil` if there is none.
    public var visible: UnitRect? {
        let left = max(x, 0), top = max(y, 0), right = min(x + width, 1), bottom = min(y + height, 1)
        return right > left && bottom > top ? UnitRect(x: left, y: top, width: right - left, height: bottom - top) : nil
    }
    public func contains(_ o: UnitRect, tolerance: Double = 1e-6) -> Bool {
        o.x >= x - tolerance && o.y >= y - tolerance && o.x + o.width <= x + width + tolerance && o.y + o.height <= y + height + tolerance
    }
    /// Partly inside and partly outside.
    public func cuts(_ o: UnitRect) -> Bool {
        let w = min(x + width, o.x + o.width) - max(x, o.x), h = min(y + height, o.y + o.height) - max(y, o.y)
        return w > 1e-6 && h > 1e-6 && !contains(o)
    }
}

/// How much of the people in a photo stays in the frame.
public enum PortraitCrop: String, Codable, Sendable, CaseIterable, Identifiable {
    case close, half, full
    public var id: String { rawValue }

    /// The whole head with hair, seen from a detected face, which reaches from the brows to the chin.
    public static func head(of face: UnitRect) -> UnitRect {
        UnitRect(x: face.x - face.width * 0.25, y: face.y - face.height * 0.5, width: face.width * 1.5, height: face.height * 1.6)
    }

    /// Space above the head and below the chin, in heights of a face.
    private var space: (above: Double, below: Double, side: Double) {
        switch self {
        case .close: (0.4, 1.3, 0.6)
        case .half: (0.6, 3.6, 1.1)
        case .full: (0.8, 7.4, 1.3)
        }
    }

    /// - Parameters:
    ///   - people: main faces, in the turned and straightened picture.
    ///   - heads: all heads in the picture. None of them is cut.
    ///   - bodies: whole people, where they were found.
    ///   - aspect: width divided by height, in pixels.
    /// - Returns: `nil` if nothing useful can be cut away.
    public func rect(people: [UnitRect], heads: [UnitRect], bodies: [UnitRect] = [], width: Double, height: Double, aspect: Double) -> UnitRect? {
        // Small figures belong to the scene, a crop around them would lose it.
        guard people.contains(where: { $0.height >= 0.05 }), width > 0, height > 0, aspect > 0 else { return nil }
        // From here on in pixels.
        func pixels(_ r: UnitRect) -> UnitRect { UnitRect(x: r.x * width, y: r.y * height, width: r.width * width, height: r.height * height) }
        let faces = people.map(pixels), space = space
        var left = Double.infinity, right = -Double.infinity, top = Double.infinity, bottom = -Double.infinity
        func include(_ r: UnitRect) { left = min(left, r.x); right = max(right, r.x + r.width); top = min(top, r.y); bottom = max(bottom, r.y + r.height) }
        for face in faces {
            let head = Self.head(of: face)
            include(UnitRect(x: face.x - face.width * space.side, y: head.y - face.height * space.above, width: face.width * (1 + 2 * space.side), height: 1))
            let body = bodies.map(pixels).filter { $0.x <= face.midX && $0.x + $0.width >= face.midX && $0.y <= face.midY && $0.y + $0.height >= face.midY }.min { $0.width < $1.width }
            if self == .full, let body { include(UnitRect(x: body.x, y: body.y, width: body.width, height: body.height + face.height * 0.5)) }
            else { include(UnitRect(x: face.midX, y: face.y, width: 0, height: face.height * (1 + space.below))) }
        }
        let visible = heads.compactMap(\.visible).map(pixels)
        // Below this size a crop is no longer good for a print.
        let smallest = min(1400, max(width, height) * 0.8)

        /// Grows the frame to the wanted shape around its content and moves it back into the picture.
        func shaped() -> UnitRect? {
            left = max(left, 0); top = max(top, 0); right = min(right, width); bottom = min(bottom, height)
            var w = max(right - left, (bottom - top) * aspect, aspect >= 1 ? smallest : smallest * aspect)
            var h = w / aspect
            if w > width { (w, h) = (width, width / aspect) }
            if h > height { (w, h) = (height * aspect, height) }
            // Content that does not fit into the shape cannot be framed.
            guard w >= right - left - 0.5, h >= bottom - top - 0.5 else { return nil }
            // Extra height goes below, so the head stays in the upper part.
            let x = min(max((left + right - w) / 2, 0), width - w), y = min(max(top - (h - (bottom - top)) * 0.25, 0), height - h)
            return UnitRect(x: x, y: y, width: w, height: h)
        }
        // Every step adds at least one head, so this ends.
        for _ in 0...visible.count {
            guard let frame = shaped() else { return nil }
            let result = UnitRect(x: frame.x / width, y: frame.y / height, width: frame.width / width, height: frame.height / height)
            let cut = visible.filter { frame.cuts($0) }
            if cut.isEmpty { return result.width * result.height < 0.9 ? result : nil }
            cut.forEach(include)
        }
        return nil
    }
}
