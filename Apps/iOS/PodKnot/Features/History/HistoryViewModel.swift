import Foundation
import Observation
import PodKnotCore

@MainActor @Observable
final class HistoryViewModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all, inProgress, finished

        var id: Self { self }

        var title: String {
            switch self {
            case .all: "All"
            case .inProgress: "In Progress"
            case .finished: "Finished"
            }
        }
    }

    struct Entry: Identifiable {
        let episode: StoredEpisode
        let podcastTitle: String
        var id: EpisodeID { episode.id }
    }

    struct DaySection: Identifiable {
        let day: Date
        let title: String
        let entries: [Entry]
        var id: Date { day }
    }

    var filter = Filter.all
    var searchText = ""
    var showsSearch = false
    var openedEpisode: EpisodeID?

    /// What the screen shows, from one pass over the library.
    struct Content {
        let hasHistory: Bool
        let sections: [DaySection]
    }

    private struct CacheKey: Equatable {
        let revision: Int
        let current: EpisodeID?
        let filter: Filter
        let query: String
        let day: Date
    }
    @ObservationIgnored private var cached: (key: CacheKey, content: Content)?

    /// SwiftUI evaluates the screen several times while it opens; the content is derived once per change of the
    /// library, the player's episode, the filter, the search or the day.
    func content(in libraryStore: LibraryStore, current: EpisodeID?, now: Date = .now) -> Content {
        // Reading the slices keeps the view observing them, even when the cached content is reused.
        // swiftlint:disable:next view_all_episodes - History lists every listened episode
        let episodes = libraryStore.allEpisodes
        let podcasts = libraryStore.podcasts
        let current = current ?? libraryStore.session.current
        let key = CacheKey(
            revision: libraryStore.snapshotRevision, current: current, filter: filter, query: searchText,
            day: Calendar.current.startOfDay(for: now)
        )
        if let cached, cached.key == key { return cached.content }
        let content = Self.content(
            episodes: episodes, podcasts: podcasts, current: current,
            filter: filter, query: searchText, now: now
        )
        cached = (key, content)
        return content
    }

    func endSearch() {
        showsSearch = false
        searchText = ""
    }

    func play(_ episode: StoredEpisode, player: PlayerProxy) {
        guard !episode.isPlayed, player.playback.identity?.episodeID == episode.id else {
            player.playEpisode(episode.id)
            return
        }
        switch player.playback.state {
        case .playing, .buffering: player.togglePlayPause()
        case .paused: player.resumePlayback()
        case .idle, .loading, .failed: player.playEpisode(episode.id)
        }
    }

    /// Episodes the listener actually played, newest first. Marking an episode played without listening
    /// leaves no listening evidence, so a bulk Mark All as Played doesn't flood the history. The player's
    /// episode always counts, even before its first checkpoint.
    static func entries(
        episodes: [StoredEpisode],
        podcasts: [StoredPodcast],
        current: EpisodeID?,
        now: Date = .now
    ) -> [(entry: Entry, listenedAt: Date)] {
        let titlesByFeed = Dictionary(podcasts.map { ($0.feedID, $0.title) }, uniquingKeysWith: { first, _ in first })
        // Sorting small keys and building each entry once avoids moving whole episodes around during the sort.
        var keys = [(listenedAt: Date, guid: String, index: Int)]()
        for (index, episode) in episodes.enumerated() where titlesByFeed[episode.id.feedID] != nil {
            let listenedAt: Date?
            if episode.id == current {
                listenedAt = now
            } else if episode.lastListenedAt != nil || episode.listening.furthestPosition > 0 {
                listenedAt = episode.lastListenedAt ?? episode.listening.updatedAt ?? episode.listening.completedAt
            } else {
                listenedAt = nil
            }
            if let listenedAt { keys.append((listenedAt, episode.id.guid, index)) }
        }
        keys.sort { ($0.listenedAt, $0.guid) > ($1.listenedAt, $1.guid) }
        return keys.map { key in
            let episode = episodes[key.index]
            return (Entry(episode: episode, podcastTitle: titlesByFeed[episode.id.feedID]!), key.listenedAt)
        }
    }

    static func sections(
        episodes: [StoredEpisode],
        podcasts: [StoredPodcast],
        current: EpisodeID?,
        filter: Filter,
        query: String,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> [DaySection] {
        content(
            episodes: episodes, podcasts: podcasts, current: current,
            filter: filter, query: query, now: now, calendar: calendar
        ).sections
    }

    /// Linear after the sort: a sync can date hundreds of episodes to the same day, so each day's rows are
    /// collected once rather than copied for every episode added.
    static func content(
        episodes: [StoredEpisode],
        podcasts: [StoredPodcast],
        current: EpisodeID?,
        filter: Filter,
        query: String,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Content {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let listened = entries(episodes: episodes, podcasts: podcasts, current: current, now: now)
        var sections = [DaySection]()
        var day: Date?
        var rows = [Entry]()
        func closeDay() {
            guard let day, !rows.isEmpty else { return }
            sections.append(DaySection(day: day, title: dayTitle(day, now: now, calendar: calendar), entries: rows))
        }
        for (entry, listenedAt) in listened {
            switch filter {
            case .all: break
            case .inProgress: if entry.episode.isPlayed { continue }
            case .finished: if !entry.episode.isPlayed { continue }
            }
            if !query.isEmpty,
               !entry.episode.title.localizedCaseInsensitiveContains(query),
               !entry.podcastTitle.localizedCaseInsensitiveContains(query) {
                continue
            }
            let entryDay = calendar.startOfDay(for: listenedAt)
            if entryDay != day {
                closeDay()
                day = entryDay
                rows = []
            }
            rows.append(entry)
        }
        closeDay()
        return Content(hasHistory: !listened.isEmpty, sections: sections)
    }

    /// Today, Yesterday, a weekday within the past week, then the date ("September 14"), with the year
    /// only when it isn't this year.
    static func dayTitle(_ day: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let today = calendar.startOfDay(for: now)
        let start = calendar.startOfDay(for: day)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        if days <= 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        var style = Date.FormatStyle(
            locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone
        )
        if days < 7 {
            return day.formatted(style.weekday(.wide))
        }
        style = style.month(.wide).day()
        if calendar.component(.year, from: day) != calendar.component(.year, from: now) {
            style = style.year()
        }
        return day.formatted(style)
    }

    static func detail(podcastTitle: String, state: EpisodeRowState, remaining: TimeInterval?) -> String {
        let status: String? = if state == .played {
            "Finished"
        } else {
            remaining.map { "\(Int(ceil(max(0, $0) / 60))) min left" }
        }
        return [podcastTitle, status].compactMap { $0 }.joined(separator: " · ")
    }
}
