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

/// A color added to dark, medium or bright areas.
public struct ToneColor: Codable, Sendable, Hashable {
    /// Degrees, 0…360.
    public var hue = 0.0
    /// 0…100. Without it the hue has no effect.
    public var strength = 0.0
    public var luminance = 0.0
    public init(hue: Double = 0, strength: Double = 0, luminance: Double = 0) { self.hue = hue; self.strength = strength; self.luminance = luminance }
    public var isNeutral: Bool { strength == 0 && luminance == 0 }
}

public struct Grading: Codable, Sendable, Hashable {
    public var shadows = ToneColor(), midtones = ToneColor(), highlights = ToneColor()
    public init() {}
    public var isNeutral: Bool { shadows.isNeutral && midtones.isNeutral && highlights.isNeutral }
}

/// One movement of the brush. Positions are 0…1 in the photo as it was taken, the radius is relative to its long edge.
public struct BrushStroke: Codable, Sendable, Hashable {
    /// x and y in turn.
    public var points: [Double]
    public var radius: Double
    /// 0 hard … 1 fully soft.
    public var softness: Double
    public var erases: Bool
    public init(points: [Double] = [], radius: Double, softness: Double = 0.7, erases: Bool = false) {
        self.points = points; self.radius = radius; self.softness = softness; self.erases = erases
    }
    public mutating func add(x: Double, y: Double) { points += [(x * 10_000).rounded() / 10_000, (y * 10_000).rounded() / 10_000] }
}

/// A painted area with its own adjustments.
public struct BrushMask: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var strokes: [BrushStroke] = []
    /// Everything except the painted area.
    public var isInverted = false
    public var exposure = 0.0
    public var contrast = 0.0
    public var temperature = 0.0
    public var saturation = 0.0
    public init(id: String = UUID().uuidString) { self.id = id }
    public var hasEffect: Bool { exposure != 0 || contrast != 0 || temperature != 0 || saturation != 0 }
}

/// Finer retouching of faces, each 0…100.
public struct Retouch: Codable, Sendable, Hashable {
    public var shine = 0.0, redness = 0.0, darkCircles = 0.0, eyeWhites = 0.0
    public var foreheadLines = 0.0, eyeLines = 0.0, frownLines = 0.0, neckLines = 0.0
    /// Brings the neck closer to the color of the face.
    public var neckTone = 0.0
    /// Evens out light and shadow on the skin without touching its color.
    public var dodgeBurn = 0.0
    /// Shadow below the jaw. The shape of the face stays as it is.
    public var jawLine = 0.0
    public var glassesGlare = 0.0, flyawayHair = 0.0
    /// Softens creases in clothes.
    public var clothes = 0.0
    public init() {}
    public var isNeutral: Bool { self == Retouch() }

    /// Ready-made strengths for all faces.
    public enum Amount: CaseIterable, Sendable { case light, strong }

    private enum CodingKeys: String, CodingKey { case shine, redness, darkCircles, eyeWhites, foreheadLines, eyeLines, frownLines, neckLines, neckTone, dodgeBurn, jawLine, glassesGlare, flyawayHair, clothes }
    private static var paths: [(CodingKeys, WritableKeyPath<Retouch, Double>)] {
        [(.shine, \.shine), (.redness, \.redness), (.darkCircles, \.darkCircles), (.eyeWhites, \.eyeWhites), (.foreheadLines, \.foreheadLines),
         (.eyeLines, \.eyeLines), (.frownLines, \.frownLines), (.neckLines, \.neckLines), (.neckTone, \.neckTone), (.dodgeBurn, \.dodgeBurn),
         (.jawLine, \.jawLine), (.glassesGlare, \.glassesGlare), (.flyawayHair, \.flyawayHair), (.clothes, \.clothes)]
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        for (key, path) in Self.paths { if let value = try values.decodeIfPresent(Double.self, forKey: key) { self[keyPath: path] = value } }
    }
}

/// Something else behind the subject.
public struct Backdrop: Codable, Sendable, Hashable {
    /// Encoded sRGB, 0…1.
    public var red, green, blue: Double
    /// File in the project, shown instead of the color.
    public var image: String?
    /// Soft shadow of the subject, 0…100.
    public var shadow: Double
    public init(red: Double = 0.85, green: Double = 0.85, blue: Double = 0.85, image: String? = nil, shadow: Double = 40) {
        self.red = red; self.green = green; self.blue = blue; self.image = image; self.shadow = shadow
    }
}

