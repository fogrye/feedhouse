import Foundation
import Observation
import FeedHouseCore

enum FeedRefreshReason: Sendable, Equatable {
    case scheduled
    case detail
    case notificationBaseline
    case manual

    var forcesRevalidation: Bool { self == .manual || self == .notificationBaseline }
}

struct FeedRefreshSummary: Sendable {
    var attempted = 0
    var succeeded = 0
    var failed = 0
    var cancelled = false
    var newEpisodes = 0
    var queuedAlerts = 0
}

@MainActor @Observable
final class FeedRefreshService {
    typealias Fetch = @Sendable (URL, FeedRequestValidators, Date) async throws -> FeedFetchOutcome

    @ObservationIgnored private let libraryStore: LibraryStore
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let isLowPowerMode: @Sendable () -> Bool
    @ObservationIgnored private let requestTimeout: TimeInterval
    @ObservationIgnored private var activeFeeds = Set<FeedID>()
    @ObservationIgnored private var notificationService: EpisodeNotificationService?
    @ObservationIgnored private var downloadAutomation: DownloadAutomation?
    @ObservationIgnored private weak var upNextPlanner: UpNextPlanner?

    init(
        libraryStore: LibraryStore,
        rssClient: RSSClient = RSSClient(),
        now: @escaping @Sendable () -> Date = Date.init,
        isLowPowerMode: @escaping @Sendable () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        requestTimeout: TimeInterval = 20,
        fetch: Fetch? = nil
    ) {
        self.libraryStore = libraryStore
        self.now = now
        self.isLowPowerMode = isLowPowerMode
        self.requestTimeout = requestTimeout
        self.fetch = fetch ?? { url, validators, date in
            try await rssClient.fetch(
                url: url, validators: validators, now: date,
                cachePolicy: .reloadIgnoringLocalCacheData
            )
        }
    }
    func nextEligibleDate() async -> Date? {
        try? await libraryStore.nextFeedRefreshDate(now: now())
    }


    func attachNotifications(_ service: EpisodeNotificationService) {
        notificationService = service
    }

    func attachDownloadAutomation(_ automation: DownloadAutomation) {
        downloadAutomation = automation
    }

    func attachUpNextPlanner(_ planner: UpNextPlanner) {
        upNextPlanner = planner
    }

    func refresh(feedID: FeedID, reason: FeedRefreshReason = .detail, deadline: Date? = nil) async -> FeedRefreshSummary {
        await refresh(feedIDs: [feedID], reason: reason, deadline: deadline)
    }

    func refreshDueFeeds(reason: FeedRefreshReason = .scheduled, deadline: Date? = nil) async -> FeedRefreshSummary {
        await refresh(feedIDs: nil, reason: reason, deadline: deadline)
    }

    /// Pull-to-refresh on the library: every followed feed, due or not, revalidated with its stored ETag and
    /// Last-Modified. A feed another refresh is already fetching is skipped, never fetched twice. Runs in its own
    /// task so the gesture ending or its view going away doesn't abandon fetches halfway.
    func refreshAllFeeds() async -> FeedRefreshSummary {
        await Task { await refresh(feedIDs: nil, reason: .manual, deadline: nil) }.value
    }

    /// Pull-to-refresh on one podcast: only that feed, even when it was checked minutes ago.
    func refreshFeedNow(_ feedID: FeedID) async -> FeedRefreshSummary {
        await Task { await refresh(feedIDs: [feedID], reason: .manual, deadline: nil) }.value
    }

