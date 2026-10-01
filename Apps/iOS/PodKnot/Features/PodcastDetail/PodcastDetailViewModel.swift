import Observation
import PodKnotCore
import Foundation

@MainActor
@Observable
final class PodcastDetailViewModel {
    var unfollowFailed = false
    var isUnfollowing = false
    var followFailed = false
    var isFollowing = false
    var notificationChangeFailed = false
    var notificationPermissionDenied = false
    var isChangingNotifications = false
    var showsStudio = false
    var showsAbout = false

    /// The feed's latest episodes, from the recent pool, which always holds each followed feed's latest five.
    func latestEpisodes(for feedID: FeedID, in library: LibraryStore) -> [StoredEpisode] {
        let episodes = library.recentEpisodes.filter { $0.id.feedID == feedID }
        return RecentEpisodeRules.newestFirst(episodes).prefix(RecentEpisodes.latestPerFeed).map(\.element)
    }

    func previewEpisodes(_ podcast: Podcast) -> [Episode] {
        podcast.episodes.sorted {
            ($0.publicationDate ?? .distantPast, $0.guid)
                > ($1.publicationDate ?? .distantPast, $1.guid)
        }
    }

    func studioName(for podcast: StoredPodcast, directory: StudioDirectory, library: LibraryStore) -> String? {
        guard let author = podcast.author, !author.isEmpty else { return nil }
        return directory.podcasts(for: author, library: library.podcasts).count > 1 ? author : nil
    }

    func load(feedID: FeedID, notifications: EpisodeNotificationService, refresh: FeedRefreshService) async {
        _ = await notifications.authorizationStatus()
        _ = await refresh.refresh(feedID: feedID, reason: .detail)
    }

    func follow(_ podcast: Podcast, library: LibraryStore, onFollow: ((FeedID) -> Void)?) {
        guard !isFollowing else { return }
        isFollowing = true
        Task {
            defer { isFollowing = false }
            do {
                let feedID: FeedID
                switch try await library.follow(podcast) {
                case .followed(let id), .alreadyFollowing(let id): feedID = id
                }
                onFollow?(feedID)
            } catch {
                followFailed = true
            }
        }
    }

    func toggleNotifications(for feedID: FeedID, enabled: Bool,
                             notifications: EpisodeNotificationService, refresh: FeedRefreshService) {
        guard !isChangingNotifications else { return }
        isChangingNotifications = true
        Task {
            defer { isChangingNotifications = false }
            do {
                let permission = try await notifications.setEnabled(enabled, for: feedID)
                if enabled {
                    if permission == .denied { notificationPermissionDenied = true }
                    _ = await refresh.refresh(feedID: feedID, reason: .notificationBaseline)
                }
            } catch {
                notificationChangeFailed = true
            }
        }
    }

    func unfollow(_ feedID: FeedID, library: LibraryStore,
                  notifications: EpisodeNotificationService, onSuccess: @escaping @MainActor () -> Void) {
        guard !isUnfollowing else { return }
        isUnfollowing = true
        Task {
            defer { isUnfollowing = false }
            do {
                try await library.unfollow(feedID: feedID)
                await notifications.suppressPending(for: feedID)
                onSuccess()
            } catch {
                unfollowFailed = true
            }
        }
    }
}
