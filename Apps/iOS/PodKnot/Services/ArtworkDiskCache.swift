import CryptoKit
import Foundation

/// Disposable artwork only; audio and library records never enter this directory.
/// All encoded variants and HTTP metadata count toward the 150 MiB high-water
/// mark. Exceeding it evicts least-recently-used entries down to 120 MiB.
/// Entries unused for 30 days expire independently of HTTP freshness: a stale
/// response remains available offline and retains validators until eviction.
/// Startup/hourly reconciliation removes corrupt and abandoned files. Access
/// timestamps are coalesced to one filesystem update per minute per URL.
actor ArtworkDiskCache {
    struct Entry: Codable, Sendable {
        var variants: [Int: Data]
        var expiresAt: Date
        var etag: String?
        var lastModified: String?
        var lastAccess: Date
        var cacheControl: String?

        init(variants: [Int: Data], expiresAt: Date, etag: String?, lastModified: String?,
             lastAccess: Date, cacheControl: String? = nil) {
            self.variants = variants
            self.expiresAt = expiresAt
            self.etag = etag
            self.lastModified = lastModified
            self.lastAccess = lastAccess
            self.cacheControl = cacheControl
        }
    }

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
    }

    private struct FileRecord {
        var bytes: Int
        var lastAccess: Date
    }

    private let directory: URL
    private let byteLimit: Int
    private let trimLimit: Int
    private let maxUnusedAge: TimeInterval
    private let files = FileManager.default
    private var index: [String: FileRecord] = [:]
    private var totalBytes = 0
    private var indexed = false
    private var lastMaintenance: Date?

    init(directory: URL = defaultDirectory, byteLimit: Int = 150 * 1_024 * 1_024,
         trimLimit: Int = 120 * 1_024 * 1_024, maxUnusedAge: TimeInterval = 30 * 86_400) {
        self.directory = directory
        self.byteLimit = byteLimit
        self.trimLimit = trimLimit
        self.maxUnusedAge = maxUnusedAge
    }

    func entry(for url: URL, now: Date = Date()) -> Entry? {
        do {
            try prepare(now: now)
            let name = filename(for: url)
            guard let record = index[name] else { return nil }
            let file = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: file),
                  var entry = try? PropertyListDecoder().decode(Entry.self, from: data),
                  valid(entry)
            else {
                try? discard(name)
                return nil
            }
            entry.lastAccess = record.lastAccess
            touch(name: name, now: now)
            return entry
        } catch {
            return nil
        }
    }

    // Memory-cache hits only touch filesystem metadata, never load image bytes.
    func touch(for url: URL, now: Date = Date()) {
        guard (try? prepare(now: now)) != nil else { return }
        touch(name: filename(for: url), now: now)
    }

    func store(_ entry: Entry, for url: URL, now: Date = Date()) throws {
        try prepare(now: now)
        guard valid(entry) else { throw CacheError.invalidVariants }
        let name = filename(for: url)
        let data = try encoded(entry)
        if data.count > byteLimit {
            try discard(name)
            return
        }
        let file = directory.appendingPathComponent(name)
        try data.write(to: file, options: .atomic)
        try files.setAttributes([.modificationDate: entry.lastAccess], ofItemAtPath: file.path)
        update(name, bytes: data.count, lastAccess: entry.lastAccess)
        try prune(now: now)
    }

    func remove(for url: URL) throws {
        try prepare(now: Date())
        try discard(filename(for: url))
    }

    func removeAll() throws {
        if files.fileExists(atPath: directory.path) {
            try files.removeItem(at: directory)
        }
        index.removeAll()
        totalBytes = 0
        indexed = false
        lastMaintenance = nil
    }

    func usage() throws -> Int {
        let now = Date()
        try prepare(now: now)
        try reconcile()
        try prune(now: now)
        return totalBytes
    }

    func maintain(now: Date = Date()) throws {
        try prepareDirectory()
        try reconcile()
        try prune(now: now)
        lastMaintenance = now
    }

    private enum CacheError: Error {
        case invalidVariants
    }

    private func filename(for url: URL) -> String {
        let normalized = ArtworkStore.normalizedURL(for: url) ?? url
        let digest = SHA256.hash(data: Data(normalized.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined() + ".artwork"
    }

    private func valid(_ entry: Entry) -> Bool {
        !entry.variants.isEmpty && entry.variants.keys.allSatisfy { $0 == 128 || $0 == 256 || $0 == 512 }
    }

    private func encoded(_ entry: Entry) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(entry)
    }

    private func prepareDirectory() throws {
        var isDirectory: ObjCBool = false
        if !files.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            // The OS can purge Library/Caches while this actor is alive.
            index.removeAll()
            totalBytes = 0
            indexed = false
            lastMaintenance = nil
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        } else if !isDirectory.boolValue {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: directory.path])
        }
    }

    private func prepare(now: Date) throws {
        try prepareDirectory()
        if !indexed || lastMaintenance.map({ now.timeIntervalSince($0) >= 3_600 }) == true {
            try reconcile()
            try prune(now: now)
            lastMaintenance = now
        }
    }

    private func reconcile() throws {
        var fresh: [String: FileRecord] = [:]
        var bytes = 0
        let contents = try files.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: []
        )
        for file in contents {
            let name = file.lastPathComponent
            let attributes = try file.resourceValues(
                forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
            )
            guard attributes.isRegularFile == true,
                  name.count == 72, name.hasSuffix(".artwork"),
                  name.dropLast(8).allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
                  let data = try? Data(contentsOf: file),
                  let entry = try? PropertyListDecoder().decode(Entry.self, from: data),
                  valid(entry)
            else {
                // Interrupted atomic writes and corrupt files are disposable.
                try files.removeItem(at: file)
                continue
            }
            let size = attributes.fileSize ?? data.count
            fresh[name] = FileRecord(bytes: size, lastAccess: attributes.contentModificationDate ?? entry.lastAccess)
            bytes += size
        }
        index = fresh
        totalBytes = bytes
        indexed = true
    }

    private func update(_ name: String, bytes: Int, lastAccess: Date) {
        totalBytes += bytes - (index[name]?.bytes ?? 0)
        index[name] = FileRecord(bytes: bytes, lastAccess: lastAccess)
    }

    private func touch(name: String, now: Date) {
        guard let record = index[name], now.timeIntervalSince(record.lastAccess) >= 60 else { return }
        let file = directory.appendingPathComponent(name)
        do {
            try files.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
            update(name, bytes: record.bytes, lastAccess: now)
        } catch {
            // A cache hit never fails because of a vanished or unwritable cache file.
            if !files.fileExists(atPath: file.path) {
                index.removeValue(forKey: name)
                totalBytes -= record.bytes
            }
        }
    }

    private func discard(_ name: String) throws {
        let file = directory.appendingPathComponent(name)
        if files.fileExists(atPath: file.path) {
            try files.removeItem(at: file)
        }
        if let removed = index.removeValue(forKey: name) {
            totalBytes -= removed.bytes
        }
    }

    private func prune(now: Date) throws {
        for (name, record) in index where now.timeIntervalSince(record.lastAccess) > maxUnusedAge {
            try discard(name)
        }
        guard totalBytes > byteLimit else { return }
        let oldest = index.sorted { left, right in
            if left.value.lastAccess == right.value.lastAccess {
                return left.0 < right.0
            }
            return left.value.lastAccess < right.value.lastAccess
        }
        for (name, _) in oldest {
            try discard(name)
            if totalBytes <= trimLimit { break }
        }
    }
}
