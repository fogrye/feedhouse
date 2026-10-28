import Foundation
@testable import FeedHouse

enum InMemorySecretsError: Error { case setFailed, removeFailed, locked }

/// A keychain stand-in that can fail chosen writes and act locked.
final class InMemorySecrets: GPodderSecretStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var failingSetKey: String?
    private var failingSetText: String?
    private var failingRemoveKey: String?
    private var readsLocked = false
    private var listingLocked = false
    private var thisDeviceOnlyFlags: [String: Bool] = [:]

    /// The next write to `key` throws `setFailed`.
    func failNextSet(forKey key: String) { withLock { failingSetKey = key } }
    /// The next write of a value containing `text` throws `setFailed`.
    func failNextSet(containing text: String) { withLock { failingSetText = text } }
    /// The next removal of `key` throws `removeFailed`.
    func failNextRemove(forKey key: String) { withLock { failingRemoveKey = key } }
    /// Reads throw `locked` while set, like a keychain before first unlock.
    func lockReads(_ locked: Bool) { withLock { readsLocked = locked } }
    /// Listing keys throws `locked` while set.
    func lockListing(_ locked: Bool) { withLock { listingLocked = locked } }

    func value(for key: String) throws -> String? {
        try withLock {
            if readsLocked { throw InMemorySecretsError.locked }
            return values[key]
        }
    }

    /// Whether the last write to `key` asked for this-device-only storage; nil when never written.
    func lastThisDeviceOnly(forKey key: String) -> Bool? { withLock { thisDeviceOnlyFlags[key] } }

    func set(_ value: String, for key: String, thisDeviceOnly: Bool) throws {
        try withLock {
            if failingSetKey == key || failingSetText.map(value.contains) == true {
                failingSetKey = nil
                failingSetText = nil
                throw InMemorySecretsError.setFailed
            }
            values[key] = value
            thisDeviceOnlyFlags[key] = thisDeviceOnly
        }
    }

    func removeValue(for key: String) throws {
        try withLock {
            if failingRemoveKey == key {
                failingRemoveKey = nil
                throw InMemorySecretsError.removeFailed
            }
            values.removeValue(forKey: key)
        }
    }

    func keys(withPrefix prefix: String) throws -> [String] {
        try withLock {
            if listingLocked { throw InMemorySecretsError.locked }
            return values.keys.filter { $0.hasPrefix(prefix) }.sorted()
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
