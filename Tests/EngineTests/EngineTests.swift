import CoreImage
import DemoKit
@testable import Engine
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

    @Test func arrivalsAreAddedOnceTheyAreComplete() async throws {
        let engine = ProjectEngine(store: try .create(at: project)), inbox = folder.appending(path: "Eingang")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        #expect(try engine.addFolder(inbox) == 0)
        #expect(try await engine.addArrivals().isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: photos, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let (events, signal) = AsyncStream<Void>.makeStream()
        let watcher = try #require(FolderWatcher([inbox]) { signal.yield() })
        // Written slowly, like by a camera.
        let data = try Data(contentsOf: files[0]), target = inbox.appending(path: "Neu/A.jpg")
        let writer = Task {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.prefix(1000).write(to: target)
            let handle = try FileHandle(forWritingTo: target); try handle.seekToEnd()
            for part in stride(from: 1000, to: data.count, by: data.count / 3) { try await Task.sleep(for: .milliseconds(400)); try handle.write(contentsOf: data[part..<min(part + data.count / 3, data.count)]) }
            try handle.close()
        }
        for await _ in events { break }
        let arrived = try await engine.addArrivals()
        try await writer.value
        #expect(arrived.map(\.baseName) == ["A"] && arrived[0].width > 0 && arrived[0].capturedAt != nil)
        try FileManager.default.copyItem(at: files[1], to: inbox.appending(path: "B.jpg"))
        #expect(try await engine.addArrivals().map(\.baseName) == ["B"])
        #expect(try await engine.addArrivals().isEmpty)
        withExtendedLifetime(watcher) {}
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

    /// Three overlapping views of one wide picture, two seconds apart.
    @Test func panoramasAreKeptAsASet() async throws {
        let pan = folder.appending(path: "pan"), names = ["PAN1", "PAN2", "PAN3"]
        try FileManager.default.createDirectory(at: pan, withIntermediateDirectories: true)
        let source = try #require(CGImageSourceCreateWithURL(photos.appending(path: DemoShoot.burst[0] + ".JPG") as CFURL, nil))
        let wide = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        for (index, name) in names.enumerated() {
            let view = try #require(wide.cropping(to: CGRect(x: 100 + index * 480, y: 400, width: 1200, height: 800)))
            let target = try #require(CGImageDestinationCreateWithURL(pan.appending(path: name + ".JPG") as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(target, view, [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:06:21 10:00:0\(index * 2)", kCGImagePropertyExifFocalLength: 35] as [CFString: Any]] as CFDictionary)
            #expect(CGImageDestinationFinalize(target))
        }
        let engine = ProjectEngine(store: try .create(at: project))
        #expect(try engine.addFolder(pan) == 3)
        try await engine.process(mode: .maximum)
        var snapshot = try engine.store.snapshot()
        #expect(snapshot.groups.filter { $0.kind == .panorama }.map { $0.photoIDs.compactMap { self.names(snapshot)[$0] } } == [names])
        let plan = AutoCull.plan(groups: snapshot.groups, scores: snapshot.scores, decisions: [:], settings: CullSettings(strictness: 100, minimumKept: 1))
        #expect(plan.count == 3 && plan.allSatisfy { $0.verdict == .keep && $0.reason == .panorama })

        // Projects from before a new kind of group come without groups and get them back.
        try engine.store.replaceGroups([])
        try await engine.process(mode: .maximum)
        snapshot = try engine.store.snapshot()
        #expect(snapshot.groups.contains { $0.kind == .panorama })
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

    @Test func removedObjectsAreMissingEverywhere() async throws {
        let engine = ProjectEngine(store: try .create(at: project)), target = folder.appending(path: "export")
        try engine.addFolder(photos)
        let photo = try #require(try engine.store.snapshot().photos.first { $0.baseName == DemoShoot.single })
        // The sun of the synthetic photo.
        var edit = Edit(photoID: photo.id); edit.adjustments.removals = [BrushStroke(points: [0.15, 0.15], radius: 0.06, softness: 0)]
        try engine.store.apply("Entfernen", edits: [edit])
        // Without a preview nothing can cover it. Then the export must fail instead of showing it.
        #expect(try await engine.export([photo.id], to: target, settings: ExportSettings(), mode: .maximum).count == 1)
        try await engine.process(mode: .maximum)
        #expect(try await engine.export([photo.id], to: target, settings: ExportSettings(), mode: .maximum).isEmpty)
        let file = try #require(FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil).first)
        for data in [try Data(contentsOf: file), try #require(try await engine.finishedJPEG(photo.id, longEdge: 400))] {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil)), image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let place = try #require(image.cropping(to: CGRect(x: Double(image.width) * 0.15, y: Double(image.height) * 0.15, width: 1, height: 1)))
            var color = [UInt8](repeating: 0, count: 4)
            let context = try #require(CGContext(data: &color, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(place, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(color[0] < 235, "still bright: \(color)")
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

    // MARK: Virtual copies

    @Test func copiesHaveTheirOwnEditButShareTheFile() async throws {
        let engine = ProjectEngine(store: try .create(at: project))
        try engine.addFolder(photos)
        try await engine.process(mode: .maximum)
        let before = try engine.store.snapshot(), id = try #require(before.groups.first { $0.kind == .burst && $0.photoIDs.count > 1 }?.photoIDs.first)
        try engine.store.apply("Look", decisions: [Decision(photoID: id, verdict: .reject, byUser: true)], edits: [Edit(photoID: id, adjustments: { var a = Adjustments(); a.contrast = 20; return a }())])
        let copy = try #require(engine.addCopies(of: [id]).first)
        var after = try engine.store.snapshot()
        #expect(after.photos.count == before.photos.count + 1 && copy.copyOf == id && copy.primaryPath == before.photos.first { $0.id == id }?.primaryPath)
        #expect(after.edits[copy.id]?.adjustments.contrast == 20 && after.decisions[copy.id]?.verdict == .keep)
        #expect(after.scores[copy.id]?.aesthetics == after.scores[id]?.aesthetics && after.faces[copy.id]?.count == after.faces[id]?.count)
        #expect(engine.previews.load(copy.id, .thumbnail) != nil)
        // Next to its photo in every group, but without a say in the selection.
        #expect(after.groups.filter { $0.photoIDs.contains(id) }.allSatisfy { $0.photoIDs[$0.photoIDs.firstIndex(of: id)! + 1] == copy.id })
        #expect(after.ownGroups.map(\.photoIDs) == before.groups.map(\.photoIDs))
        // Reading the folder again or grouping again changes nothing.
        #expect(try engine.addFolder(photos) == 0)
        try engine.regroup()
        after = try engine.store.snapshot()
        #expect(after.ownGroups.map(\.photoIDs) == before.groups.map(\.photoIDs) && after.groups.contains { $0.photoIDs.contains(copy.id) })

        // The original's file stays while the copy needs it, and removing the copy never touches it.
        let file = photos.appending(path: copy.primaryPath)
        #expect(try engine.trash([id]).count == 1 && FileManager.default.fileExists(atPath: file.path))
        #expect(try engine.trash([copy.id]).isEmpty && FileManager.default.fileExists(atPath: file.path))
        let again = try #require(engine.addCopies(of: [id]).first), second = try #require(engine.addCopies(of: [again.id]).first)
        #expect(second.copyOf == id)
        try engine.removeCopies([again.id, second.id, id])
        after = try engine.store.snapshot()
        #expect(after.photos.map(\.id).sorted() == before.photos.map(\.id).sorted() && FileManager.default.fileExists(atPath: file.path))
        // What happened to other photos can still be undone.
        #expect(after.undoLabel == "Look")
    }

    @Test func backgroundPicturesTravelWithTheProjectFile() async throws {
        let engine = ProjectEngine(store: try .create(at: project)), file = folder.appending(path: "Test.iq")
        try engine.addFolder(photos)
        let photo = try #require(engine.store.snapshot().photos.first { $0.rawPath == nil }), source = try #require(engine.store.snapshot().sources[photo.sourceID])
        let name = try engine.addBackdrop(source.url.appending(path: photo.primaryPath))
        var edit = Edit(photoID: photo.id); edit.adjustments.backdrop = Backdrop(image: name)
        try engine.store.apply("Hintergrund", edits: [edit])
        try engine.saveProjectFile(to: file)
        let restored = try ProjectEngine.restore(ProjectFile(contentsOf: file), from: file, to: folder.appending(path: "Copy.framiq"))
        #expect(try restored.store.snapshot().edits[photo.id]?.adjustments.backdrop?.image == name && restored.backdrop(name) != nil)
        // A file name from outside must not lead out of the project.
        #expect(engine.backdrop("../project.sqlite") == nil)
        var bad = try ProjectFile(contentsOf: file)
        bad.backdrops = ["../../evil.jpg": Data([1])]
        try bad.write(to: file)
        #expect(throws: ProjectFileError.self) { try ProjectFile(contentsOf: file) }
        // Presets work in every project, so they keep only the color.
        #expect(try engine.preset(named: "A", parts: [.subject], from: edit.adjustments).adjustments.backdrop?.image == nil)
    }

    @Test func copiesSurviveTheProjectFileAndExportOnce() async throws {
        let engine = ProjectEngine(store: try .create(at: project)), file = folder.appending(path: "Test.iq")
        try engine.addFolder(photos)
        let id = try #require(engine.store.snapshot().photos.first { $0.rawPath == nil }?.id), copy = try #require(engine.addCopies(of: [id]).first)
        var edit = Edit(photoID: copy.id); edit.adjustments.turn(clockwise: true)
        try engine.store.apply("Drehen", edits: [edit])
        try engine.saveProjectFile(to: file)
        let restored = try ProjectEngine.restore(ProjectFile(contentsOf: file), from: file, to: folder.appending(path: "Copy.framiq")).store.snapshot()
        #expect(restored.photos.first { $0.id == copy.id }?.copyOf == id && restored.edits[copy.id]?.adjustments.quarterTurns == 1)

        let out = folder.appending(path: "out"), originals = folder.appending(path: "originals")
        #expect(try await engine.export([id, copy.id], to: out, settings: ExportSettings(), mode: .maximum).isEmpty)
        let sizes = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }.compactMap { CGImageSourceCreateWithURL($0 as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) } }
        #expect(sizes.count == 2 && Set(sizes.map { $0.width > $0.height }) == [true, false])
        #expect(try await engine.copyOriginals([id, copy.id], to: originals).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: originals.path).count == 1)
    }

    @Test func presetsBringTheirLUT() throws {
        let engine = ProjectEngine(store: try .create(at: project)), cube = folder.appending(path: "Warm.cube")
        try "LUT_3D_SIZE 2\n0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n".write(to: cube, atomically: true, encoding: .utf8)
        let lut = try engine.importLUT(cube, input: .rec709)
        var a = Adjustments(); a.lutID = lut.id; a.vibrance = 30; a.exposure = 1
        let store = PresetStore(folder: folder.appending(path: "Presets"))
        try store.save([try engine.preset(named: "Warm", parts: [.look, .color], from: a)])
        let preset = try #require(store.load().first)
        #expect(preset.adjustments.vibrance == 30 && preset.adjustments.exposure == 0)
        let other = ProjectEngine(store: try .create(at: folder.appending(path: "Other.framiq")))
        #expect(try other.addLUT(of: preset) == lut.id && other.addLUT(of: preset) == lut.id)
        let added = try #require(other.store.snapshot().luts.first)
        _ = try other.cube(for: added)
        #expect(try other.store.snapshot().luts.count == 1)
    }

    // MARK: Automatic framing and learning from exports

    @Test func learnsFromFinishedExports() async throws {
        let engine = ProjectEngine(store: try .create(at: project)), finished = folder.appending(path: "Fertig")
        try engine.addFolder(photos)
        try await engine.process(mode: .maximum)
        let snapshot = try engine.store.snapshot(), chosen = snapshot.photos.filter { $0.rawPath == nil && snapshot.scores[$0.id] != nil }.prefix(4)
        var a = Adjustments(); a.exposure = 0.3; a.saturation = -30; a.temperature = 15
        try engine.store.apply("Look", edits: chosen.map { Edit(photoID: $0.id, adjustments: a) })
        var settings = ExportSettings(); settings.fileName = "Kunde {name}"
        #expect(try await engine.export(chosen.map(\.id), to: finished, settings: settings, mode: .maximum).isEmpty)
        let found = try await engine.learnFromExports(in: finished, mode: .maximum)
        #expect(found.fileCount == chosen.count && Set(found.edits.keys).isSubset(of: Set(chosen.map(\.id))) && found.edits.count >= 2, "\(found.fileCount) \(found.edits.count)")
        // A dark photo in a single color says nothing about the white balance.
        let colorful = found.edits.filter { id, _ in chosen.contains { $0.id == id && DemoShoot.burst.contains($0.baseName) } }
        #expect(!colorful.isEmpty && colorful.values.allSatisfy { abs($0.temperature - 15) < 8 && abs($0.exposure - 0.3) < 0.1 })
        // The project's own photos are no finished versions of themselves.
        #expect(try await engine.learnFromExports(in: photos, mode: .maximum).fileCount == 0)
    }

    @Test func framingLeavesPhotosWithoutPeopleAlone() async throws {
        let engine = ProjectEngine(store: try .create(at: project))
        try engine.addFolder(photos)
        try await engine.process(mode: .maximum)
        let edits = try engine.store.snapshot().photos.map { Edit(photoID: $0.id) }
        #expect(try await engine.reframe(edits, straightens: false, portrait: .half, mode: .maximum).isEmpty)
    }

    @Test func headsAreNotLostByStraightening() {
        var level = Adjustments(); level.straighten = 6
        let corner = UnitRect(x: 0.01, y: 0.01, width: 0.1, height: 0.15), middle = UnitRect(x: 0.45, y: 0.4, width: 0.1, height: 0.15)
        #expect(ProjectEngine.isLost(corner, from: .neutral, to: level, width: 6000, height: 4000))
        #expect(!ProjectEngine.isLost(middle, from: .neutral, to: level, width: 6000, height: 4000))
        // Somebody seen from behind has no face, but a head.
        #expect(ProjectEngine.heads(faces: [], bodies: [UnitRect(x: 0.4, y: 0.2, width: 0.2, height: 0.7)]).count == 1)
        #expect(ProjectEngine.heads(faces: [UnitRect(x: 0.47, y: 0.25, width: 0.06, height: 0.1)], bodies: [UnitRect(x: 0.4, y: 0.2, width: 0.2, height: 0.7)]).count == 1)
    }

    // MARK: Project file

    private func json(_ url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test func rebuildsAProjectFromItsFile() async throws {
        let file = folder.appending(path: "Test.iq"), copy = folder.appending(path: "Copy.framiq")
        let before: ProjectStore.Snapshot
        do {
            let engine = ProjectEngine(store: try .create(at: project))
            try engine.addFolder(photos)
            let id = try #require(engine.store.snapshot().photos.first?.id)
            var edit = Edit(photoID: id)
            edit.adjustments.backgroundBlur = 30
            try engine.store.apply("A", decisions: [Decision(photoID: id, verdict: .keep, stars: 4, byUser: true)], edits: [edit])
            var info = try engine.store.snapshot().info
            info.client = "Demo"; info.recognizesPeople = true
            try engine.store.update(info)
            try engine.store.assign([], newPeople: [Person(name: "Geheimer Name")])
            try engine.saveProjectFile(to: file)
            before = try engine.store.snapshot()
        }
        #expect(try json(file)["format"] as? String == "framiq-project")
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("Geheimer Name"))

        let engine = try ProjectEngine.restore(ProjectFile(contentsOf: file), from: file, to: copy), after = try engine.store.snapshot()
        #expect(after.photos == before.photos)
        #expect(after.decisions == before.decisions && after.edits == before.edits && after.sources == before.sources)
        #expect(after.info.id == before.info.id && after.info.client == "Demo" && !after.info.recognizesPeople)
        #expect(after.people.isEmpty)
        try await engine.process(mode: .maximum)
        #expect(try engine.store.snapshot().scores.count == 12)
    }

    @Test func findsPhotosAfterTheyMoved() throws {
        let file = folder.appending(path: "Test.iq")
        try FileManager.default.createDirectory(at: folder.appending(path: "Archiv/2026"), withIntermediateDirectories: true)
        let engine = ProjectEngine(store: try .create(at: project)), moved = folder.appending(path: "Archiv/2026/Shooting")
        try engine.addFolder(photos)
        try engine.saveProjectFile(to: file)
        try FileManager.default.moveItem(at: photos, to: moved)
        let missing = try #require(engine.sourceStatus().first)
        #expect(missing.found == 0 && missing.total == 13)
        #expect(throws: ProjectFileError.self) { try engine.relink(missing.source, near: self.project) }
        // A folder further up is enough.
        #expect(try engine.relink(missing.source, near: folder.appending(path: "Archiv")).found == 13)
        #expect(try engine.sourceStatus().first?.found == 13)
        #expect(try engine.store.snapshot().sources.values.first.map { $0.url.resolvingSymlinksInPath().path } == moved.resolvingSymlinksInPath().path)
    }

    @Test func findsPhotosNextToTheProjectFile() throws {
        do {
            let engine = ProjectEngine(store: try .create(at: project))
            try engine.addFolder(photos)
            try engine.saveProjectFile(to: folder.appending(path: "Test.iq"))
        }
        // Everything moves to another disk together.
        let other = folder.appending(path: "Other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        for name in ["Test.iq", "photos"] { try FileManager.default.moveItem(at: folder.appending(path: name), to: other.appending(path: name)) }
        let file = other.appending(path: "Test.iq")
        let engine = try ProjectEngine.restore(ProjectFile(contentsOf: file), from: file, to: folder.appending(path: "New.framiq"))
        #expect(try engine.sourceStatus().first?.found == 13)
    }

    @Test(arguments: ["../../secret.jpg", "/etc/secret.jpg"]) func refusesPathsOutsideTheFolder(path: String) throws {
        let file = folder.appending(path: "Test.iq"), engine = ProjectEngine(store: try .create(at: project))
        try engine.addFolder(photos)
        try engine.saveProjectFile(to: file)
        var content = try engine.projectFile(savedTo: file)
        content.photos[0].photo.jpegPath = path
        try content.write(to: file)
        #expect(throws: ProjectFileError.self) { try ProjectFile(contentsOf: file) }
        try Data(#"{"format":"framiq-project","version":99}"#.utf8).write(to: file)
        #expect(throws: ProjectFileError.self) { try ProjectFile(contentsOf: file) }
        try Data("{}".utf8).write(to: file)
        #expect(throws: ProjectFileError.self) { try ProjectFile(contentsOf: file) }
    }

    // MARK: People and contents

    @Test func peopleCanBeUndoneAndDeletedForGood() throws {
        var store: ProjectStore? = try .create(at: project)
        try ProjectEngine(store: store!).addFolder(photos)
        let photo = try #require(store!.snapshot().photos.first?.id)
        let face = Face(photoID: photo, rect: UnitRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2))
        try store!.save(scores: Scores(photoID: photo), faces: [face], embedding: nil)
        let marker: [Float] = [0.12345678, 0.87654321, 0.11223344, 0.99887766]
        try store!.save([Faceprint(faceID: face.id, values: marker)])
        let a = Person(), b = Person()
        try store!.assign([PersonTag(faceID: face.id, personID: a.id)], newPeople: [a, b])
        try store!.apply("Name", people: [Person(id: a.id, name: "Zacharias Testname")])
        try store!.apply("Zusammenführen", tags: [PersonTag(faceID: face.id, personID: b.id)])
        #expect(try store!.snapshot().faces[photo]?.first?.personID == b.id)
        _ = try store!.undo()
        #expect(try store!.snapshot().faces[photo]?.first?.personID == a.id)
        _ = try store!.undo()
        #expect(try store!.snapshot().people[a.id]?.name == nil)
        _ = try store!.redo()

        // A new analysis finds the same face again, slightly moved.
        try store!.save(scores: Scores(photoID: photo), faces: [Face(photoID: photo, rect: UnitRect(x: 0.21, y: 0.2, width: 0.2, height: 0.2))], embedding: nil)
        #expect(try store!.snapshot().faces[photo]?.first?.personID == a.id)
        try store!.save([Faceprint(faceID: face.id, values: marker)])

        // Opening again creates a backup that contains the name.
        store = nil
        store = try .open(at: project)
        func files() throws -> [URL] {
            try #require(FileManager.default.enumerator(at: project, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.lastPathComponent.contains("sqlite") }
        }
        let traces = [Data("Zacharias Testname".utf8), marker.withUnsafeBytes { Data($0) }]
        #expect(try files().count { file in try traces.allSatisfy { try Data(contentsOf: file).range(of: $0) != nil } } == 2)
        try store!.deletePeople()
        #expect(try files().allSatisfy { file in try traces.allSatisfy { try Data(contentsOf: file).range(of: $0) == nil } })
        #expect(try store!.snapshot().people.isEmpty)
    }

    @Test func readsContentsOnce() async throws {
        let engine = try await processed()
        try await engine.readContents(mode: .maximum)
        #expect(try engine.store.snapshot().contents.count == 12)
        #expect(try engine.store.openPhotos(for: .content).count == 1)
    }

    @Test func peopleStayOffUntilTurnedOn() async throws {
        let engine = try await processed()
        try await engine.recognizePeople()
        #expect(try engine.store.faceprints().isEmpty)
    }

    @Test func correctsWithoutTouchingOtherEdits() async throws {
        let engine = try await processed()
        let ids = try engine.store.snapshot().photos.filter { $0.baseName != DemoShoot.broken }.map(\.id)
        let edits = try await engine.autoCorrect(ids, mode: .maximum)
        #expect(edits.count == 12)
        #expect(edits.allSatisfy { abs($0.adjustments.exposure) <= 1.5 && $0.adjustments.contrast == 0 })
    }

    @Test func clientGalleriesHoldOnlyWhatWasReleased() async throws {
        let engine = try await processed(), ids = try engine.store.snapshot().photos.map(\.id)
        let share = Share(token: Secret.token(), pin: "1", title: "Test", photoIDs: [ids[0]], expiresAt: .now.addingTimeInterval(60))
        try engine.store.add(share)
        let changes = Changes(), gallery = ProjectGallery(engine: engine) { _ in changes.add() }
        // Broken files have no picture to show.
        #expect(try gallery.photos().count == 12)
        try gallery.save(ClientPick(shareID: share.id, photoID: ids[0], isLiked: true, comment: "Dieses!"))
        try gallery.decide(ids[1], verdict: .reject, stars: 2)
        let snapshot = try engine.store.snapshot()
        #expect(changes.count == 2 && snapshot.picks.count == 1 && snapshot.decisions[ids[0]] == nil)
        #expect(snapshot.decisions[ids[1]]?.verdict == .reject && snapshot.decisions[ids[1]]?.byUser == true && snapshot.undoLabel == "Auswahl im Browser")

        let data = try #require(try await gallery.image(ids[0], isLarge: false, watermark: "")), source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(max(properties[kCGImagePropertyPixelWidth] as? Int ?? 0, properties[kCGImagePropertyPixelHeight] as? Int ?? 0) == 480)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil && (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)

        #expect(try await gallery.image(ids[0], isLarge: false, watermark: "Probe") != data)

        // Downloads come from the original, in the wanted size and without metadata.
        let full = try #require(try await gallery.download(ids[0], longEdge: nil)), web = try #require(try await gallery.download(ids[0], longEdge: 300)), photo = try #require(snapshot.photos.first { $0.id == ids[0] })
        func edge(_ data: Data) throws -> Int { let image = try #require(CIImage(data: data)); return Int(max(image.extent.width, image.extent.height)) }
        #expect(try edge(full) == max(photo.width, photo.height) && edge(web) == 300)
        let kept = try #require(CGImageSourceCreateWithData(full as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any])
        #expect(kept[kCGImagePropertyGPSDictionary] == nil && (kept[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil)

        try gallery.addVisit(shareID: share.id)
        #expect(try gallery.addDownload("a", shareID: share.id, limit: 1) && gallery.addDownload("a", shareID: share.id, limit: 1) && !gallery.addDownload("b", shareID: share.id, limit: 1))
        #expect(try engine.store.snapshot().activity[share.id].map { $0.visits == 1 && $0.downloaded == ["a"] && $0.lastVisit != nil } == true)
        try engine.store.removeShare(share.id)
        #expect(try engine.store.snapshot().picks.isEmpty && engine.store.snapshot().activity.isEmpty)
    }

    private static let php = ["/opt/homebrew/bin/php", "/usr/local/bin/php", "/usr/bin/php"].first { FileManager.default.isExecutableFile(atPath: $0) }

    @Test(.enabled(if: php != nil)) func webServerShowsGalleriesAndSendsChoicesBack() async throws {
        let engine = try await processed(), ids = try engine.store.snapshot().photos.map(\.id), web = folder.appending(path: "web"), port = Int.random(in: 20000..<50000)
        let site = Site(address: try #require(Site.address(from: "127.0.0.1:\(port)"))), keys = SiteKeys(password: "geheim"), client = SiteClient(site: site, keys: keys)
        try FileManager.default.createDirectory(at: web, withIntermediateDirectories: true)
        let file = try SiteFile.contents(for: site, keys: keys)
        #expect(!String(decoding: file, as: UTF8.self).contains("geheim") && !String(decoding: file, as: UTF8.self).contains("%KEY%"))
        try file.write(to: web.appending(path: SiteFile.name))
        let process = Process()
        process.executableURL = URL(filePath: Self.php!)
        process.arguments = ["-S", "127.0.0.1:\(port)", "-t", web.path]
        (process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        try process.run()
        defer { process.terminate() }
        for _ in 0..<100 where (try? await client.check()) == nil { try await Task.sleep(for: .milliseconds(50)) }

        var settings = GallerySettings(); settings.download = .web
        var share = Share(token: Secret.token(), pin: "111111", title: "Fest", photoIDs: Array(ids.prefix(2)), expiresAt: .now.addingTimeInterval(600), settings: settings, siteID: site.id)
        try engine.store.add(share)
        #expect(try await engine.receive(from: client) == false)
        #expect(try await engine.publish(share, to: client) == 0)
        share = try #require(try engine.store.share(token: share.token))
        #expect(share.publishedAt != nil)
        // Nothing about the camera, the place or the Mac is in any file on the server.
        let files = try #require(FileManager.default.enumerator(at: web, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.path.contains("-large") || $0.path.contains("-download") || $0.path.contains("-small") })
        #expect(files.count == 6)
        for file in files {
            let data = try Data(contentsOf: file), start = try #require(data.range(of: Data([0xff, 0xd8, 0xff]))?.lowerBound)
            let properties = try #require(CGImageSourceCreateWithData(data.suffix(from: start) as CFData, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any])
            #expect(properties[kCGImagePropertyGPSDictionary] == nil && (properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil && data.range(of: Data("DEMO".utf8)) == nil && data.range(of: Data("/Users/".utf8)) == nil)
        }
        // The same again sends nothing new, because every photo is there already.
        let before = try await client.files(token: share.token), dates = try files.map { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        try await engine.publish(share, to: client)
        #expect(try await client.files(token: share.token) == before)
        #expect(try files.map { try URL(filePath: $0.path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate } == dates)

        // The client chooses in the browser.
        let session = URLSession(configuration: .ephemeral)
        for (path, body) in [("login", #"{"pin":"111111"}"#), ("photos/\(ids[1])", #"{"isLiked":true,"comment":"Dieses!"}"#)] {
            var request = URLRequest(url: try #require(URL(string: site.link(token: share.token) + "&p=" + path)))
            request.httpMethod = "POST"; request.httpBody = Data(body.utf8); request.setValue("1", forHTTPHeaderField: "X-FramIQ")
            #expect(try await (session.data(for: request).1 as? HTTPURLResponse)?.statusCode == 204)
        }
        #expect(try await engine.receive(from: client) == true)
        #expect(try await engine.receive(from: client) == false)
        let snapshot = try engine.store.snapshot()
        #expect(snapshot.picks == [ClientPick(shareID: share.id, photoID: ids[1], isLiked: true, comment: "Dieses!")] && snapshot.activity[share.id]?.visits == 1)

        // A server that lost its data does not take the choices here with it.
        #expect(try engine.store.receive([], GalleryActivity(shareID: share.id)) == false)
        #expect(try engine.store.snapshot().picks.count == 1 && engine.store.snapshot().activity[share.id]?.visits == 1)

        // A project goes to another Mac and becomes a new project there.
        try await engine.store(on: client)
        let stored = try #require(try await client.projects().first), copy = folder.appending(path: "vom Server.iq")
        try stored.contents.write(to: copy)
        let restored = try ProjectEngine.restore(ProjectFile(contentsOf: copy), from: copy, to: folder.appending(path: "Zweiter.framiq"))
        #expect(try restored.store.snapshot().photos.count == snapshot.photos.count)
        // The connection moves in a file with a password.
        let packed = try SiteTransfer.pack(site, keys, password: "ein langes Wort")
        #expect(try SiteTransfer.unpack(packed, password: "ein langes Wort").site == site && SiteTransfer.unpack(packed, password: "ein langes Wort").keys == keys && packed.range(of: Data("geheim".utf8)) == nil)
        #expect(throws: SiteTransfer.Problem.self) { try SiteTransfer.unpack(packed, password: "falsch") }
    }

    @Test func offlineGalleryComesBack() async throws {
        let engine = try await processed(), ids = Array(try engine.store.snapshot().photos.map(\.id).prefix(2)), target = folder.appending(path: "Galerie")
        let share = try await engine.writeOfflineGallery(title: "</script>Fest", photoIDs: ids, to: target)
        for file in ["Galerie.html", "photos.js", "client.js", "gallery.css", "large/\(ids[0]).jpg", "small/\(ids[1]).jpg"] {
            #expect(FileManager.default.fileExists(atPath: target.appending(path: file).path), "\(file)")
        }
        let page = try String(contentsOf: target.appending(path: "Galerie.html"), encoding: .utf8), data = try String(contentsOf: target.appending(path: "photos.js"), encoding: .utf8)
        #expect(!page.contains("/static/") && page.contains("photos.js") && !data.contains("</script>") && !data.contains("DEMO"))
        let answer = folder.appending(path: "Auswahl.json")
        try Data(#"{"gallery":"\#(share.id)","picks":[{"id":"\#(ids[1])","isLiked":true,"comment":"Ja"},{"id":"fremd","isLiked":true,"comment":""}]}"#.utf8).write(to: answer)
        #expect(try engine.importPicks(from: answer).id == share.id)
        #expect(try engine.store.snapshot().picks == [ClientPick(shareID: share.id, photoID: ids[1], isLiked: true, comment: "Ja")])
        try Data(#"{"gallery":"andere","picks":[]}"#.utf8).write(to: answer)
        #expect(throws: OfflineGalleryError.unknownGallery) { try engine.importPicks(from: answer) }

        // Look and albums arrive, access rules that a folder cannot keep do not.
        var settings = GallerySettings()
        settings.albums = [.init(title: "Feier", photoIDs: [ids[1]])]
        (settings.accent, settings.logo, settings.language, settings.download, settings.guestPIN, settings.downloadPIN) = ("ff0000", Data([1]), .english, .web, "111111", "222222")
        let second = folder.appending(path: "Second"), own = try await engine.writeOfflineGallery(title: "A/B", photoIDs: ids, settings: settings, to: second)
        let page2 = try String(contentsOf: second.appending(path: "photos.js"), encoding: .utf8)
        #expect(page2.contains("Feier") && page2.contains("ff0000") && page2.contains("A-B-002.jpg") && !page2.contains("111111") && !page2.contains("222222"))
        for file in ["Gallery.html", "logo.png", "Fotos/A-B-001.jpg", "Fotos/A-B-002.jpg"] { #expect(FileManager.default.fileExists(atPath: second.appending(path: file).path), "\(file)") }
        #expect(own.settings.guestPIN == nil && own.settings.albums == settings.albums)
    }

    @Test func captionsStateOnlyFactsAndKeepOwnTexts() async throws {
        let engine = try await processed(), ids = try engine.store.snapshot().photos.map(\.id)
        let facts = CaptionFacts(labels: ["people", "outdoor", "tent", "sky", "night_sky"], names: ["Kim"], faceCount: 3, location: "Hockenheim")
        let caption = CaptionWriter.compose(photoID: ids[0], facts: facts)
        #expect(caption.text == "Kim und zwei weitere Personen, Zelt, Nachthimmel, draußen, Hockenheim.")
        #expect(caption.keywords == ["Kim", "Zelt", "Nachthimmel", "Hockenheim"])
        #expect(CaptionWriter.compose(photoID: ids[0], facts: CaptionFacts(labels: [])).isEmpty)
        #expect(CaptionWriter.compose(photoID: ids[0], facts: CaptionFacts(labels: ["crowd", "tent"], faceCount: 1)).text == "Menschenmenge, Zelt.")

        try engine.store.save([Caption(photoID: ids[0], text: "Eigener Text", byUser: true), Caption(photoID: ids[1], text: "Mit Kim"), Caption(photoID: ids[2], text: "Ohne Namen")])
        try engine.store.save([Caption(photoID: ids[0], text: "Vorschlag")])
        #expect(try engine.store.snapshot().captions[ids[0]]?.text == "Eigener Text")

        // The portable file never contains names, not even inside a caption.
        try engine.store.assign([], newPeople: [Person(name: "Kim")])
        let file = folder.appending(path: "Test.iq")
        try engine.saveProjectFile(to: file)
        let restored = try ProjectEngine.restore(ProjectFile(contentsOf: file), from: file, to: folder.appending(path: "Neu.framiq"))
        let captions = try restored.store.snapshot().captions
        #expect(captions[ids[0]]?.byUser == true && captions[ids[1]] == nil && captions[ids[2]]?.text == "Ohne Namen")

        var settings = ExportSettings(); settings.writesCaptions = true
        let target = folder.appending(path: "Export")
        #expect(try await engine.export([ids[0]], to: target, settings: settings, mode: .maximum).isEmpty)
        let exported = try #require(try FileManager.default.contentsOfDirectory(at: target, includingPropertiesForKeys: nil).first)
        let properties = try #require(CGImageSourceCreateWithURL(exported as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) } as? [CFString: Any])
        #expect((properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?[kCGImagePropertyIPTCCaptionAbstract] as? String == "Eigener Text")
    }

    @Test func matchesAndLearnsAcrossAScene() async throws {
        let engine = try await processed(), snapshot = try engine.store.snapshot()
        let scene = try #require(snapshot.groups.first { $0.kind == .scene }), reference = try #require(scene.photoIDs.first { snapshot.scores[$0] != nil })
        var edit = Edit(photoID: reference); edit.adjustments.contrast = 40; edit.finished = true
        try engine.store.apply("Look", edits: [edit])
        let others = ProjectEngine.scene(of: reference, in: try engine.store.snapshot())
        #expect(!others.isEmpty && !others.contains(reference))
        let edits = try await engine.matchScene(others, to: reference, mode: .maximum)
        #expect(!edits.isEmpty && edits.allSatisfy { $0.adjustments.contrast == 40 && !$0.finished })
        let brackets = Set(snapshot.groups.filter { $0.kind == .bracket }.flatMap(\.photoIDs))
        #expect(brackets.isDisjoint(with: others))
        #expect(try await engine.styleExamples().count == 1)
        #expect(try engine.tasteSeries().isEmpty)
    }

    private final class Changes: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }
}