/// Groups of settings that can be copied or saved on their own.
public enum AdjustmentPart: String, Codable, Sendable, CaseIterable, Identifiable {
    case light, whiteBalance, color, detail, look, effects, subject, retouch, masks, framing
    public var id: String { rawValue }
    /// Everything that is not tied to a single photo.
    public static let lookParts: Set<AdjustmentPart> = Set(allCases).subtracting([.masks, .framing])
}

/// A saved set of adjustments, usable in every project.
public struct Preset: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var parts: Set<AdjustmentPart>
    public var adjustments: Adjustments
    /// LUTs belong to a project, so a preset brings its own along.
    public struct LUT: Codable, Sendable, Hashable {
        public var record: LUTRecord
        public var cube: String
        public init(record: LUTRecord, cube: String) { self.record = record; self.cube = cube }
    }
    public var lut: LUT?
    public init(id: String = UUID().uuidString, name: String, parts: Set<AdjustmentPart>, adjustments: Adjustments) {
        self.id = id; self.name = name; self.parts = parts; self.adjustments = Adjustments.neutral.taking(parts, from: adjustments)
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
    public var whites = 0.0
    public var blacks = 0.0
    /// Saturation that spares strong colors and skin.
    public var vibrance = 0.0
    public var grading = Grading()
    /// 0…100.
    public var sharpening = 0.0
    public var noiseReduction = 0.0
    /// Quarter turns clockwise, 0…3. Mirroring comes after turning.
    public var quarterTurns = 0
    public var isMirrored = false
    public var brushes: [BrushMask] = []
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
    /// Only the sky. Exposure in stops.
    public var skyExposure = 0.0
    public var skyContrast = 0.0
    public var skyTemperature = 0.0
    public var skySaturation = 0.0
    /// Retouching, 0…100.
    public var skinSmoothing = 0.0
    public var eyeBrightness = 0.0
    public var teethWhitening = 0.0
    public var retouch = Retouch()
    public var backdrop: Backdrop?
    public var spots: [RetouchSpot] = []
    /// Painted places whose content disappears.
    public var removals: [BrushStroke] = []
    /// Shows the photo as the lens drew it. Off by default, so lens errors are corrected wherever the lens is known.
    public var keepsLensErrors = false

    public init() {}
    public static let linearCurve = [0, 0.25, 0.5, 0.75, 1]
    public static let neutral = Adjustments()
    public var isNeutral: Bool { self == .neutral }
    /// Whether the subject has to be separated from the background.
    public var needsMask: Bool { subjectExposure != 0 || backgroundExposure != 0 || backgroundSaturation != 0 || backgroundBlur != 0 || backdrop != nil }

    /// Whether the sky has to be found. A new background has none of it.
    public var needsSky: Bool { backdrop == nil && (skyExposure != 0 || skyContrast != 0 || skyTemperature != 0 || skySaturation != 0) }

    /// Only has an effect with a new background.
    public var backdropShadow: Double { get { backdrop?.shadow ?? Backdrop().shadow } set { backdrop?.shadow = newValue } }

    /// Whether faces have to be located in the photo.
    public var needsFaces: Bool { skinSmoothing != 0 || eyeBrightness != 0 || teethWhitening != 0 || !retouch.isNeutral }

    /// Retouches everything that differs from day to day. Wrinkles are only softened, moles and scars stay.
    public func retouched(_ amount: Retouch.Amount) -> Adjustments {
        var copy = self, r = Retouch()
        let isStrong = amount == .strong
        (copy.skinSmoothing, copy.eyeBrightness, copy.teethWhitening) = isStrong ? (50, 35, 40) : (25, 15, 20)
        (r.shine, r.redness, r.darkCircles, r.eyeWhites) = isStrong ? (70, 70, 65, 50) : (40, 40, 35, 25)
        (r.foreheadLines, r.eyeLines, r.frownLines, r.neckLines) = isStrong ? (50, 40, 50, 40) : (0, 0, 0, 0)
        (r.neckTone, r.dodgeBurn) = isStrong ? (40, 45) : (0, 20)
        copy.retouch = r
        return copy
    }

    /// Everything except framing, painted areas and single spots, for copying a look to other photos.
    public func look(keepingFramingOf other: Adjustments) -> Adjustments { other.taking(AdjustmentPart.lookParts, from: self) }

    /// Replaces some groups of settings. Covered and removed things and the lens correction always stay with their photo.
    public func taking(_ parts: Set<AdjustmentPart>, from other: Adjustments) -> Adjustments {
        var copy = self
        func take<each Value>(_ paths: repeat WritableKeyPath<Adjustments, each Value>) { repeat copy[keyPath: each paths] = other[keyPath: each paths] }
        for part in parts {
            switch part {
            case .light: take(\.exposure, \.contrast, \.highlights, \.shadows, \.whites, \.blacks, \.curve)
            case .whiteBalance: take(\.temperature, \.tint)
            case .color: take(\.saturation, \.vibrance, \.bands, \.grading)
            case .detail: take(\.sharpening, \.noiseReduction)
            case .look: take(\.useCameraLook, \.lutID, \.lutStrength)
            case .effects: take(\.grain, \.vignette)
            case .subject: take(\.subjectExposure, \.backgroundExposure, \.backgroundSaturation, \.backgroundBlur, \.backdrop, \.skyExposure, \.skyContrast, \.skyTemperature, \.skySaturation)
            case .retouch: take(\.skinSmoothing, \.eyeBrightness, \.teethWhitening, \.retouch)
            case .masks: take(\.brushes)
            case .framing: take(\.crop, \.straighten, \.quarterTurns, \.isMirrored)
            }
        }
        return copy
    }

    // MARK: Turning

    public var isTurned: Bool { quarterTurns != 0 || isMirrored }
    /// Width and height trade places.
    public var isOnItsSide: Bool { quarterTurns % 2 != 0 }

    /// Turns the photo as it is seen now, together with its crop.
    public mutating func turn(clockwise: Bool) {
        quarterTurns = (quarterTurns + (clockwise == isMirrored ? 3 : 1)) % 4
        let c = crop
        guard c != .full else { return }
        crop = clockwise ? UnitRect(x: 1 - c.y - c.height, y: c.x, width: c.height, height: c.width) : UnitRect(x: c.y, y: 1 - c.x - c.width, width: c.height, height: c.width)
    }

    public mutating func mirror() {
        isMirrored.toggle()
        straighten = -straighten
        if crop != .full { crop.x = 1 - crop.x - crop.width }
    }

    /// Where a place of the original photo is after turning and mirroring.
    public func turned(x: Double, y: Double) -> (x: Double, y: Double) {
        var (x, y) = (x, y)
        for _ in 0..<quarterTurns { (x, y) = (1 - y, x) }
        return (isMirrored ? 1 - x : x, y)
    }

    public func turned(_ rect: UnitRect) -> UnitRect {
        let a = turned(x: rect.x, y: rect.y), b = turned(x: rect.x + rect.width, y: rect.y + rect.height)
        return UnitRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The other way round: from the turned picture to the original photo.
    public func original(x: Double, y: Double) -> (x: Double, y: Double) {
        var (x, y) = (isMirrored ? 1 - x : x, y)
        for _ in 0..<quarterTurns { (x, y) = (y, 1 - x) }
        return (x, y)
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
        try read(.skyExposure, \.skyExposure); try read(.skyContrast, \.skyContrast)
        try read(.skyTemperature, \.skyTemperature); try read(.skySaturation, \.skySaturation)
        try read(.skinSmoothing, \.skinSmoothing); try read(.eyeBrightness, \.eyeBrightness)
        try read(.teethWhitening, \.teethWhitening); try read(.spots, \.spots); try read(.removals, \.removals)
        try read(.retouch, \.retouch)
        backdrop = try values.decodeIfPresent(Backdrop.self, forKey: .backdrop)
        try read(.keepsLensErrors, \.keepsLensErrors)
        try read(.whites, \.whites); try read(.blacks, \.blacks); try read(.vibrance, \.vibrance); try read(.grading, \.grading)
        try read(.sharpening, \.sharpening); try read(.noiseReduction, \.noiseReduction)
        try read(.quarterTurns, \.quarterTurns); try read(.isMirrored, \.isMirrored); try read(.brushes, \.brushes)
        quarterTurns = (quarterTurns % 4 + 4) % 4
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
