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

    /// The listener placed `episodeID` at the front of Up Next (Play Next). While a plan is active it stays ahead of
    /// the plan's sections.
    func placedNext(_ episodeID: EpisodeID)

    /// Playing `playing` interrupted the unfinished `episodeID`; `upcoming` is Up Next without either. Returns
    /// whether it goes back into Up Next, recording where. Without a plan it goes first. With one it rejoins its
    /// plan group when that group has other episodes queued; otherwise it goes first among the rest while the plan
    /// plays everything else after it, and leaves Up Next when the plan stops.
    func keepsInterrupted(_ episodeID: EpisodeID, upcoming: [EpisodeID], playing: EpisodeID) -> Bool

    /// Up Next or the playing episode changed: episodes of the "playing next" head, or kept with the rest, that are
    /// neither queued nor playing are forgotten, writing the plan only when it actually changes.
    func queueChanged(current: EpisodeID?, upcoming: [EpisodeID])
}
