import Foundation
import Lensfun

/// Lens measurements of the Lensfun project.
final class LensDatabase: @unchecked Sendable {
    // Filled once in `init`; the library guards its own searches.
    private let database: OpaquePointer

    static let shared: LensDatabase? = Bundle.module.url(forResource: "Database", withExtension: nil).map(LensDatabase.init)

    private init(folder: URL) {
        database = fi_lens_database_new()
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files.sorted(by: { $0.path < $1.path }) where file.pathExtension == "xml" { _ = fi_lens_database_add(database, file.path) }
    }

    func correction(for info: LensInfo, width: Double, height: Double) -> LensCorrection? {
        guard info.focalLength > 0, width > 1, height > 1 else { return nil }
        var crop = Float(info.cropFactor)
        guard let lens = fi_lens_find(database, info.make, info.model, info.lens, Float(info.focalLength), &crop) else { return nil }
        let count = LensCorrection.columns * LensCorrection.rows
        var positions = [Float](repeating: 0, count: count * 6), gains = [Float](repeating: 1, count: count)
        guard fi_lens_grid(lens, crop, Float(info.focalLength), Float(info.aperture), Int32(width), Int32(height),
                           Int32(LensCorrection.columns), Int32(LensCorrection.rows), &positions, &gains) != 0 else { return nil }
        let size = [Float(width) - 1, Float(height) - 1]
        for i in positions.indices { positions[i] /= size[i % 2] }
        let name = fi_lens_name(lens)
        defer { free(name) }
        return LensCorrection(source: .database(String(cString: name)), positions: positions, gains: gains)
    }
}
