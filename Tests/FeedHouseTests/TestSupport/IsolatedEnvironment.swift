import Foundation
import XCTest
@testable import FeedHouse

extension XCTestCase {
    /// A fresh directory, removed when the test ends.
    func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The name of a fresh defaults suite, removed when the test ends.
    func makeIsolatedDefaultsSuite() -> String {
        let name = "FeedHouseTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: name)?.removePersistentDomain(forName: name) }
        return name
    }

    /// Fresh defaults, removed when the test ends.
    func makeIsolatedDefaults() throws -> UserDefaults {
        try XCTUnwrap(UserDefaults(suiteName: makeIsolatedDefaultsSuite()))
    }

    /// A sync state store backed by in-memory secrets, its own defaults suite and its own directory.
    func makeIsolatedSyncStateStore(secrets: InMemorySecrets = InMemorySecrets()) throws -> GPodderStateStore {
        GPodderStateStore(defaultsSuiteName: makeIsolatedDefaultsSuite(), secrets: secrets,
                          directory: try makeTemporaryDirectory())
    }
}