    private func refresh(feedIDs: Set<FeedID>?, reason: FeedRefreshReason, deadline: Date?) async -> FeedRefreshSummary {
        var summary = FeedRefreshSummary()
        do {
            let candidates = try await libraryStore.feedRefreshCandidates(
                now: now(), feedIDs: feedIDs, force: reason.forcesRevalidation
            )
            let concurrency = isLowPowerMode() ? 1 : 2
            for start in stride(from: 0, to: candidates.count, by: concurrency) {
                guard !Task.isCancelled, deadline.map({ now() < $0 }) ?? true else {
                    summary.cancelled = true
                    break
                }
                let end = min(start + concurrency, candidates.count)
                let batch = candidates[start..<end]
                var started: [FeedRefreshCandidate] = []
                for candidate in batch {
                    guard !Task.isCancelled, deadline.map({ now() < $0 }) ?? true else {
                        summary.cancelled = true
                        break
                    }
                    guard activeFeeds.insert(candidate.feedID).inserted else { continue }
                    do {
                        if try await libraryStore.beginFeedAttempt(
                            feedID: candidate.feedID, at: now(), force: reason.forcesRevalidation
                        ) {
                            started.append(candidate)
                        } else {
                            activeFeeds.remove(candidate.feedID)
                        }
                    } catch {
                        activeFeeds.remove(candidate.feedID)
                        for reserved in started { activeFeeds.remove(reserved.feedID) }
                        throw error
                    }
                }
                guard !started.isEmpty else { continue }
                let fetch = self.fetch
                let timeout = requestTimeout
                let date = now()
                let outcomes = await withTaskGroup(of: (FeedID, FeedRefreshCommitOutcome?).self) { group in
                    for candidate in started {
                        group.addTask {
                            let remaining = deadline.map { $0.timeIntervalSince(date) } ?? timeout
                            let requestDeadline = Date().addingTimeInterval(min(timeout, remaining))
                            do {
                                var outcome = try await Self.fetchUntil(
                                    requestDeadline, url: candidate.url, validators: candidate.validators,
                                    date: date, fetch: fetch
                                )
                                if !candidate.isProxyOnly, Self.proxyIsUnreachable(outcome),
                                   let original = ProxiedFeedURL.original(of: candidate.url) {
                                    // The proxy is down: this attempt reads the original feed. The stored address stays.
                                    let fallbackDeadline = Date().addingTimeInterval(
                                        min(timeout, deadline.map { $0.timeIntervalSinceNow } ?? timeout)
                                    )
                                    if fallbackDeadline.timeIntervalSinceNow > 0,
                                       let direct = try? await Self.fetchUntil(
                                        fallbackDeadline, url: original, validators: FeedRequestValidators(),
                                        date: date, fetch: fetch
                                       ) {
                                        outcome = Self.withoutValidators(direct, primary: outcome)
                                    }
                                }
                                switch outcome {
                                case .modified(let podcast, let metadata):
                                    return (candidate.feedID, .modified(podcast, metadata))
                                case .notModified(let metadata):
                                    return (candidate.feedID, .notModified(metadata))
                                case .failure(_, let metadata):
                                    return (candidate.feedID, .failed(metadata?.retryAfter))
                                }
                            } catch is CancellationError {
                                return (candidate.feedID, Task.isCancelled ? nil : .failed(nil))
                            } catch {
                                return (candidate.feedID, .failed(nil))
                            }
                        }
                    }
                    var results: [(FeedID, FeedRefreshCommitOutcome?)] = []
                    for await result in group { results.append(result) }
                    return results
                }
                for (feedID, outcome) in outcomes {
                    guard !Task.isCancelled else {
                        summary.cancelled = true
                        break
                    }
                    guard let outcome else {
                        summary.cancelled = true
                        continue
                    }
                    // Feed ingest and notification candidates are committed together by the database.
                    do {
                        let permission = await notificationService?.authorizationStatus()
                        let alertsAuthorized = permission.map(EpisodeNotificationService.canDeliver) ?? false
                        let committed = try await libraryStore.commitFeedRefresh(
                            feedID: feedID, outcome: outcome, at: now(), alertsAuthorized: alertsAuthorized,
                            notificationsEnabled: notificationService?.isEnabled(feedID) ?? false
                        )
                        summary.newEpisodes += committed.newEpisodes
                        summary.queuedAlerts += committed.queuedAlerts
                        // Up Next's sources and order: every refresh path (foreground, detail, background) commits here.
                        upNextPlanner?.feedCommitted()
                        if let reason = committed.alertSkipReason {
                            Diagnostics.log(.feeds, "\(committed.newEpisodes) new in \(feedID.rawValue), no alert: \(reason)")
                        }
                        summary.attempted += 1
                        switch outcome {
                        case .modified, .notModified: summary.succeeded += 1
                        case .failed: summary.failed += 1
                        }
                    } catch {
                        summary.failed += 1
                    }
                }
                for candidate in started { activeFeeds.remove(candidate.feedID) }
                if summary.succeeded > 0 { await notificationService?.deliverPending() }
            }
        } catch is CancellationError {
            summary.cancelled = true
        } catch {
            summary.failed += 1
        }
        if summary.succeeded > 0 { downloadAutomation?.feedsRefreshed() }
        if summary.attempted > 0 || summary.failed > 0 || summary.cancelled {
            Diagnostics.log(.feeds, "\(reason) refresh: \(summary.attempted) checked · \(summary.failed) failed · "
                + "\(summary.newEpisodes) new · \(summary.queuedAlerts) alerts queued\(summary.cancelled ? " · cancelled" : "")")
        }
        return summary
    }

    /// A network error or a 5xx from a proxied address; anything else is the feed's own answer.
    private nonisolated static func proxyIsUnreachable(_ outcome: FeedFetchOutcome) -> Bool {
        guard case .failure(let failure, _) = outcome else { return false }
        switch failure {
        case .transport: return true
        case .httpStatus(let status): return (500...599).contains(status)
        default: return false
        }
    }

    /// The original's answer, without validators: its ETag belongs to a different resource than the proxied feed's.
    private nonisolated static func withoutValidators(_ direct: FeedFetchOutcome, primary: FeedFetchOutcome) -> FeedFetchOutcome {
        func bare(_ metadata: FeedResponseMetadata?) -> FeedResponseMetadata {
            FeedResponseMetadata(cacheExpiration: metadata?.cacheExpiration, retryAfter: metadata?.retryAfter)
        }
        switch direct {
        case .modified(let podcast, let metadata): return .modified(podcast, bare(metadata))
        case .notModified(let metadata): return .notModified(bare(metadata))
        case .failure(let failure, let metadata):
            if case .failure(_, let first) = primary { return .failure(failure, metadata ?? first) }
            return direct
        }
    }

    private static func fetchUntil(
        _ deadline: Date, url: URL, validators: FeedRequestValidators, date: Date, fetch: @escaping Fetch
    ) async throws -> FeedFetchOutcome {
        try await withThrowingTaskGroup(of: FeedFetchOutcome.self) { group in
            group.addTask { try await fetch(url, validators, date) }
            group.addTask {
                let interval = deadline.timeIntervalSinceNow
                guard interval > 0 else { throw FeedRequestTimeout() }
                try await Task.sleep(for: .seconds(interval))
                throw FeedRequestTimeout()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }
}

private struct FeedRequestTimeout: Error {}
