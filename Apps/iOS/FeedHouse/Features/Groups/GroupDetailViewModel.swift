import FeedHouseCore
import Foundation
import Observation

/// Transient state of a group's detail screen. The group itself, its lineup and the plan are read from the services.
@MainActor @Observable
final class GroupDetailViewModel {
    struct Subtitle: Equatable {
        let text: String
        /// "In plan · 2nd · after Tech News" is drawn in the accent colour.
        let isAccent: Bool
    }

    /// What Mark All as Played changed, so Undo can put it back.
    private struct MarkedPlayed {
        let episodeIDs: [EpisodeID]
        /// The marked episodes that sat in Up Next, in queue order.
        let queuedIDs: [EpisodeID]
    }

    var undoMessage: String?
    var showsManagePodcasts = false
    var showsDeleteConfirmation = false
    var markingPlayedFailed = false
    private(set) var isChangingPlayed = false
    private var lastMarked: MarkedPlayed?

    /// "3 podcasts · Newest first · One per podcast" | "In plan · 2nd · after Tech News" | "No podcasts yet" |
    /// "3 podcasts · All caught up".
    static func subtitle(
        group: PodcastGroup,
        memberCount: Int,
        hasLineup: Bool,
        planPosition: Int?,
        previousPlanGroupName: String?
    ) -> Subtitle {
        guard memberCount > 0 else { return Subtitle(text: "No podcasts yet", isAccent: false) }
        let podcasts = GroupSettingsFormat.podcastCount(memberCount)
        guard hasLineup else { return Subtitle(text: "\(podcasts) · All caught up", isAccent: false) }
        if let planPosition {
            var text = "In plan · \(GroupFormat.ordinal(planPosition + 1))"
            if let previousPlanGroupName { text += " · after \(previousPlanGroupName)" }
            return Subtitle(text: text, isAccent: true)
        }
        let rules = group.rules
        let text = [podcasts, GroupFormat.label(rules.episodeOrder), GroupFormat.label(rules.rotation)]
            .joined(separator: " · ")
        return Subtitle(text: text, isAccent: false)
    }

    /// Marks the lineup's unplayed episodes played one at a time (each marking also leaves Up Next); episodes
    /// already played stay as they are. The toast counts what really changed.
    func markAllAsPlayed(
        _ lineup: [EpisodeID], queued: [EpisodeID], actions: EpisodeActions, library: LibraryStore
    ) {
        let unplayed = lineup.filter { library.episode(id: $0)?.isPlayed == false }
        guard !unplayed.isEmpty, !isChangingPlayed else { return }
        isChangingPlayed = true
        Task {
            defer { isChangingPlayed = false }
            var marked: [EpisodeID] = []
            for id in unplayed {
                do {
                    try await actions.setPlayed(id, isPlayed: true)
                    marked.append(id)
                } catch {
                    markingPlayedFailed = true
                }
            }
            guard !marked.isEmpty else { return }
            let markedSet = Set(marked)
            lastMarked = MarkedPlayed(episodeIDs: marked, queuedIDs: queued.filter { markedSet.contains($0) })
            undoMessage = "Marked \(marked.count) as played"
        }
    }

    /// Marks the same episodes unplayed again and puts back the ones that were in Up Next.
    func undoMarkedPlayed(actions: EpisodeActions, player: PlayerProxy) {
        guard let marked = lastMarked else { return }
        lastMarked = nil
        Task {
            var restored: Set<EpisodeID> = []
            for id in marked.episodeIDs {
                do {
                    try await actions.setPlayed(id, isPlayed: false)
                    restored.insert(id)
                } catch {
                    markingPlayedFailed = true
                }
            }
            let requeue = marked.queuedIDs.filter { restored.contains($0) }
            if !requeue.isEmpty { player.addToQueue(requeue) }
        }
    }
}
