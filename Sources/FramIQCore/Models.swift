import Foundation

/// A folder that photos were imported from. Photos store paths relative to it,
/// so a project can move to another Mac by re-pointing its sources.
public struct Source: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var path: String
    public init(id: String = UUID().uuidString, path: String) { self.id = id; self.path = path }
    public var url: URL { URL(filePath: path, directoryHint: .isDirectory) }
}

/// One shot. RAW and camera JPEG of the same shot are a single photo.
public struct Photo: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var sourceID: String
    public var rawPath: String?
    public var jpegPath: String?
    public var capturedAt: Date?
    public var cameraMake: String?
    public var cameraModel: String?
    public var lens: String?
    public var iso: Double?
    public var aperture: Double?
    public var shutter: Double?
    public var focalLength: Double?
    public var width: Int
    public var height: Int
    /// Decoder that developed this RAW first. Pinned so a macOS update cannot change the look.
    public var rawDecoder: String?
    /// The photo this one is a virtual copy of. Both use the same files.
    public var copyOf: String?

    public init(id: String = UUID().uuidString, sourceID: String, rawPath: String? = nil, jpegPath: String? = nil,
                capturedAt: Date? = nil, cameraMake: String? = nil, cameraModel: String? = nil, lens: String? = nil,
                iso: Double? = nil, aperture: Double? = nil, shutter: Double? = nil, focalLength: Double? = nil,
                width: Int = 0, height: Int = 0, rawDecoder: String? = nil, copyOf: String? = nil) {
        self.copyOf = copyOf
        self.id = id; self.sourceID = sourceID; self.rawPath = rawPath; self.jpegPath = jpegPath
        self.capturedAt = capturedAt; self.cameraMake = cameraMake; self.cameraModel = cameraModel; self.lens = lens
        self.iso = iso; self.aperture = aperture; self.shutter = shutter; self.focalLength = focalLength
        self.width = width; self.height = height; self.rawDecoder = rawDecoder
    }

    public var primaryPath: String { rawPath ?? jpegPath ?? "" }
    public var fileName: String { (primaryPath as NSString).lastPathComponent }
    public var baseName: String { (fileName as NSString).deletingPathExtension }

    /// EV = log2(N² / t) − log2(ISO / 100)
    public var exposureValue: Double? {
        guard let aperture, let shutter, let iso, aperture > 0, shutter > 0, iso > 0 else { return nil }
        return log2(aperture * aperture / shutter) - log2(iso / 100)
    }
}

/// Rectangle in 0…1 image coordinates, origin top left.
public struct UnitRect: Codable, Sendable, Hashable {
    public var x, y, width, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public static let full = UnitRect(x: 0, y: 0, width: 1, height: 1)
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    public func intersectionOverUnion(_ o: UnitRect) -> Double {
        let w = min(x + width, o.x + o.width) - max(x, o.x)
        let h = min(y + height, o.y + o.height) - max(y, o.y)
        guard w > 0, h > 0 else { return 0 }
        return w * h / (width * height + o.width * o.height - w * h)
    }
}

public struct Face: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var photoID: String
    public var x, y, width, height: Double
    public var captureQuality: Double?
    /// 0 closed … 1 open. `nil` when the eyes could not be judged.
    public var eyesOpen: Double?
    public var sharpness: Double?
    /// Bystanders are not main faces and never count against a photo.
    public var isMain: Bool
    /// Only set when the user turned on people for this project.
    public var personID: String?

    public init(id: String = UUID().uuidString, photoID: String, rect: UnitRect, captureQuality: Double? = nil,
                eyesOpen: Double? = nil, sharpness: Double? = nil, isMain: Bool = false, personID: String? = nil) {
        self.id = id; self.personID = personID; self.photoID = photoID
        x = rect.x; y = rect.y; width = rect.width; height = rect.height
        self.captureQuality = captureQuality; self.eyesOpen = eyesOpen; self.sharpness = sharpness; self.isMain = isMain
    }
    public var rect: UnitRect { UnitRect(x: x, y: y, width: width, height: height) }
}

