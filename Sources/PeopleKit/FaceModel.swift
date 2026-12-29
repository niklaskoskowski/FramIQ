import CryptoKit
import Foundation

public enum FaceModelError: LocalizedError {
    case unreachable, damaged
    public var errorDescription: String? {
        switch self {
        case .unreachable: "Das Gesichtsmodell konnte nicht geladen werden. Prüfe die Internetverbindung."
        case .damaged: "Das Gesichtsmodell ist beschädigt und wurde nicht verwendet."
        }
    }
}

/// SFace from OpenCV (Apache 2.0). Downloaded once, when people are turned on for the first time.
public enum FaceModel {
    /// Fixed commit and checksum, so the file can never change unnoticed.
    static let download = URL(string: "https://media.githubusercontent.com/media/opencv/opencv_zoo/ba91a3b91d00d76e86540d4013f944bd6b514e39/models/face_recognition_sface/face_recognition_sface_2021dec.onnx")!
    static let sha256 = "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79"

    public static var file: URL { URL.applicationSupportDirectory.appending(path: "FramIQ/Models/sface-2021dec.onnx") }
    public static var isInstalled: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// Returns the model, downloading it if necessary.
    public static func load() async throws -> Data {
        if let data = try? Data(contentsOf: file), isIntact(data) { return data }
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(from: download),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            try Task.checkCancellation()
            throw FaceModelError.unreachable
        }
        guard isIntact(data) else { throw FaceModelError.damaged }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return data
    }

    static func isIntact(_ data: Data) -> Bool { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha256 }
}
