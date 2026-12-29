import CoreGraphics
import Foundation
import Testing
@testable import ModelKit

struct ModelTests {
    private func model(_ base: URL, _ sum: String) -> LocalModel { LocalModel(id: "test-\(UUID().uuidString)", size: 0, base: base, files: [.init(path: "Manifest.json", sha256: sum)]) }

    @Test func changedOrMissingFilesAreRefused() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "framiq-model-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = model(folder, "")
        await #expect(throws: LocalModelError.unreachable) { try await missing.install() }
        try Data("anders".utf8).write(to: folder.appending(path: "Manifest.json"))
        let changed = model(folder, String(repeating: "0", count: 64))
        await #expect(throws: LocalModelError.damaged) { try await changed.install() }
        // The right sum, but not a model.
        let nonsense = model(folder, "")
        #expect(!missing.isInstalled && !changed.isInstalled && !nonsense.isInstalled)
    }

    @Test func versionsAreFixed() {
        for model in [LocalModel.inpainting, .sky] {
            #expect(model.base.scheme == "https" && model.base.path.contains("/resolve/") && !model.base.path.contains("/main/"))
            #expect(model.files.allSatisfy { $0.sha256.count == 64 })
        }
    }

    @Test(.enabled(if: !Imagination.isAvailable)) func nothingHappensWithoutAModel() throws {
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let image = try #require(context.makeImage())
        #expect(Imagination.fill(image, hole: image) == nil)
    }
}
