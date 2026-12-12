import Observation
import FeedHouseCore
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
    var showsAddToGroup = false
    /// The previewed podcast's feed, once playing one of its episodes stored it (unfollowed).
    private(set) var previewFeedID: FeedID?
    private var isStoringPreview = false
    var previewPlaybackFailed = false

    /// The feed's latest episodes, read by ID so the page redraws only when one of them changes.
    static func latestEpisodes(for feedID: FeedID, in library: LibraryStore) -> [StoredEpisode] {
        (library.feedSummaries[feedID]?.latest ?? []).compactMap { library.episode(id: $0) }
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

    /// Plays or pauses an episode of a podcast that isn't followed. The first play stores the podcast unfollowed, so
    /// the player can resolve its episodes; following it later keeps what was listened to.
    func playPreview(_ episode: Episode, of podcast: Podcast, library: LibraryStore, player: PlayerProxy) {
        if let previewFeedID {
            return player.playOrToggle(EpisodeID(feedID: previewFeedID, guid: episode.guid))
        }
        guard !isStoringPreview else { return }
        isStoringPreview = true
        Task {
            defer { isStoringPreview = false }
            do {
                let feedID = try await library.storePreview(podcast)
                previewFeedID = feedID
                player.playEpisode(EpisodeID(feedID: feedID, guid: episode.guid))
            } catch {
                previewPlaybackFailed = true
            }
        }
    }

    /// Whether a previewed episode is the one loading or playing.
    func isPlayingPreview(_ episode: Episode, player: PlayerProxy) -> Bool {
        guard let previewFeedID,
              player.playback.identity?.episodeID == EpisodeID(feedID: previewFeedID, guid: episode.guid)
        else { return false }
        switch player.playback.state {
        case .loading, .playing, .buffering: return true
        case .idle, .paused, .failed: return false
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
