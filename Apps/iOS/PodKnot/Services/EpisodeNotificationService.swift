import Foundation
import Observation
import PodKnotCore
import UserNotifications

struct EpisodeNotificationRoute: Equatable, Sendable {
    let feedID: FeedID
    let episodeID: EpisodeID?
}

@MainActor
protocol EpisodeNotificationCenter: AnyObject {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func pendingIdentifiers() async -> Set<String>
    func deliveredIdentifiers() async -> Set<String>
    func add(_ request: UNNotificationRequest) async throws
    func removePending(identifiers: [String])
}

@MainActor
final class SystemEpisodeNotificationCenter: EpisodeNotificationCenter {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) { self.center = center }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func pendingIdentifiers() async -> Set<String> {
        Set(await center.pendingNotificationRequests().map(\.identifier))
    }

    func deliveredIdentifiers() async -> Set<String> {
        Set(await center.deliveredNotifications().map { $0.request.identifier })
    }

    func add(_ request: UNNotificationRequest) async throws {
        try await center.add(request)
    }

    func removePending(identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}

@MainActor @Observable
final class EpisodeNotificationService {
    @ObservationIgnored private let libraryStore: LibraryStore
    @ObservationIgnored private let center: any EpisodeNotificationCenter
    @ObservationIgnored private var drainTask: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherDrain = false
    @ObservationIgnored private var inFlight: [EpisodeID: String] = [:]
    private(set) var permissionStatus: UNAuthorizationStatus = .notDetermined
    var pendingNavigation: EpisodeNotificationRoute?

    @ObservationIgnored private let defaults: UserDefaults

    init(
        libraryStore: LibraryStore,
        center: (any EpisodeNotificationCenter)? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.libraryStore = libraryStore
        self.center = center ?? SystemEpisodeNotificationCenter()
        self.defaults = defaults
    }

    /// The followed podcasts, as this library's feed IDs, whose notifications are on.
    var enabledFeeds: Set<FeedID> {
        let enabled = NotificationPreferences.enabledPodcasts(in: defaults) ?? []
        return Set(libraryStore.snapshot.podcasts.filter { enabled.contains($0.podcastGUID) }.map(\.feedID))
    }

    func isEnabled(_ feedID: FeedID) -> Bool {
        guard let podcast = libraryStore.podcast(feedID: feedID) else { return false }
        return NotificationPreferences.enabledPodcasts(in: defaults)?.contains(podcast.podcastGUID) ?? false
    }

    /// Before notifications were a setting, the choice lived in the library; carry it over once.
    func migrateLegacyPreference() async {
        guard NotificationPreferences.enabledPodcasts(in: defaults) == nil,
              let feeds = try? await libraryStore.legacyNotificationFeeds() else { return }
        let podcasts = feeds.compactMap { libraryStore.podcast(feedID: $0)?.podcastGUID }
        NotificationPreferences.setEnabledPodcasts(Set(podcasts), in: defaults)
    }

    @discardableResult
    func authorizationStatus() async -> UNAuthorizationStatus {
        let result = await center.authorizationStatus()
        permissionStatus = result
        return result
    }

    @discardableResult
    func setEnabled(_ enabled: Bool, for feedID: FeedID) async throws -> UNAuthorizationStatus {
        if let podcast = libraryStore.podcast(feedID: feedID) {
            NotificationPreferences.setEnabled(enabled, podcastGUID: podcast.podcastGUID, in: defaults)
        }
        try await libraryStore.notificationsChanged(enabled, for: feedID)
        if !enabled { await suppressPending(for: feedID) }
        var status = await authorizationStatus()
        if enabled && status == .notDetermined {
            _ = try await center.requestAuthorization()
            status = await authorizationStatus()
        }
        if enabled && Self.canDeliver(status) { await deliverPending() }
        return status
    }

    // Call after unfollow commits too. A started add must complete before removal.
    func suppressPending(for feedID: FeedID) async {
        if let drainTask { await drainTask.value }
        guard let identifiers = try? await libraryStore.notificationIdentifiers(for: feedID) else { return }
        center.removePending(identifiers: identifiers)
    }

