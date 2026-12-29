import Foundation

public enum HueBand: Int, Codable, Sendable, CaseIterable {
    case red, orange, yellow, green, aqua, blue, purple, magenta
    /// Center of the band in degrees.
    public var center: Double { [0, 30, 60, 120, 180, 230, 270, 315][rawValue] }
}

public struct BandShift: Codable, Sendable, Hashable {
    public var hue = 0.0, saturation = 0.0, luminance = 0.0
    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = hue; self.saturation = saturation; self.luminance = luminance
    }
    public var isNeutral: Bool { hue == 0 && saturation == 0 && luminance == 0 }
}

/// All edits of one photo. Exposure is in stops, every other slider runs −100…100 (or 0…100).
public struct Adjustments: Codable, Sendable, Hashable {
    public var exposure = 0.0
    public var temperature = 0.0
    public var tint = 0.0
    public var contrast = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var saturation = 0.0
    /// Output values at inputs 0, ¼, ½, ¾ and 1.
    public var curve: [Double] = Adjustments.linearCurve
    public var bands = [BandShift](repeating: BandShift(), count: HueBand.allCases.count)
    public var grain = 0.0
    public var vignette = 0.0
    public var useCameraLook = false
    public var lutID: String?
    public var lutStrength = 100.0
    public var crop = UnitRect.full
    /// Degrees, −45…45.
    public var straighten = 0.0

    public init() {}
    public static let linearCurve = [0, 0.25, 0.5, 0.75, 1]
    public static let neutral = Adjustments()
    public var isNeutral: Bool { self == .neutral }

    /// Everything except framing, for copying a look to other photos.
    public func look(keepingFramingOf other: Adjustments) -> Adjustments {
        var copy = self
        copy.crop = other.crop
        copy.straighten = other.straighten
        return copy
    }
}

public struct Edit: Codable, Sendable, Hashable {
    public var photoID: String
    public var adjustments: Adjustments
    /// Marked as done by the user. Only finished edits may later train a style.
    public var finished: Bool
    public init(photoID: String, adjustments: Adjustments = .neutral, finished: Bool = false) {
        self.photoID = photoID; self.adjustments = adjustments; self.finished = finished
    }
}

/// What a LUT expects as input. With the wrong one, colors are wrong.
public enum LUTInput: String, Codable, Sendable, CaseIterable, Identifiable {
    case rec709, fLog2, sLog3
    public var id: String { rawValue }
}

public struct LUTRecord: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var fileName: String
    public var input: LUTInput
    public init(id: String = UUID().uuidString, name: String, fileName: String, input: LUTInput) {
        self.id = id; self.name = name; self.fileName = fileName; self.input = input
    }
}
