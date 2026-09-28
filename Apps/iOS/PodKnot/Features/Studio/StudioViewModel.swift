import Foundation
import Observation
import PodKnotCore

@MainActor
@Observable
final class StudioViewModel {
    func podcasts(for name: String, directory: StudioDirectory, library: LibraryStore) -> [DirectoryPodcast] {
        let latestByURL = library.snapshot.podcasts.reduce(into: [URL: Date]()) { dates, podcast in
            guard let latestID = library.libraryList.latestEpisodeByFeed[podcast.feedID],
                  let date = library.episode(id: latestID)?.publicationDate
            else { return }
            dates[podcast.effectiveURL] = date
        }
        return directory.podcasts(for: name, library: library.snapshot.podcasts).sorted {
            let firstDate = max($0.latestReleaseDate ?? .distantPast, latestByURL[$0.feedURL] ?? .distantPast)
            let secondDate = max($1.latestReleaseDate ?? .distantPast, latestByURL[$1.feedURL] ?? .distantPast)
            return firstDate == secondDate
                ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                : firstDate > secondDate
        }
    }
}
