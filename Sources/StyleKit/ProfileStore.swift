import Foundation
import FramIQCore

/// What was learned belongs to the user, not to a project, and stays on this Mac unless they save it to a file.
public struct ProfileStore: Sendable {
    let folder: URL
    public static let standard = ProfileStore(folder: URL.applicationSupportDirectory.appending(path: "FramIQ/Learned", directoryHint: .isDirectory))
    public init(folder: URL) { self.folder = folder }
    private var tasteFile: URL { folder.appending(path: "taste.json") }
    private var styleFile: URL { folder.appending(path: "style.json") }

    public func loadTaste() -> Taste { read(tasteFile) ?? Taste() }
    public func loadStyle() -> Style { read(styleFile) ?? Style() }
    public func save(_ taste: Taste) throws { try write(taste, to: tasteFile) }
    public func save(_ style: Style) throws { try write(style, to: styleFile) }
    public func reset() throws { for file in [tasteFile, styleFile] where FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }

    public static func readStyle(from url: URL) throws -> Style { try JSONDecoder().decode(Style.self, from: Data(contentsOf: url)) }
    public static func write(_ style: Style, to url: URL) throws { try JSONEncoder().encode(style).write(to: url, options: .atomic) }

    private func read<Value: Decodable>(_ url: URL) -> Value? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Value.self, from: $0) } }
    private func write(_ value: some Encodable, to url: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

/// Saved adjustments, one file for all projects.
public struct PresetStore: Sendable {
    private let file: URL
    public static let standard = PresetStore(folder: URL.applicationSupportDirectory.appending(path: "FramIQ", directoryHint: .isDirectory))
    public init(folder: URL) { file = folder.appending(path: "presets.json") }

    public func load() -> [Preset] { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Preset].self, from: $0) } ?? [] }
    public func save(_ presets: [Preset]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(presets.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }).write(to: file, options: .atomic)
    }
}
