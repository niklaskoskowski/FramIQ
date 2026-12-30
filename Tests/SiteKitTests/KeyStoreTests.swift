import Foundation
import Testing
@testable import SiteKit

@Suite(.serialized) struct KeyStoreTests {
    private let store = KeyStore(service: "framiq.test.\(UUID().uuidString)")

    private func password(_ id: String) async throws -> String { try await store.keys(id, asking: false).password }

    @Test func keepsOnlyTheNewestKeys() async throws {
        try await store.save(SiteKeys(password: "a"), "one", name: "Test")
        #expect(try await password("one") == "a")
        try await store.save(SiteKeys(password: "b"), "one", name: "Test")
        // Its name starts the same.
        try await store.save(SiteKeys(password: "c"), "one-more", name: "Test")
        #expect(try await password("one") == "b")
        await store.remove("one")
        await #expect(throws: KeyStoreError.missing) { _ = try await password("one") }
        #expect(try await password("one-more") == "c")
        await store.remove("one-more")
    }

    @Test func keepsTheKeysWhenTheNewBuildDoesNotTakeThem() async throws {
        let site = Site(address: URL(string: "https://example.com/framiq.php")!)
        try await store.save(SiteKeys(password: "a"), site.id, name: site.name)
        await store.handOver([site], to: URL(filePath: "/usr/bin/false"))
        #expect(try await password(site.id) == "a")
        await store.remove(site.id)
    }
}
