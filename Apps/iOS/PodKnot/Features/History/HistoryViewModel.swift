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

    func hasHistory(in libraryStore: LibraryStore, current: EpisodeID?) -> Bool {
        !Self.entries(
            episodes: libraryStore.snapshot.episodes,
            podcasts: libraryStore.snapshot.podcasts,
            current: current ?? libraryStore.snapshot.current
        ).isEmpty
    }

    func sections(in libraryStore: LibraryStore, current: EpisodeID?, now: Date = .now) -> [DaySection] {
        Self.sections(
            episodes: libraryStore.snapshot.episodes,
            podcasts: libraryStore.snapshot.podcasts,
            current: current ?? libraryStore.snapshot.current,
            filter: filter,
            query: searchText,
            now: now
        )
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
        return episodes.compactMap { episode -> (entry: Entry, listenedAt: Date)? in
            guard let podcastTitle = titlesByFeed[episode.id.feedID] else { return nil }
            let listenedAt: Date?
            if episode.id == current {
                listenedAt = now
            } else if episode.lastListenedAt != nil || episode.listening.furthestPosition > 0 {
                listenedAt = episode.lastListenedAt ?? episode.listening.updatedAt ?? episode.listening.completedAt
            } else {
                listenedAt = nil
            }
            guard let listenedAt else { return nil }
            return (Entry(episode: episode, podcastTitle: podcastTitle), listenedAt)
        }
        .sorted {
            ($0.listenedAt, $0.entry.episode.id.guid) > ($1.listenedAt, $1.entry.episode.id.guid)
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
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections = [DaySection]()
        for (entry, listenedAt) in entries(episodes: episodes, podcasts: podcasts, current: current, now: now) {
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
            let day = calendar.startOfDay(for: listenedAt)
            if let last = sections.last, last.day == day {
                sections[sections.count - 1] = DaySection(day: day, title: last.title, entries: last.entries + [entry])
            } else {
                sections.append(DaySection(
                    day: day, title: dayTitle(day, now: now, calendar: calendar), entries: [entry]
                ))
            }
        }
        return sections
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
