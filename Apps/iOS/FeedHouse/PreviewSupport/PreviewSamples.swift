#if DEBUG
import Foundation
import FeedHouseCore

enum PreviewSampleError: Error {
    case missingPodcast
    case missingEpisode
    case playbackSelectionFailed
}

@MainActor
enum PreviewSamples {
    private static let feedURL = URL(string: "https://preview.invalid/field-notes.xml")!
    private static let secondFeedURL = URL(string: "https://preview.invalid/side-trails.xml")!

    private static let chapters = [
        Chapter(title: "Finding the trail", startTime: 0),
        Chapter(title: "A map of small things", startTime: 330),
        Chapter(title: "Signals after dark", startTime: 720),
        Chapter(title: "The way home", startTime: 1_350)
    ]

    /// Titles default to the sample show; snapshot tests override them to pin long-title layouts.
    struct Titles {
        var podcast = "Field Notes"
        var currentEpisode = "The Shape of a Trail"
    }

    private static func podcast(_ titles: Titles) -> Podcast {
        Podcast(
            requestedURL: feedURL,
            effectiveURL: feedURL,
            title: titles.podcast,
            author: "Mara Chen",
            description: "Stories about landscapes, design and the quiet infrastructure connecting them.",
            websiteURL: URL(string: "https://preview.invalid/field-notes"),
            categories: [PodcastCategory(name: "Science"), PodcastCategory(name: "Design", parent: "Arts")],
            episodes: [
                Episode(
                    guid: "trail-001", title: titles.currentEpisode,
                    description: "<p>Follow the first signal through a changing landscape.</p>",
                    enclosureURL: URL(string: "https://preview.invalid/trail-001.mp3")!,
                    publicationDate: Date(timeIntervalSince1970: 1_778_889_600), duration: 1_920,
                    chapters: chapters
                ),
                Episode(
                    guid: "trail-002", title: "Listening to the City",
                    enclosureURL: URL(string: "https://preview.invalid/trail-002.mp3")!,
                    publicationDate: Date(timeIntervalSince1970: 1_778_284_800), duration: 1_440
                ),
                Episode(
                    guid: "trail-003", title: "The Long Way Home",
                    enclosureURL: URL(string: "https://preview.invalid/trail-003.mp3")!,
                    publicationDate: Date(timeIntervalSince1970: 1_777_680_000), duration: 2_240
                )
            ]
        )
    }

    private static let companion = Podcast(
        requestedURL: secondFeedURL,
        effectiveURL: secondFeedURL,
        title: "Side Trails",
        author: "Mara Chen",
        description: "Short dispatches from the same studio.",
        episodes: [
            Episode(
                guid: "side-001", title: "A Brief Detour",
                enclosureURL: URL(string: "https://preview.invalid/side-001.mp3")!,
                publicationDate: Date(timeIntervalSince1970: 1_776_902_400), duration: 780
            )
        ]
    )

    static func seed(_ library: LibraryStore, scenario: PreviewScenario, titles: Titles = Titles()) async throws -> (
        podcast: StoredPodcast, episode: StoredEpisode
    ) {
        _ = try await library.follow(podcast(titles))
        _ = try await library.follow(companion)
        guard let storedPodcast = library.podcast(url: feedURL) else { throw PreviewSampleError.missingPodcast }
        let currentID = EpisodeID(feedID: storedPodcast.feedID, guid: "trail-001")
        guard let episode = library.episode(id: currentID) else { throw PreviewSampleError.missingEpisode }

        if scenario == .empty {
            try await library.unfollow(feedID: storedPodcast.feedID)
            guard let companionPodcast = library.podcast(url: secondFeedURL) else {
                throw PreviewSampleError.missingPodcast
            }
            try await library.unfollow(feedID: companionPodcast.feedID)
        } else {
            try await library.setQueue([
                EpisodeID(feedID: storedPodcast.feedID, guid: "trail-002"),
                EpisodeID(feedID: storedPodcast.feedID, guid: "trail-003")
            ])
            guard let selection = try await library.selectPlaybackEpisode(currentID) else {
                throw PreviewSampleError.playbackSelectionFailed
            }
            let snapshot = library.snapshot
            let metadata = PlaybackSessionMetadata(
                queue: snapshot.queue, rate: snapshot.rate,
                sleepDeadline: snapshot.sleepDeadline, sleepEndEpisode: snapshot.sleepEndEpisode
            )
            try await library.enqueuePlaybackCheckpoint(
                PlaybackCheckpoint(
                    token: selection.token, position: scenario == .paused ? 768 : 330, mediaDuration: nil,
                    occurredAt: Date(), reason: .pause
                ),
                metadata: metadata
            ).value
        }
        return (storedPodcast, episode)
    }

    static func prepared(podcast: StoredPodcast, episode: StoredEpisode) -> PreparedSnapshot {
        PreparedSnapshot(
            input: PlayerPreparedInput(
                identity: PlaybackIdentity(episodeID: episode.id, itemGeneration: 1),
                title: episode.title, podcastTitle: podcast.title,
                author: episode.author,
                publicationDate: episode.publicationDate, duration: episode.duration,
                artworkURL: episode.artworkURL ?? podcast.artworkURL,
                chapters: episode.chapters
            ),
            artwork: nil, palette: .fallback, revision: 1
        )
    }
}
#endif