    func deliverPending() async {
        if let drainTask {
            needsAnotherDrain = true
            await drainTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.needsAnotherDrain = false
                await self.drain()
            } while self.needsAnotherDrain && !Task.isCancelled
        }
        drainTask = task
        await task.value
        drainTask = nil
    }

    private func drain() async {
        let status = await authorizationStatus()
        guard let candidates = try? await libraryStore.pendingNotificationCandidates(enabledFeeds: enabledFeeds),
              !candidates.isEmpty
        else { return }
        guard Self.canDeliver(status) else {
            Diagnostics.log(.notifications, "\(candidates.count) pending, permission \(status.rawValue) blocks delivery")
            return
        }
        // One center query per drain; identifiers added below are tracked locally.
        var pending = await center.pendingIdentifiers()
        let delivered = await center.deliveredIdentifiers()
        var posted = 0
        var failed = 0
        defer {
            if posted > 0 || failed > 0 {
                Diagnostics.log(.notifications, "posted \(posted)\(failed > 0 ? " · \(failed) failed" : "")")
            }
        }
        for candidate in candidates {
            guard !Task.isCancelled else { return }
            let episodeID = candidate.episodeID
            let identifier = candidate.requestIdentifier
            guard inFlight[episodeID] == nil else { continue }
            inFlight[episodeID] = identifier
            defer { inFlight.removeValue(forKey: episodeID) }
            guard (try? await libraryStore.notificationEligibility(id: episodeID, enabledFeeds: enabledFeeds)) == true else {
                if pending.contains(identifier) { center.removePending(identifiers: [identifier]) }
                continue
            }
            if pending.contains(identifier) || delivered.contains(identifier) {
                if (try? await libraryStore.notificationEligibility(id: episodeID, enabledFeeds: enabledFeeds)) == true {
                    _ = try? await libraryStore.markNotificationSubmitted(id: episodeID, enabledFeeds: enabledFeeds)
                } else if pending.contains(identifier) {
                    center.removePending(identifiers: [identifier])
                }
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = candidate.podcastTitle
            content.body = candidate.title
            content.sound = .default
            content.threadIdentifier = candidate.feedID.rawValue
            content.userInfo = ["feedID": candidate.feedID.rawValue, "episodeGUID": episodeID.guid]
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                pending.insert(identifier)
                posted += 1
                if (try? await libraryStore.notificationEligibility(id: episodeID, enabledFeeds: enabledFeeds)) == true {
                    _ = try? await libraryStore.markNotificationSubmitted(id: episodeID, enabledFeeds: enabledFeeds)
                } else {
                    center.removePending(identifiers: [identifier])
                }
            } catch {
                // The durable pending candidate remains available for a later attempt.
                failed += 1
            }
        }
    }

    func receive(response: UNNotificationResponse) {
        receive(userInfo: response.notification.request.content.userInfo)
    }

    func receive(userInfo: [AnyHashable: Any]) {
        guard let feed = userInfo["feedID"] as? String, !feed.isEmpty else { return }
        let feedID = FeedID(rawValue: feed)
        let episodeID = (userInfo["episodeGUID"] as? String).flatMap {
            $0.isEmpty ? nil : EpisodeID(feedID: feedID, guid: $0)
        }
        pendingNavigation = EpisodeNotificationRoute(feedID: feedID, episodeID: episodeID)
    }

    static func canDeliver(_ status: UNAuthorizationStatus) -> Bool {
        switch status {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }
}

/// Each podcast's New Episode Notifications choice. It is a setting, kept in user defaults like the download
/// settings so `CloudSettingsSync` carries it to the listener's other devices. Podcasts are named by their
/// `PodcastGUID`, which every device shares, not by this library's `FeedID`; the library is told the choice, as
/// feed IDs, when it queues or delivers alerts.
enum NotificationPreferences {
    static let enabledPodcastsKey = "notifications.enabledPodcasts"

    static func enabledPodcasts(in defaults: UserDefaults = .standard) -> Set<String>? {
        defaults.data(forKey: enabledPodcastsKey).flatMap(decode)
    }

    /// For views that bind the stored value with `@AppStorage`.
    static func decode(_ data: Data) -> Set<String>? {
        (try? JSONDecoder().decode([String].self, from: data)).map(Set.init)
    }

    static func setEnabledPodcasts(_ podcasts: Set<String>, in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(podcasts.sorted()), forKey: enabledPodcastsKey)
    }

    static func setEnabled(_ enabled: Bool, podcastGUID: String, in defaults: UserDefaults = .standard) {
        var podcasts = enabledPodcasts(in: defaults) ?? []
        if enabled { podcasts.insert(podcastGUID) } else { podcasts.remove(podcastGUID) }
        setEnabledPodcasts(podcasts, in: defaults)
    }
}
