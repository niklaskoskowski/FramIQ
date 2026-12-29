import CoreImage
import DemoKit
import Engine
import Foundation
import ImageIO
import Testing

/// Runs against a synthetic shoot. One suite, because the shoot is imported and analyzed for each test.
@Suite(.serialized) final class EngineTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "FramIQTests-\(UUID().uuidString)")
    var photos: URL { folder.appending(path: "photos") }
    var project: URL { folder.appending(path: "Test.framiq") }

    init() throws { try DemoShoot.write(to: photos) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private func processed() async throws -> ProjectEngine {
        let engine = ProjectEngine(store: try .create(at: project))
        #expect(try engine.addFolder(photos) == 13)
        try await engine.process(mode: .maximum)
        return engine
    }
    private func names(_ snapshot: ProjectStore.Snapshot) -> [String: String] {
        Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.id, $0.baseName) })
    }

    @Test func importsGroupsAndCulls() async throws {
        let engine = try await processed()
        let snapshot = try engine.store.snapshot(), names = names(snapshot)
        let photos = Dictionary(uniqueKeysWithValues: snapshot.photos.map { ($0.baseName, $0) })

        let pair = try #require(photos[DemoShoot.rawPair])
        #expect(pair.rawPath != nil && pair.jpegPath != nil)
        #expect(pair.cameraModel == "Demo Camera" && pair.iso == 200 && pair.width == 2400)

        let series = snapshot.groups.filter { $0.kind == .burst }.map { $0.photoIDs.compactMap { names[$0] } }
        #expect(series.contains(DemoShoot.burst) && series.contains(DemoShoot.secondBurst))
        #expect(snapshot.groups.filter { $0.kind == .bracket }.map { $0.photoIDs.compactMap { names[$0] } } == [DemoShoot.bracket])
        #expect(snapshot.groups.filter { $0.kind == .scene }.count == 2)

        #expect(snapshot.failures.map { names[$0.photoID] } == [DemoShoot.broken])
        #expect(snapshot.scores.count == 12)

        let plan = AutoCull.plan(groups: snapshot.groups, scores: snapshot.scores, decisions: [:], settings: .init(profile: .balanced))
        let verdicts = Dictionary(uniqueKeysWithValues: plan.map { (names[$0.photoID]!, $0.verdict) })
        #expect(verdicts[DemoShoot.blurred] == .reject)
        #expect(verdicts[DemoShoot.broken] == .undecided)
        #expect(DemoShoot.bracket.allSatisfy { verdicts[$0] == .keep })
    }

    @Test func resumesWhereItStopped() async throws {
        let engine = ProjectEngine(store: try .create(at: project))
        try engine.addFolder(photos)
        let job = Task { try await engine.process(mode: .quiet) { _, _ in withUnsafeCurrentTask { $0?.cancel() } } }
        try await Task.sleep(for: .milliseconds(300))
        job.cancel()
        try await job.value
        let first = try engine.store.snapshot().scores.count
        try await engine.process(mode: .maximum)
        #expect(first < 12)
        #expect(try engine.store.snapshot().scores.count == 12)
        #expect(try engine.addFolder(photos) == 0)
    }

    @Test func undoesWholeBatches() async throws {
        let store = try ProjectStore.create(at: project), engine = ProjectEngine(store: store)
        try engine.addFolder(photos)
        let ids = try store.snapshot().photos.map(\.id)
        try store.apply("A", decisions: ids.map { Decision(photoID: $0, verdict: .reject) })
        var edit = Edit(photoID: ids[0]); edit.adjustments.exposure = 1
        try store.apply("B", decisions: [Decision(photoID: ids[0], verdict: .keep, stars: 5, byUser: true)], edits: [edit])
        #expect(try store.undo() == [ids[0], ids[0]])
        #expect(try store.snapshot().decisions[ids[0]]?.verdict == .reject)
        #expect(try store.snapshot().edits[ids[0]]?.adjustments.isNeutral == true)
        #expect(try Set(store.undo()) == Set(ids))
        #expect(try store.snapshot().decisions.values.allSatisfy { $0.verdict == .undecided })
        #expect(try store.undo().isEmpty)
        _ = try store.redo(); _ = try store.redo()
        #expect(try store.snapshot().decisions[ids[0]]?.stars == 5)
        #expect(try store.snapshot().edits[ids[0]]?.adjustments.exposure == 1)
    }

    @Test func projectOpensOnOneMacOnly() throws {
        do { _ = try ProjectStore.create(at: project) }
        #expect(throws: ProjectError.notAProject) { try ProjectStore.open(at: folder) }
        try Data(#"{"machine":"00","name":"other-mac","process":1}"#.utf8).write(to: project.appending(path: "project.lock"))
        #expect(throws: ProjectError.locked(host: "other-mac")) { try ProjectStore.open(at: project) }
        _ = try ProjectStore.open(at: project, force: true)
        #expect(!FileManager.default.fileExists(atPath: project.appending(path: "project.lock").path))
    }

    @Test func developsRAW() async throws {
        let engine = ProjectEngine(store: try .create(at: project))
        try engine.addFolder(photos)
        let snapshot = try engine.store.snapshot()
        let photo = try #require(snapshot.photos.first { $0.baseName == DemoShoot.rawPair })
        let opened = try engine.open(photo, source: #require(snapshot.sources[photo.sourceID]), longEdge: 800)
        #expect(opened.developed.decoder.hasPrefix("Apple RAW"))
        #expect(abs(opened.developed.image.extent.width - 800) < 8)
        let look = try #require(opened.look, "no look with \(opened.developed.decoder)")
        let small = try #require(Renderer.cgImage(opened.developed.image))
        let colors = [0.05, 0.3, 0.6, 0.95].map { y -> [UInt8] in
            let data = small.dataProvider!.data! as Data, i = Int(y * Double(small.height)) * small.bytesPerRow + small.width / 2 * 4
            return Array(data[i..<(i + 3)])
        }
        #expect(look.isReliable, "error \(look.error) with \(opened.developed.decoder), \(opened.developed.image.extent), colors \(colors)")
        #expect(try engine.store.snapshot().photos.first { $0.id == photo.id }?.rawDecoder == opened.developed.decoder)
        let histogram = try #require(Histogram(opened.render(.neutral, lut: nil)))
        #expect(histogram.clippedShadows < 0.5 && histogram.clippedHighlights < 0.5)
    }

    @Test func damagedRAWFallsBackToTheCameraJPEG() throws {
        let raw = folder.appending(path: "bad.dng")
        try Data("broken".utf8).write(to: raw)
        let opened = try RAWDeveloper.open(raw: raw, jpeg: photos.appending(path: "DEMO0001.JPG"))
        #expect(opened.decoder == RAWDeveloper.jpegDecoder)
        #expect(throws: DevelopError.self) { try RAWDeveloper.open(raw: raw, jpeg: nil) }
    }

    @Test func exportsWithoutLocationAndWithoutOverwriting() async throws {
        let engine = ProjectEngine(store: try .create(at: project)), target = folder.appending(path: "export")
        try engine.addFolder(photos)
        let photo = try #require(try engine.store.snapshot().photos.first { $0.baseName == DemoShoot.single })
        var settings = ExportSettings()
        settings.longEdge = 900; settings.socialCrops = [.square]; settings.fileName = "../{name}/{nr}"; settings.watermark = "Demo"
        for _ in 0..<2 { #expect(try await engine.export([photo.id], to: target, settings: settings, mode: .maximum).isEmpty) }
        let files = try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil)
        #expect(files.count == 4)
        for file in files {
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            let info = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            #expect(info[kCGImagePropertyGPSDictionary] == nil)
            #expect((info[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] != nil)
            let size = (info[kCGImagePropertyPixelWidth] as? Int, info[kCGImagePropertyPixelHeight] as? Int)
            #expect(file.lastPathComponent.contains("1x1") ? size == (900, 900) : size == (900, 600))
        }
    }

    @Test(arguments: ExportSettings.Format.allCases) func writesEveryFormat(format: ExportSettings.Format) throws {
        var settings = ExportSettings()
        settings.format = format; settings.space = .displayP3
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))
        let file = try Exporter.write(image, original: nil, name: "x", to: folder, settings: settings)
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 64)
    }

    @Test func copiesAreVerifiedAndNeverOverwrite() async throws {
        let engine = ProjectEngine(store: try .create(at: project))
        let main = folder.appending(path: "main"), backup = folder.appending(path: "backup")
        #expect(await engine.copyPhotos(from: photos, to: main, backup: backup).isEmpty)
        #expect(await engine.copyPhotos(from: photos, to: main).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: main.path).count == 15)
        #expect(try FileManager.default.contentsOfDirectory(atPath: backup.path).count == 15)
        let other = folder.appending(path: "DEMO0001.JPG")
        try Data("different".utf8).write(to: other)
        #expect(try VerifiedCopy.copy(other, to: main).lastPathComponent == "DEMO0001-2.JPG")
    }
}
