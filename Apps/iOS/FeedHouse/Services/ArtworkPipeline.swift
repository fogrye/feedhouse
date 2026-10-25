import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// One URL owns a fixed set of encoded variants on disk. Memory keeps decoded
/// images per URL and size, so a row decodes only the variant it draws.
/// Originals are never persisted, and URLSession has no second disk cache
/// outside our byte budget.
actor ArtworkPipeline {
    struct Prepared: Sendable {
        /// Decoded variants; present only after a fetch. Otherwise `snapshot(size:)` decodes from `entry`.
        var snapshots: [Int: ArtworkSnapshot]
        var expiresAt: Date
        var entry: ArtworkDiskCache.Entry?
        var canStore = true
        var writeToDisk = true

        func snapshot(size: Int, extractsPalette: Bool) -> ArtworkSnapshot? {
            snapshots[size] ?? entry?.variants[size].flatMap {
                ArtworkPipeline.decode($0, size: size, extractsPalette: extractsPalette)
            }
        }
    }

    /// One decoded variant, or nil for a failure remembered briefly.
    struct Cached: Sendable {
        let snapshot: ArtworkSnapshot?
        let expiresAt: Date
    }

    private final class Box {
        let value: Cached
        init(_ value: Cached) { self.value = value }
    }

    private let session: URLSession
    private let disk: ArtworkDiskCache
    private let configuration: ArtworkConfiguration
    private let memory = NSCache<NSString, Box>()
    private var requests: [URL: Task<Prepared, Never>] = [:]

    init(session: URLSession?, disk: ArtworkDiskCache, configuration: ArtworkConfiguration) {
        if let session {
            self.session = session
        } else {
            let transport = URLSessionConfiguration.ephemeral
            transport.urlCache = nil
            transport.requestCachePolicy = .reloadIgnoringLocalCacheData
            transport.timeoutIntervalForRequest = 30
            transport.timeoutIntervalForResource = 60
            self.session = URLSession(configuration: transport)
        }
        self.disk = disk
        self.configuration = configuration
        memory.totalCostLimit = configuration.memoryBytes
        memory.countLimit = configuration.memoryCount
    }

    func cached(for url: URL, size: Int) async -> Cached? {
        if let cached = memory.object(forKey: Self.key(url, size))?.value {
            await disk.touch(for: url)
            return cached
        }
        guard let entry = await disk.entry(for: url) else { return nil }
        guard entry.variants.count == configuration.sizes.count,
              let data = entry.variants[size],
              let snapshot = Self.decode(data, size: size, extractsPalette: configuration.extractsPalette)
        else {
            try? await disk.remove(for: url)
            return nil
        }
        let cached = Cached(snapshot: snapshot, expiresAt: entry.expiresAt)
        remember(cached, for: url, size: size)
        return cached
    }

    /// Fetches or revalidates the artwork, sharing the work between sizes and simultaneous callers, and
    /// remembers the requested size.
    func refresh(_ url: URL, size: Int) async -> Cached {
        let prepared = await refresh(url)
        let cached = Cached(snapshot: prepared.snapshot(size: size, extractsPalette: configuration.extractsPalette),
                            expiresAt: prepared.expiresAt)
        guard prepared.canStore else { return cached }
        if prepared.entry == nil, prepared.snapshots.isEmpty {
            // A failure is remembered for every size, so another size doesn't retry it.
            for size in configuration.sizes { remember(cached, for: url, size: size) }
        } else {
            remember(cached, for: url, size: size)
        }
        return cached
    }

    private func refresh(_ url: URL) async -> Prepared {
        // Register before the first suspension, including disk lookup: different
        // size requests and simultaneous cold starts share the entire operation.
        if let existing = requests[url] { return await existing.value }
        let task = Task { [self] in await load(url) }
        requests[url] = task
        let value = await task.value
        requests[url] = nil
        return value
    }

    private func load(_ url: URL) async -> Prepared {
        // The encoded variants come from disk, so revalidation keeps them without re-encoding.
        let old = await disk.entry(for: url).flatMap { entry in
            entry.variants.count == configuration.sizes.count
                ? Prepared(snapshots: [:], expiresAt: entry.expiresAt, entry: entry) : nil
        }
        guard !Task.isCancelled else { return Self.failure() }
        if let old, old.expiresAt > Date() { return old }
        let result = await Self.fetch(url, previous: old, session: session, configuration: configuration)
        guard !Task.isCancelled else { return Self.failure() }
        if result.canStore {
            if result.writeToDisk, let entry = result.entry {
                // Disk-cache failures cannot prevent artwork from displaying.
                try? await disk.store(entry, for: url)
            }
        } else {
            for size in configuration.sizes { memory.removeObject(forKey: Self.key(url, size)) }
            try? await disk.remove(for: url)
        }
        return result
    }

    private func remember(_ value: Cached, for url: URL, size: Int) {
        let cost = value.snapshot?.image?.cgImage.map { $0.bytesPerRow * $0.height } ?? 1
        memory.setObject(Box(value), forKey: Self.key(url, size), cost: cost)
    }

    private static func key(_ url: URL, _ size: Int) -> NSString {
        "\(size) \(url.absoluteString)" as NSString
    }

    func diskUsage() async throws -> Int { try await disk.usage() }
    func maintain() async { try? await disk.maintain() }

    private static func failure(previous: Prepared? = nil) -> Prepared {
        // A bounded negative cache prevents a broken publisher image from being
        // retried on every row appearance, but never persists failures to disk.
        var value = previous ?? Prepared(snapshots: [:], expiresAt: .distantPast, entry: nil)
        value.expiresAt = Date().addingTimeInterval(60)
        value.writeToDisk = false
        return value
    }

    private static func fetch(_ url: URL, previous: Prepared?, session: URLSession,
                              configuration: ArtworkConfiguration) async -> Prepared {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if let etag = previous?.entry?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let modified = previous?.entry?.lastModified { request.setValue(modified, forHTTPHeaderField: "If-Modified-Since") }
        do {
            // download avoids holding arbitrarily large publisher originals in RAM.
            let (file, response) = try await session.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            guard !Task.isCancelled, let response = response as? HTTPURLResponse else {
                return failure(previous: previous)
            }
            let now = Date()
            let headers = Freshness(response: response, now: now,
                                    previousControl: response.statusCode == 304 ? previous?.entry?.cacheControl : nil)
            if response.statusCode == 304, let previous, var entry = previous.entry {
                entry.expiresAt = headers.expiresAt
                entry.etag = response.value(forHTTPHeaderField: "ETag") ?? entry.etag
                entry.lastModified = response.value(forHTTPHeaderField: "Last-Modified") ?? entry.lastModified
                entry.lastAccess = now
                entry.cacheControl = headers.cacheControl
                return Prepared(snapshots: previous.snapshots, expiresAt: entry.expiresAt,
                                entry: entry, canStore: !headers.noStore)
            }
            guard (200..<300).contains(response.statusCode),
                  let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return failure(previous: previous) }
            var snapshots: [Int: ArtworkSnapshot] = [:]
            for size in configuration.sizes {
                guard let image = thumbnail(source, size: size) else { return failure(previous: previous) }
                snapshots[size] = snapshot(image, extractsPalette: configuration.extractsPalette)
            }
            let entry = ArtworkDiskCache.Entry(
                variants: encode(snapshots), expiresAt: headers.expiresAt,
                etag: response.value(forHTTPHeaderField: "ETag"),
                lastModified: response.value(forHTTPHeaderField: "Last-Modified"), lastAccess: now,
                cacheControl: headers.cacheControl
            )
            return Prepared(snapshots: snapshots, expiresAt: entry.expiresAt,
                            entry: entry, canStore: !headers.noStore)
        } catch {
            return failure(previous: previous)
        }
    }

    private static func thumbnail(_ source: CGImageSource, size: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    private static func snapshot(_ image: CGImage, extractsPalette: Bool) -> ArtworkSnapshot {
        let image = UIImage(cgImage: image)
        return ArtworkSnapshot(
            image: image, palette: extractsPalette ? ArtworkStore.palette(for: image) : .fallback, isFallback: false
        )
    }

    fileprivate static func decode(_ data: Data, size: Int, extractsPalette: Bool) -> ArtworkSnapshot? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = thumbnail(source, size: size) else { return nil }
        return snapshot(image, extractsPalette: extractsPalette)
    }

    private static func encode(_ snapshots: [Int: ArtworkSnapshot]) -> [Int: Data] {
        var result: [Int: Data] = [:]
        for (size, snapshot) in snapshots {
            guard let image = snapshot.image?.cgImage else { continue }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, nil)
            if CGImageDestinationFinalize(destination) { result[size] = data as Data }
        }
        return result
    }

    private struct Freshness {
        let expiresAt: Date
        let noStore: Bool
        let cacheControl: String?

        init(response: HTTPURLResponse, now: Date, previousControl: String?) {
            cacheControl = response.value(forHTTPHeaderField: "Cache-Control") ?? previousControl
            let directives = (cacheControl ?? "")
                .lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            noStore = directives.contains("no-store")
            let age = max(0, Double(response.value(forHTTPHeaderField: "Age") ?? "") ?? 0)
            let date = Self.httpDate(response.value(forHTTPHeaderField: "Date")) ?? now
            let currentAge = max(age, now.timeIntervalSince(date))
            if directives.contains("no-cache") || noStore {
                expiresAt = now
            } else if let maxAge = directives.first(where: { $0.hasPrefix("max-age=") }),
                      let seconds = Double(maxAge.dropFirst(8).trimmingCharacters(in: CharacterSet(charactersIn: "\""))) {
                expiresAt = now.addingTimeInterval(max(0, seconds - currentAge))
            } else if let expires = Self.httpDate(response.value(forHTTPHeaderField: "Expires")) {
                expiresAt = now.addingTimeInterval(max(0, expires.timeIntervalSince(date) - currentAge))
            } else {
                // Feeds commonly omit HTTP freshness. Revalidate once per day.
                expiresAt = now.addingTimeInterval(86_400)
            }
        }

        private static func httpDate(_ value: String?) -> Date? {
            value.flatMap { try? Date($0, strategy: .http) }
        }
    }
}
