import Foundation
import Testing
@testable import CameraKit

@MainActor private final class FakeFile: CameraFile {
    let name: String, text: String
    var failures: Int
    init(_ name: String, _ text: String, failures: Int = 0) { (self.name, self.text, self.failures) = (name, text, failures) }
    func download(to folder: URL) async throws -> URL {
        await Task.yield()
        if failures > 0 { failures -= 1; throw CameraError.disconnected }
        let target = folder.appending(path: name)
        try Data(text.utf8).write(to: target)
        return target
    }
}

@MainActor private final class FakeCamera: Camera {
    let id = "1", name = "Testkamera", battery: Int? = 80
    var send: (@MainActor (CameraEvent) -> Void)?
    var refuses = false, triggers = 0, isClosed = false
    func open(_ onEvent: @escaping @MainActor (CameraEvent) -> Void) { send = onEvent }
    func trigger() async throws {
        if refuses { throw CameraError.cannotTrigger }
        triggers += 1
        send?(.files([FakeFile("T\(triggers).JPG", "neu")]))
    }
    func close() { isClosed = true }
}

@MainActor final class TetherTests {
    let folder = FileManager.default.temporaryDirectory.appending(path: "framiq-tether-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }

    private func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }
    private func text(_ name: String) throws -> String { try String(contentsOf: folder.appending(path: name), encoding: .utf8) }
    private func finish(_ tether: Tether) async throws { for _ in 0..<500 where tether.isLoading { try await Task.sleep(for: .milliseconds(10)) } }
    private func tether(_ camera: FakeCamera, onEnd: @escaping (Tether, (any Error)?) -> Void = { _, _ in }) -> Tether {
        Tether(camera, folder: folder, accepts: { !$0.hasSuffix(".MOV") }, onEnd: onEnd)
    }

    @Test func onlyNewPhotosArrive() async throws {
        let camera = FakeCamera(), tether = tether(camera)
        // What is on the card already comes first.
        camera.send?(.files([FakeFile("ALT.JPG", "alt")]))
        #expect(tether.state == .connecting)
        camera.send?(.ready)
        camera.send?(.files([FakeFile("A.CR3", "raw"), FakeFile("A.JPG", "jpeg"), FakeFile("A.MOV", "film")]))
        try await finish(tether)
        #expect(try files() == ["A.CR3", "A.JPG"] && tether.failures.isEmpty)
        try await tether.trigger()
        try await finish(tether)
        #expect(try files() == ["A.CR3", "A.JPG", "T1.JPG"])
    }

    @Test func existingPhotosAreNeverReplaced() async throws {
        try Data("vorher".utf8).write(to: folder.appending(path: "A.JPG"))
        let camera = FakeCamera(), tether = tether(camera)
        camera.send?(.ready)
        // RAW and JPEG of the new photo stay together, and do not join the old one.
        camera.send?(.files([FakeFile("A.CR3", "raw"), FakeFile("A.JPG", "jpeg")]))
        try await finish(tether)
        #expect(try files() == ["A-2.CR3", "A-2.JPG", "A.JPG"])
        #expect(try text("A.JPG") == "vorher" && text("A-2.JPG") == "jpeg")
        // The camera counts from the start again.
        camera.send?(.files([FakeFile("A.JPG", "dritte")]))
        try await finish(tether)
        #expect(try text("A-3.JPG") == "dritte")
        camera.send?(.files([FakeFile("../../B.JPG", "fremd")]))
        try await finish(tether)
        #expect(try files().allSatisfy { !$0.hasPrefix(".") })
    }

    @Test func problemsAreRetriedAndReported() async throws {
        let camera = FakeCamera()
        var ended = 0
        let tether = tether(camera) { _, _ in ended += 1 }
        camera.send?(.locked(true)); #expect(tether.state == .locked)
        camera.send?(.locked(false)); camera.send?(.ready); #expect(tether.state == .ready)
        camera.send?(.files([FakeFile("A.JPG", "a", failures: 2), FakeFile("B.JPG", "b", failures: 9), FakeFile("C.JPG", "c")]))
        try await finish(tether)
        #expect(try files() == ["A.JPG", "C.JPG"] && tether.failures == ["B.JPG"])
        camera.refuses = true
        await #expect(throws: CameraError.cannotTrigger) { try await tether.trigger() }
        #expect(!tether.canTrigger)
        camera.send?(.closed(CameraError.disconnected))
        #expect(tether.state == .closed && ended == 1)
        // Someone who disconnects on purpose gets no message.
        let second = FakeCamera(), other = self.tether(second) { _, _ in ended += 1 }
        other.disconnect(); second.send?(.closed(nil))
        #expect(second.isClosed && ended == 1)
    }

    @Test func commandsHaveTheRightBytes() {
        #expect([UInt8](PTP.command(PTP.initiateCapture, transaction: 5, [0, 0])) == [20, 0, 0, 0, 1, 0, 0x0E, 0x10, 5, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(PTP.code(of: Data([12, 0, 0, 0, 3, 0, 1, 0x20, 5, 0, 0, 0])) == PTP.ok)
        #expect(PTP.code(of: Data([1, 2])) == nil)
    }
}
