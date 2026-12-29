import CoreML
import CryptoKit
import Foundation

public enum LocalModelError: LocalizedError, Equatable {
    case unreachable, damaged, unusable
    public var errorDescription: String? {
        switch self {
        case .unreachable: "Das Modell konnte nicht geladen werden. Prüfe die Internetverbindung."
        case .damaged: "Das geladene Modell ist beschädigt und wurde nicht verwendet."
        case .unusable: "Das Modell lässt sich auf diesem Mac nicht öffnen."
        }
    }
}

/// A model that is downloaded once, when somebody asks for it. After that everything is computed on this Mac.
public struct LocalModel: Sendable, Identifiable {
    struct File: Sendable { var path: String; var sha256: String }
    public let id: String
    /// Megabytes to download.
    public let size: Double
    /// Contains a fixed version, so the files can never change unnoticed.
    let base: URL
    let files: [File]

    /// Imagines what is behind an object: LaMa (Samsung AI Center and others, Apache 2.0), converted by john-rocky.
    public static let inpainting = LocalModel(id: "lama-800", size: 217, base: URL(string: "https://huggingface.co/mlboydaisuke/LaMa-CoreML/resolve/418f306092118b5d886d12d93a7f424823dd12b1/LaMa.mlpackage")!, files: [
        File(path: "Manifest.json", sha256: "c814fff3cedf827c044094545ef80b0280b6cb8dd0e5c0bcf69fd31921191e58"),
        File(path: "Data/com.apple.CoreML/model.mlmodel", sha256: "06a100ef99e0fd16326a3a8c4a687d13f7b26f544ea906a75338932d8554f953"),
        File(path: "Data/com.apple.CoreML/weights/weight.bin", sha256: "d0541f6044a94cd4982bfdac074fc1ccfe11d8f1f590c299d6b5071b501fc184"),
    ])
    /// Finds the sky: U²-Net-small by xiongzhu666 (MIT), converted by twistlabs.
    public static let sky = LocalModel(id: "sky-384", size: 2.5, base: URL(string: "https://huggingface.co/twistlabs/fotometis-sky/resolve/97dfe50bf3fe4dc02badea287512afaf4ce857c2/SkySegSmall.mlpackage")!, files: [
        File(path: "Manifest.json", sha256: "2ef47fc3ea776f1f11b8870284fe15974e6d8be96515d071851df0d407791677"),
        File(path: "Data/com.apple.CoreML/model.mlmodel", sha256: "f12a39fe104d0a5d2285820d322d9697de5a5011ee355132cbc01822e9d1a06f"),
        File(path: "Data/com.apple.CoreML/weights/weight.bin", sha256: "5df3feebcc15a77480fabb9896b96036e5acc38dc043af414f09dc5b1d296efb"),
    ])

    static var folder: URL { URL.applicationSupportDirectory.appending(path: "FramIQ/Models") }
    var file: URL { Self.folder.appending(path: "\(id).mlmodelc") }
    public var isInstalled: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// - Parameter progress: 0…1.
    public func install(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard !isInstalled else { return }
        let files = FileManager.default, work = files.temporaryDirectory.appending(path: "framiq-model-\(UUID().uuidString)"), package = work.appending(path: "\(id).mlpackage")
        defer { try? files.removeItem(at: work) }
        for file in self.files {
            let target = package.appending(path: file.path)
            try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Only the weights are large.
            let watcher = file.path.hasSuffix("weight.bin") ? DownloadWatcher(progress) : nil
            do {
                let (loaded, response) = try await URLSession(configuration: .ephemeral).download(from: base.appending(path: file.path), delegate: watcher)
                guard (response as? HTTPURLResponse).map({ $0.statusCode == 200 }) ?? base.isFileURL else { throw LocalModelError.unreachable }
                try files.moveItem(at: loaded, to: target)
            } catch {
                try Task.checkCancellation()
                throw LocalModelError.unreachable
            }
            let sum = SHA256.hash(data: try Data(contentsOf: target, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard sum == file.sha256 else { throw LocalModelError.damaged }
        }
        guard let compiled = try? await MLModel.compileModel(at: package) else { throw LocalModelError.unusable }
        defer { try? files.removeItem(at: compiled) }
        try files.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if !isInstalled { try files.moveItem(at: compiled, to: file) }
    }

    func open() throws -> MLModel {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        return try MLModel(contentsOf: file, configuration: configuration)
    }
}

private final class DownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let progress: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        observation = task.progress.observe(\.fractionCompleted) { [progress] value, _ in progress(value.fractionCompleted) }
    }
}