/// Measured values, all 0…1. `nil` means "could not be measured", never "good".
public struct Scores: Codable, Sendable, Hashable {
    public var photoID: String
    public var modelVersion: String
    public var aesthetics: Double?
    public var sharpness: Double?
    public var exposure: Double?
    public var faceQuality: Double?
    public var eyesOpen: Double?
    public var mainFaceCount: Int
    public var clippedHighlights: Double
    public var clippedShadows: Double
    public var isUtility: Bool
    /// Difference hash, bit pattern of a UInt64.
    public var imageHash: Int64?
    /// Where the subject is, for the loupe and for automatic crops.
    public var focusX: Double
    public var focusY: Double

    public init(photoID: String, modelVersion: String = "", aesthetics: Double? = nil, sharpness: Double? = nil,
                exposure: Double? = nil, faceQuality: Double? = nil, eyesOpen: Double? = nil, mainFaceCount: Int = 0,
                clippedHighlights: Double = 0, clippedShadows: Double = 0, isUtility: Bool = false,
                imageHash: Int64? = nil, focusX: Double = 0.5, focusY: Double = 0.5) {
        self.photoID = photoID; self.modelVersion = modelVersion; self.aesthetics = aesthetics
        self.sharpness = sharpness; self.exposure = exposure; self.faceQuality = faceQuality; self.eyesOpen = eyesOpen
        self.mainFaceCount = mainFaceCount; self.clippedHighlights = clippedHighlights
        self.clippedShadows = clippedShadows; self.isUtility = isUtility; self.imageHash = imageHash
        self.focusX = focusX; self.focusY = focusY
    }
}

public struct Embedding: Codable, Sendable, Hashable {
    public var photoID: String
    public var modelVersion: String
    public var vector: Data
    public init(photoID: String, modelVersion: String, values: [Float]) {
        self.photoID = photoID; self.modelVersion = modelVersion
        vector = values.withUnsafeBytes { Data($0) }
    }
    public var values: [Float] {
        [Float](unsafeUninitializedCapacity: vector.count / 4) { buffer, count in
            count = vector.copyBytes(to: buffer) / 4
        }
    }
}

public enum Verdict: String, Codable, Sendable, CaseIterable { case undecided, keep, reject }

/// A mark without a fixed meaning. Kept apart from the verdict.
public enum ColorLabel: String, Codable, Sendable, CaseIterable, Identifiable {
    case red, yellow, green, blue, purple
    public var id: String { rawValue }
}

public struct Decision: Codable, Sendable, Hashable {
    public var photoID: String
    public var verdict: Verdict
    public var stars: Int
    /// `true` once a person decided. Auto-cull never overrides these.
    public var byUser: Bool
    public var reason: String?
    public var color: ColorLabel?
    public init(photoID: String, verdict: Verdict = .undecided, stars: Int = 0, byUser: Bool = false, reason: String? = nil, color: ColorLabel? = nil) {
        self.photoID = photoID; self.verdict = verdict; self.stars = stars; self.byUser = byUser; self.reason = reason; self.color = color
    }
}

public enum GroupKind: String, Codable, Sendable, CaseIterable {
    case burst, bracket, panorama, similar, duplicate, scene
    /// Every photo is in exactly one of these.
    public static let series: Set<GroupKind> = [.burst, .bracket, .panorama]
    /// Frames that only work together, so none of them is ever rejected by the app.
    public var isSet: Bool { self == .bracket || self == .panorama }
}

/// How far the view moved between two photos taken with the same lens.
public struct ImageShift: Sendable, Hashable {
    /// Share of the picture's width and height; positive when the camera turned right or down.
    public var x, y: Double
    /// How well the photos match where they overlap, −1…1.
    public var match: Double
    /// The same without moving them.
    public var matchInPlace: Double
    public init(x: Double, y: Double, match: Double, matchInPlace: Double) { self.x = x; self.y = y; self.match = match; self.matchInPlace = matchInPlace }
}

public struct PhotoGroup: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: GroupKind
    public var photoIDs: [String]
    public init(id: String = UUID().uuidString, kind: GroupKind, photoIDs: [String]) {
        self.id = id; self.kind = kind; self.photoIDs = photoIDs
    }
}

