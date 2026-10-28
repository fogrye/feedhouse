import FeedHouseCore

/// The rules the player applies to Up Next beyond the order episodes were added in: the Up Next plan today.
@MainActor
protocol QueueOrdering: AnyObject {
    /// Up Next in the order it must keep. `playing` is the current episode, which isn't part of `upcoming`: a group
    /// that rotates through its podcasts continues after the playing episode's podcast instead of starting a new
    /// round with the episodes that remain.
    func order(_ upcoming: [EpisodeID], playing: EpisodeID?) -> [EpisodeID]

    /// Whether playing on automatically from the end of an episode into `next` would leave the plan, so playback
    /// stops there and the rest of Up Next stays queued. `upcoming` is Up Next with `next` still in it.
    func stopsBefore(_ next: EpisodeID, upcoming: [EpisodeID], playing: EpisodeID?) -> Bool

    /// The listener placed `episodeID` at the front of Up Next (Play Next, or an interrupted episode kept there).
    /// While a plan is active it stays ahead of the plan's sections.
    func placedNext(_ episodeID: EpisodeID)

    /// Up Next or the playing episode changed: episodes of the "playing next" head that are neither queued nor
    /// playing are forgotten, writing the plan only when the head actually changes.
    func queueChanged(current: EpisodeID?, upcoming: [EpisodeID])
}
