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

/// A blemish covered with skin from right next to it. Positions are 0…1 in the uncropped photo, sizes relative to its long edge.
public struct RetouchSpot: Codable, Sendable, Hashable {
    public var x, y, radius: Double
    /// Center of the area that covers the spot.
    public var sourceX, sourceY: Double
    public init(x: Double, y: Double, radius: Double, sourceX: Double, sourceY: Double) {
        self.x = x; self.y = y; self.radius = radius; self.sourceX = sourceX; self.sourceY = sourceY
    }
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
    /// Stops, −2…2.
    public var subjectExposure = 0.0
    public var backgroundExposure = 0.0
    public var backgroundSaturation = 0.0
    public var backgroundBlur = 0.0
    /// Retouching, 0…100.
    public var skinSmoothing = 0.0
    public var eyeBrightness = 0.0
    public var teethWhitening = 0.0
    public var spots: [RetouchSpot] = []
    /// Shows the photo as the lens drew it. Off by default, so lens errors are corrected wherever the lens is known.
    public var keepsLensErrors = false

    public init() {}
    public static let linearCurve = [0, 0.25, 0.5, 0.75, 1]
    public static let neutral = Adjustments()
    public var isNeutral: Bool { self == .neutral }
    /// Whether the subject has to be separated from the background.
    public var needsMask: Bool { subjectExposure != 0 || backgroundExposure != 0 || backgroundSaturation != 0 || backgroundBlur != 0 }

    /// Whether faces have to be located in the photo.
    public var needsFaces: Bool { skinSmoothing != 0 || eyeBrightness != 0 || teethWhitening != 0 }

    /// Everything except framing and single spots, for copying a look to other photos.
    public func look(keepingFramingOf other: Adjustments) -> Adjustments {
        var copy = self
        copy.crop = other.crop
        copy.straighten = other.straighten
        copy.spots = other.spots
        copy.keepsLensErrors = other.keepsLensErrors
        return copy
    }
}

extension Adjustments {
    /// Missing values stay neutral, so edits from older versions remain readable.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<Value: Decodable>(_ key: CodingKeys, _ path: WritableKeyPath<Adjustments, Value>) throws {
            if let value = try values.decodeIfPresent(Value.self, forKey: key) { self[keyPath: path] = value }
        }
        self.init()
        try read(.exposure, \.exposure); try read(.temperature, \.temperature); try read(.tint, \.tint)
        try read(.contrast, \.contrast); try read(.highlights, \.highlights); try read(.shadows, \.shadows)
        try read(.saturation, \.saturation); try read(.curve, \.curve); try read(.bands, \.bands)
        try read(.grain, \.grain); try read(.vignette, \.vignette); try read(.useCameraLook, \.useCameraLook)
        lutID = try values.decodeIfPresent(String.self, forKey: .lutID)
        try read(.lutStrength, \.lutStrength); try read(.crop, \.crop); try read(.straighten, \.straighten)
        try read(.subjectExposure, \.subjectExposure); try read(.backgroundExposure, \.backgroundExposure)
        try read(.backgroundSaturation, \.backgroundSaturation); try read(.backgroundBlur, \.backgroundBlur)
        try read(.skinSmoothing, \.skinSmoothing); try read(.eyeBrightness, \.eyeBrightness)
        try read(.teethWhitening, \.teethWhitening); try read(.spots, \.spots)
        try read(.keepsLensErrors, \.keepsLensErrors)
        guard curve.count == Self.linearCurve.count, bands.count == HueBand.allCases.count else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Wrong number of curve points or color bands"))
        }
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
