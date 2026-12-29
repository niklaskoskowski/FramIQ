import FramIQCore

public enum SocialCrop: String, Codable, Sendable, CaseIterable, Identifiable {
    case square = "1:1", portrait = "4:5", story = "9:16"
    public var id: String { rawValue }
    public var aspect: Double {
        switch self {
        case .square: 1
        case .portrait: 4.0 / 5
        case .story: 9.0 / 16
        }
    }

    /// Largest crop of this shape inside `frame`, centered on the subject as far as the edges allow.
    public func rect(width: Int, height: Int, focusX: Double, focusY: Double, within frame: UnitRect = .full) -> UnitRect {
        guard width > 0, height > 0 else { return frame }
        let w = frame.width * Double(width), h = frame.height * Double(height)
        let cropWidth = min(w, h * aspect) / Double(width), cropHeight = min(h, w / aspect) / Double(height)
        let x = min(max(focusX - cropWidth / 2, frame.x), frame.x + frame.width - cropWidth)
        let y = min(max(focusY - cropHeight / 2, frame.y), frame.y + frame.height - cropHeight)
        return UnitRect(x: x, y: y, width: cropWidth, height: cropHeight)
    }
}
