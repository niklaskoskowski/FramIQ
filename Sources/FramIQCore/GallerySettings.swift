import Foundation

/// How a client gallery looks and what its visitors may do. The Mac, a folder and a web server all use this description.
public struct GallerySettings: Codable, Sendable, Hashable {
    public struct Album: Codable, Sendable, Hashable {
        public var title: String
        public var photoIDs: [String]
        public init(title: String, photoIDs: [String]) { self.title = title; self.photoIDs = photoIDs }
    }
    public enum Language: String, Codable, Sendable, CaseIterable { case automatic, german, english }
    /// Size of downloaded photos.
    public enum Download: String, Codable, Sendable, CaseIterable {
        case off, web, full
        public static let webEdge = 2048
    }

    public var albums: [Album] = []
    /// Photos of people with a name, to filter by. Only names and lists of photos, never anything about faces.
    public var people: [Album] = []
    public var coverID: String?
    /// Encoded sRGB like `0a64d6`.
    public var accent: String?
    /// PNG.
    public var logo: Data?
    public var language = Language.automatic
    /// Written on the photos in the gallery, not on downloads.
    public var watermark = ""
    public var download = Download.off
    /// Asked for once before the first download.
    public var downloadPIN: String?
    /// How many different photos may be downloaded.
    public var downloadLimit: Int?
    /// Guests see the photos but do not choose or comment.
    public var guestPIN: String?
    public var guestsMayDownload = false

    public init() {}

    private enum CodingKeys: String, CodingKey { case albums, people, coverID, accent, logo, language, watermark, download, downloadPIN, downloadLimit, guestPIN, guestsMayDownload }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        albums = try values.decodeIfPresent([Album].self, forKey: .albums) ?? []
        people = try values.decodeIfPresent([Album].self, forKey: .people) ?? []
        coverID = try values.decodeIfPresent(String.self, forKey: .coverID)
        accent = try values.decodeIfPresent(String.self, forKey: .accent)
        logo = try values.decodeIfPresent(Data.self, forKey: .logo)
        language = try values.decodeIfPresent(Language.self, forKey: .language) ?? .automatic
        watermark = try values.decodeIfPresent(String.self, forKey: .watermark) ?? ""
        download = try values.decodeIfPresent(Download.self, forKey: .download) ?? .off
        downloadPIN = try values.decodeIfPresent(String.self, forKey: .downloadPIN)
        downloadLimit = try values.decodeIfPresent(Int.self, forKey: .downloadLimit)
        guestPIN = try values.decodeIfPresent(String.self, forKey: .guestPIN)
        guestsMayDownload = try values.decodeIfPresent(Bool.self, forKey: .guestsMayDownload) ?? false
    }
}

public enum GalleryRole: String, Codable, Sendable { case client, guest }

/// What happened in a gallery.
public struct GalleryActivity: Codable, Sendable, Hashable {
    public var shareID: String
    /// Successful sign-ins.
    public var visits = 0
    public var lastVisit: Date?
    /// Every photo counts once, however often it is downloaded.
    public var downloaded: [String] = []
    public init(shareID: String) { self.shareID = shareID }
}

/// Everything the page of a gallery needs to draw itself, the same from the Mac, a folder and a web server.
public struct GalleryPage: Codable, Sendable {
    public struct Item: Codable, Sendable {
        public var id: String
        public var width: Int
        public var height: Int
        public var isLiked: Bool
        public var comment: String
        public init(id: String, width: Int, height: Int, isLiked: Bool = false, comment: String = "") {
            self.id = id; self.width = width; self.height = height; self.isLiked = isLiked; self.comment = comment
        }
    }
    public struct Downloads: Codable, Sendable {
        public var needsPIN: Bool
        public var limit: Int?
        public var used: Int
    }
    /// Only for galleries in a folder, to match the answer with the gallery.
    public var id: String?
    public var title: String
    public var role: GalleryRole
    public var accent: String?
    public var hasLogo: Bool
    public var cover: String?
    public var albums: [GallerySettings.Album]
    public var people: [GallerySettings.Album]
    public var photos: [Item]
    public var downloads: Downloads?

    public init(_ share: Share, photos: [Item], role: GalleryRole, isUnlocked: Bool = false, used: Int = 0) {
        let settings = share.settings, known = Set(photos.map(\.id))
        id = share.isOffline ? share.id : nil
        title = share.title
        self.role = role
        accent = settings.accent
        hasLogo = settings.logo != nil
        cover = settings.coverID.flatMap { known.contains($0) ? $0 : nil }
        func shown(_ albums: [GallerySettings.Album]) -> [GallerySettings.Album] { albums.map { .init(title: $0.title, photoIDs: $0.photoIDs.filter(known.contains)) }.filter { !$0.photoIDs.isEmpty } }
        (albums, people) = (shown(settings.albums), shown(settings.people))
        // A guest does not learn what the client chose.
        self.photos = role == .client ? photos : photos.map { .init(id: $0.id, width: $0.width, height: $0.height) }
        if share.mayDownload(role) { downloads = .init(needsPIN: settings.downloadPIN != nil && !isUnlocked, limit: settings.downloadLimit, used: used) }
    }
}
