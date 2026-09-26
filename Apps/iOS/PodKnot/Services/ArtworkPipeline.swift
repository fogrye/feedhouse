import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// One URL owns a fixed set of decoded/encoded variants. Originals are never
/// persisted, and URLSession has no second disk cache outside our byte budget.
actor ArtworkPipeline {
    struct Prepared: Sendable {
        var snapshots: [Int: ArtworkSnapshot]
        var expiresAt: Date
        var entry: ArtworkDiskCache.Entry?
        var canStore = true
        var writeToDisk = true
    }

    private final class Box {
        let value: Prepared
        init(_ value: Prepared) { self.value = value }
    }

    private struct Request {
        let id: UUID
        let task: Task<Prepared, Never>
    }

    private let session: URLSession
    private let disk: ArtworkDiskCache
    private let memory = NSCache<NSURL, Box>()
    private var requests: [URL: Request] = [:]
    private var generation: UInt64 = 0
    private var clearing: Task<Void, Error>?

    init(session: URLSession?, disk: ArtworkDiskCache) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60
            self.session = URLSession(configuration: configuration)
        }
        self.disk = disk
        memory.totalCostLimit = 24 * 1_024 * 1_024
        memory.countLimit = 64
    }

    func cached(for url: URL) async -> Prepared? {
        if let clearing { _ = try? await clearing.value }
        let version = generation
        if let cached = memory.object(forKey: url as NSURL)?.value {
            await disk.touch(for: url)
            return version == generation ? cached : nil
        }
        guard let entry = await disk.entry(for: url), version == generation else { return nil }
        let snapshots = Self.decode(entry.variants)
        guard snapshots.count == Self.sizes.count else {
            try? await disk.remove(for: url)
            return nil
        }
        let prepared = Prepared(snapshots: snapshots, expiresAt: entry.expiresAt, entry: entry)
        remember(prepared, for: url)
        return prepared
    }

    func refresh(_ url: URL) async -> Prepared {
        if let clearing { _ = try? await clearing.value }
        // Register before the first suspension, including disk lookup: different
        // size requests and simultaneous cold starts share the entire operation.
        if let existing = requests[url] { return await existing.task.value }
        let version = generation
        let id = UUID()
        let task = Task { [self] in await load(url, version: version) }
        requests[url] = Request(id: id, task: task)
        let value = await task.value
        if requests[url]?.id == id { requests[url] = nil }
        return value
    }

    private func load(_ url: URL, version: UInt64) async -> Prepared {
        let old = await cached(for: url)
        guard version == generation, !Task.isCancelled else { return Self.failure() }
        if let old, old.expiresAt > Date() { return old }
        let result = await Self.fetch(url, previous: old, session: session)
        guard version == generation, !Task.isCancelled else { return Self.failure() }
        if result.canStore {
            if result.writeToDisk, let entry = result.entry {
                // Disk-cache failures cannot prevent artwork from displaying.
                try? await disk.store(entry, for: url)
            }
            guard version == generation else { return Self.failure() }
            remember(result, for: url)
        } else {
            memory.removeObject(forKey: url as NSURL)
            try? await disk.remove(for: url)
        }
        return version == generation ? result : Self.failure()
    }

    private func remember(_ value: Prepared, for url: URL) {
        // Encoded variants are owned by disk, not duplicated in the memory cache.
        var resident = value
        resident.entry?.variants = [:]
        let cost = resident.snapshots.values.reduce(0) { total, snapshot in
            total + (snapshot.image?.cgImage.map { $0.bytesPerRow * $0.height } ?? 1)
        }
        memory.setObject(Box(resident), forKey: url as NSURL, cost: cost)
    }

    func removeMemory() { memory.removeAllObjects() }

    func clear() async throws {
        if let clearing { return try await clearing.value }
        generation &+= 1
        for request in requests.values { request.task.cancel() }
        requests.removeAll()
        memory.removeAllObjects()
        let task = Task { [disk] in try await disk.removeAll() }
        clearing = task
        defer { clearing = nil }
        try await task.value
    }

    func diskUsage() async throws -> Int { try await disk.usage() }
    func maintain() async { try? await disk.maintain() }

    private static let sizes = [128, 256, 512]

    private static func failure(previous: Prepared? = nil) -> Prepared {
        // A bounded negative cache prevents a broken publisher image from being
        // retried on every row appearance, but never persists failures to disk.
        var value = previous ?? Prepared(snapshots: [:], expiresAt: .distantPast, entry: nil)
        value.expiresAt = Date().addingTimeInterval(60)
        value.writeToDisk = false
        return value
    }

    private static func fetch(_ url: URL, previous: Prepared?, session: URLSession) async -> Prepared {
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
                // A memory hit carries metadata only; regenerate the bounded
                // encodings on revalidation rather than retaining duplicate data.
                if entry.variants.isEmpty { entry.variants = encode(previous.snapshots) }
                return Prepared(snapshots: previous.snapshots, expiresAt: entry.expiresAt,
                                entry: entry, canStore: !headers.noStore)
            }
            guard (200..<300).contains(response.statusCode),
                  let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return failure(previous: previous) }
            var snapshots: [Int: ArtworkSnapshot] = [:]
            for size in sizes {
                guard let image = thumbnail(source, size: size) else { return failure(previous: previous) }
                snapshots[size] = snapshot(image)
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

    private static func snapshot(_ image: CGImage) -> ArtworkSnapshot {
        let image = UIImage(cgImage: image)
        return ArtworkSnapshot(image: image, palette: ArtworkStore.palette(for: image), isFallback: false)
    }

    private static func decode(_ variants: [Int: Data]) -> [Int: ArtworkSnapshot] {
        var result: [Int: ArtworkSnapshot] = [:]
        for size in sizes {
            guard let data = variants[size],
                  let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = thumbnail(source, size: size) else { continue }
            result[size] = snapshot(image)
        }
        return result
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
            guard let value else { return nil }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return formatter.date(from: value)
        }
    }
}
