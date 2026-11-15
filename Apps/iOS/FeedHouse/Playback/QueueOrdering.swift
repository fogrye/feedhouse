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

    /// The listener is about to place `episodeID` at the front of Up Next (Play Next), before the queue is ordered:
    /// an automatic entry becomes the listener's.
    func willPlaceNext(_ episodeID: EpisodeID)

    /// Another episode replaced the unfinished `episodeID`. It goes back into Up Next only if it was started from
    /// Up Next: the listener's entry first (ahead of the plan's sections when there is a plan), an automatic one
    /// leading its source, a catch-up row as that row. Returns whether it goes back, recording where.
    func keepsInterrupted(_ episodeID: EpisodeID) -> Bool

    /// A different episode became current, from Up Next or not. The ordering records where it came from so leaving
    /// it can put it back.
    func playingStarted(_ episodeID: EpisodeID, fromUpNext: Bool)

    /// The listener removed these from Up Next (Remove, Clear Up Next). Called before they leave.
    func listenerRemoved(_ episodeIDs: [EpisodeID])

    /// Next Episode left the playing episode, which goes nowhere.
    func skipped(_ episodeID: EpisodeID)

    /// A played or listened state changed: what the sources want may differ.
    func listeningChanged()

    /// Up Next or the playing episode changed: records of episodes that are neither queued nor playing (the "playing
    /// next" head, interrupted and automatic ones) are forgotten, and the playing record goes when another episode
    /// plays. The plan is written only when it actually changes, and a reconcile is scheduled.
    func queueChanged(current: EpisodeID?, upcoming: [EpisodeID])
}