/// Someone who appears in the project. Names only ever come from the user.
public struct Person: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String?
    public var isHidden: Bool
    /// How strongly this person is retouched, in percent of the setting of a photo. `nil` means 100.
    public var retouch: Double?
    /// How many photos of this person auto-cull keeps at least. `nil` means as many as for everyone.
    public var minimumKept: Int?
    public init(id: String = UUID().uuidString, name: String? = nil, isHidden: Bool = false, retouch: Double? = nil, minimumKept: Int? = nil) {
        self.id = id; self.name = name; self.isHidden = isHidden; self.retouch = retouch; self.minimumKept = minimumKept
    }
}

/// Which person a face belongs to.
public struct PersonTag: Codable, Sendable, Hashable {
    public var faceID: String
    public var personID: String?
    public init(faceID: String, personID: String?) { self.faceID = faceID; self.personID = personID }
}

/// What can be seen in a photo, for searching.
public struct PhotoContent: Codable, Sendable, Hashable {
    public var photoID: String
    public var modelVersion: String
    public var labels: [String]
    /// Text found in the picture, for example on signs.
    public var text: String
    public init(photoID: String, modelVersion: String, labels: [String] = [], text: String = "") {
        self.photoID = photoID; self.modelVersion = modelVersion; self.labels = labels; self.text = text
    }
}

/// One sentence and keywords for a photo.
public struct Caption: Codable, Sendable, Hashable {
    public var photoID: String
    public var text: String
    public var keywords: [String]
    /// `true` once a person wrote or changed it. The app never overwrites these.
    public var byUser: Bool
    public init(photoID: String, text: String = "", keywords: [String] = [], byUser: Bool = false) {
        self.photoID = photoID; self.text = text; self.keywords = keywords; self.byUser = byUser
    }
    public var isEmpty: Bool { text.isEmpty && keywords.isEmpty }
    public func mentions(_ names: [String]) -> Bool {
        let all = ([text] + keywords).joined(separator: " ")
        return names.contains { all.localizedCaseInsensitiveContains($0) }
    }
}

/// Photos released to a client under a random link, protected by a PIN.
public struct Share: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Unguessable part of the link.
    public var token: String
    public var pin: String
    public var title: String
    public var photoIDs: [String]
    public var createdAt: Date
    public var expiresAt: Date
    /// Handed over as a folder instead of a link. Never reachable through the server.
    public var isOffline: Bool
    public var settings: GallerySettings
    /// Web server that shows the gallery. `nil` for this Mac or a folder.
    public var siteID: String?
    /// When the web server got the last version completely.
    public var publishedAt: Date?
    public init(id: String = UUID().uuidString, token: String, pin: String, title: String, photoIDs: [String], createdAt: Date = .now, expiresAt: Date, isOffline: Bool = false,
                settings: GallerySettings = GallerySettings(), siteID: String? = nil) {
        self.settings = settings; self.siteID = siteID
        self.id = id; self.token = token; self.pin = pin; self.title = title; self.photoIDs = photoIDs
        self.createdAt = createdAt; self.expiresAt = expiresAt; self.isOffline = isOffline
    }
    public var isExpired: Bool { expiresAt <= .now }
    public func mayDownload(_ role: GalleryRole) -> Bool { settings.download != .off && (role == .client || settings.guestsMayDownload) }
}

/// What a client chose. Kept apart from the photographer's own decisions and stars.
public struct ClientPick: Codable, Sendable, Hashable {
    public var shareID: String
    public var photoID: String
    public var isLiked: Bool
    public var comment: String
    public init(shareID: String, photoID: String, isLiked: Bool = false, comment: String = "") {
        self.shareID = shareID; self.photoID = photoID; self.isLiked = isLiked; self.comment = comment
    }
}

/// Details about the whole project.
public struct ProjectInfo: Codable, Sendable, Hashable {
    /// Identifies the project even after it was moved or renamed.
    public var id: String
    public var createdAt: Date
    public var client = ""
    public var location = ""
    public var notes = ""
    public var recognizesPeople = false
    /// Where the user keeps the portable project file.
    public var filePath: String?
    public init(id: String = UUID().uuidString, createdAt: Date = .now) { self.id = id; self.createdAt = createdAt }
}
