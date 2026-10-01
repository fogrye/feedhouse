import Foundation
import XCTest
@testable import PodKnot

final class ArtworkDiskCacheTests: XCTestCase {
    private let artworkURL = URL(string: "https://artwork.example/cover?edition=1")!

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtworkDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
    }

    private func sample(at date: Date, bytes: Int = 96, expiresAt: Date? = nil) -> ArtworkDiskCache.Entry {
        ArtworkDiskCache.Entry(
            variants: [128: Data(repeating: 1, count: bytes), 256: Data(repeating: 2, count: bytes)],
            expiresAt: expiresAt ?? date.addingTimeInterval(600),
            etag: "\"revision-1\"",
            lastModified: "Wed, 21 Oct 2015 07:28:00 GMT",
            lastAccess: date,
            cacheControl: "max-age=600"
        )
    }

    func testRestartPreservesVariantsAndValidatorsAndNormalizesURL() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let original = sample(at: now)
        let cache = ArtworkDiskCache(directory: directory)
        try await cache.store(original, for: artworkURL, now: now)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(names.count, 1)
        XCTAssertEqual(names[0].count, 72)
        XCTAssertFalse(names[0].contains("artwork.example"))

        let restarted = ArtworkDiskCache(directory: directory)
        let equivalent = URL(string: "HTTPS://ARTWORK.EXAMPLE:443/cover?edition=1#section")!
        let restored = await restarted.entry(for: equivalent, now: now.addingTimeInterval(30))
        XCTAssertEqual(restored?.variants, original.variants)
        XCTAssertEqual(restored?.expiresAt, original.expiresAt)
        XCTAssertEqual(restored?.etag, original.etag)
        XCTAssertEqual(restored?.lastModified, original.lastModified)
        XCTAssertEqual(restored?.cacheControl, original.cacheControl)
    }

    func testUsageIncludesEncodedMetadataAndReplacementAdjustsExactBytes() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let cache = ArtworkDiskCache(directory: directory)
        try await cache.store(sample(at: now), for: artworkURL, now: now)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).first)
        let firstSize = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertGreaterThan(firstSize, 192) // Includes validators, dates, and plist framing.
        let firstUsage = try await cache.usage()
        XCTAssertEqual(firstUsage, firstSize)

        try await cache.store(sample(at: now, bytes: 500), for: artworkURL, now: now)
        let secondSize = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        let secondUsage = try await cache.usage()
        XCTAssertEqual(secondUsage, secondSize)
        XCTAssertGreaterThan(secondUsage, firstUsage)
        try await cache.remove(for: artworkURL)
        let emptyUsage = try await cache.usage()
        XCTAssertEqual(emptyUsage, 0)
    }

    func testUsagePrunesExternallyDiscoveredFilesOverBudget() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let entry = sample(at: now)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytesPerFile = try encoder.encode(entry).count
        let cache = ArtworkDiskCache(directory: directory, byteLimit: bytesPerFile * 2 - 1,
                                     trimLimit: bytesPerFile)
        try await cache.store(entry, for: artworkURL, now: now)
        let original = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).first)
        // Simulates a valid orphan discovered after the actor indexed its directory.
        let orphan = directory.appendingPathComponent(String(repeating: "a", count: 64) + ".artwork")
        try FileManager.default.copyItem(at: original, to: orphan)
        let usage = try await cache.usage()
        XCTAssertEqual(usage, bytesPerFile)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
    }

    func testLRUTrimsToLowWaterMarkAcrossRestart() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        let one = artworkURL
        let two = URL(string: "https://artwork.example/two")!
        let three = URL(string: "https://artwork.example/three")!
        let entry = sample(at: start, bytes: 512)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let size = try encoder.encode(entry).count
        let cache = ArtworkDiskCache(directory: directory, byteLimit: size * 2 + 1, trimLimit: size + 1)
        try await cache.store(entry, for: one, now: start)
        try await cache.store(sample(at: start.addingTimeInterval(61), bytes: 512),
                              for: two, now: start.addingTimeInterval(61))
        await cache.touch(for: one, now: start.addingTimeInterval(122))
        await cache.touch(for: one, now: start.addingTimeInterval(130)) // No second mtime update.
        try await cache.store(sample(at: start.addingTimeInterval(140), bytes: 512),
                              for: three, now: start.addingTimeInterval(140))
        let restarted = ArtworkDiskCache(directory: directory, byteLimit: size * 2 + 1, trimLimit: size + 1)
        let oldest = await restarted.entry(for: two, now: start.addingTimeInterval(150))
        let newest = await restarted.entry(for: three, now: start.addingTimeInterval(150))
        let middle = await restarted.entry(for: one, now: start.addingTimeInterval(150))
        XCTAssertNil(oldest)
        XCTAssertNotNil(newest)
        // Trimming to one file removes the earlier touch as well as the oldest entry.
        XCTAssertNil(middle)
        let finalUsage = try await restarted.usage()
        XCTAssertLessThanOrEqual(finalUsage, size + 1)
    }

    func testTouchPersistsAccessWithoutRewritingDataMoreThanOncePerMinute() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        let cache = ArtworkDiskCache(directory: directory)
        try await cache.store(sample(at: start), for: artworkURL, now: start)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).first)
        let initialBytes = try Data(contentsOf: file)
        await cache.touch(for: artworkURL, now: start.addingTimeInterval(60))
        await cache.touch(for: artworkURL, now: start.addingTimeInterval(90))
        let persisted = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date)
        XCTAssertEqual(persisted.timeIntervalSince1970, start.addingTimeInterval(60).timeIntervalSince1970,
                       accuracy: 0.01)
        XCTAssertEqual(try Data(contentsOf: file), initialBytes)
        let restarted = ArtworkDiskCache(directory: directory)
        let restored = await restarted.entry(for: artworkURL, now: start.addingTimeInterval(91))
        XCTAssertEqual(try XCTUnwrap(restored).lastAccess.timeIntervalSince1970,
                       start.addingTimeInterval(60).timeIntervalSince1970, accuracy: 0.01)
    }

    func testOversizeEntryIsNotRetainedAndReplacesPreviousEntry() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let cache = ArtworkDiskCache(directory: directory, byteLimit: 600, trimLimit: 400)
        try await cache.store(sample(at: now, bytes: 32), for: artworkURL, now: now)
        let original = await cache.entry(for: artworkURL, now: now)
        XCTAssertNotNil(original)
        try await cache.store(sample(at: now, bytes: 1024), for: artworkURL, now: now)
        let discarded = await cache.entry(for: artworkURL, now: now)
        XCTAssertNil(discarded)
        let bytes = try await cache.usage()
        XCTAssertEqual(bytes, 0)
    }

    func testExpiredHTTPResponseRemainsForRevalidationButUnusedFilesExpire() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date()
        let cache = ArtworkDiskCache(directory: directory, maxUnusedAge: 30 * 86_400)
        try await cache.store(sample(at: start, expiresAt: start.addingTimeInterval(-1)),
                              for: artworkURL, now: start)
        let stale = await cache.entry(for: artworkURL, now: start.addingTimeInterval(60))
        XCTAssertNotNil(stale)
        XCTAssertLessThan(try XCTUnwrap(stale?.expiresAt), start)
        try await cache.maintain(now: start.addingTimeInterval(30 * 86_400 + 61))
        let unused = await cache.entry(for: artworkURL, now: start.addingTimeInterval(30 * 86_400 + 61))
        XCTAssertNil(unused)
    }

    func testStartupRemovesCorruptionAndInterruptedWrites() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let cache = ArtworkDiskCache(directory: directory)
        try await cache.store(sample(at: now), for: artworkURL, now: now)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).first)
        try Data("broken plist".utf8).write(to: file)
        try Data(repeating: 42, count: 2048).write(to: directory.appendingPathComponent("abandoned.tmp"))
        let restarted = ArtworkDiskCache(directory: directory)
        let corrupt = await restarted.entry(for: artworkURL, now: now)
        let bytes = try await restarted.usage()
        XCTAssertNil(corrupt)
        XCTAssertEqual(bytes, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testMissingIndexedFileIsReconciledAndDoesNotPreventFurtherStores() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let now = Date()
        let cache = ArtworkDiskCache(directory: directory)
        try await cache.store(sample(at: now), for: artworkURL, now: now)
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).first)
        try FileManager.default.removeItem(at: file)
        let missing = await cache.entry(for: artworkURL, now: now)
        XCTAssertNil(missing)
        let bytes = try await cache.usage()
        XCTAssertEqual(bytes, 0)
        try await cache.store(sample(at: now), for: artworkURL, now: now)
        let restored = await cache.entry(for: artworkURL, now: now)
        XCTAssertNotNil(restored)
    }

    func testPurgedDirectoryRecreatesAndClearOnlyTouchesOwnDirectory() async throws {
        let directory = temporaryDirectory()
        let sibling = temporaryDirectory()
        defer {
            try? FileManager.default.removeItem(at: directory)
            try? FileManager.default.removeItem(at: sibling)
        }
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let preserved = sibling.appendingPathComponent("keep")
        try Data("untouched".utf8).write(to: preserved)
        let now = Date()
        let cache = ArtworkDiskCache(directory: directory)
        try await cache.store(sample(at: now), for: artworkURL, now: now)
        try FileManager.default.removeItem(at: directory)
        let purged = await cache.entry(for: artworkURL, now: now)
        XCTAssertNil(purged)
        try await cache.store(sample(at: now), for: artworkURL, now: now)
        let restored = await cache.entry(for: artworkURL, now: now)
        XCTAssertNotNil(restored)
        try await cache.removeAll()
        let cleared = try await cache.usage()
        XCTAssertEqual(cleared, 0)
        XCTAssertEqual(try Data(contentsOf: preserved), Data("untouched".utf8))
    }
}
