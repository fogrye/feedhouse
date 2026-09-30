import Foundation
import NaturalLanguage
import Observation
import PodKnotCore

struct DiscoverSection: Identifiable, Equatable, Sendable {
    enum Kind: Hashable, Sendable {
        case genre(Int)
        case language(String)
        case region(String)
    }

    let kind: Kind
    let title: String
    let podcasts: [DirectoryPodcast]

    var id: Kind { kind }
}

/// The chart requests Discover makes for a library: the leading genres in the listener's storefront,
/// popular shows for each other subscribed language, and the device region's overall chart.
struct DiscoverPlan: Equatable, Sendable {
    struct Request: Equatable, Sendable {
        let kind: DiscoverSection.Kind
        let title: String
        let storefront: String
        let genreID: Int?
        /// Chart entries detected in another language are dropped; undetectable entries are kept.
        let languages: Set<String>
    }

    let region: String
    let requests: [Request]
}

enum DiscoverPlanner {
    static let genreLimit = 3
    static let languageLimit = 2

    /// - Parameter languages: The detected language code of each subscribed podcast, when known.
    static func plan(
        podcasts: [StoredPodcast],
        languages: [FeedID: String],
        region: String,
        locale: Locale = .current
    ) -> DiscoverPlan {
        let region = region.lowercased()
        let rankedLanguages = ranked(podcasts.compactMap { languages[$0.feedID] }.map { [$0] })
        let subscribedLanguages = Set(rankedLanguages)
        let regionLanguage = language(ofRegion: region)
        // Genres come from the storefront whose listeners share the library's language, so a
        // listener abroad still sees shows they can follow.
        let genreStorefront = subscribedLanguages.isEmpty || regionLanguage.map(subscribedLanguages.contains) == true
            ? region
            : rankedLanguages.first.flatMap(storefront(forLanguage:)) ?? region

        var requests: [DiscoverPlan.Request] = []
        let genres = ranked(podcasts.map { podcast in
            podcast.categories.compactMap { ApplePodcastGenre(category: $0)?.id }
        })
        for id in genres.prefix(genreLimit) {
            guard let genre = ApplePodcastGenre.all.first(where: { $0.id == id }) else { continue }
            requests.append(DiscoverPlan.Request(
                kind: .genre(id),
                title: "Popular in \(genre.name)",
                storefront: genreStorefront,
                genreID: id,
                languages: subscribedLanguages
            ))
        }
        for code in rankedLanguages where code != regionLanguage {
            guard requests.count(where: { if case .language = $0.kind { true } else { false } }) < languageLimit,
                  let storefront = storefront(forLanguage: code)
            else { continue }
            let name = locale.localizedString(forLanguageCode: code) ?? code
            requests.append(DiscoverPlan.Request(
                kind: .language(code),
                title: "Popular in \(name.localizedCapitalized)",
                storefront: storefront,
                genreID: nil,
                languages: [code]
            ))
        }
        let regionName = locale.localizedString(forRegionCode: region.uppercased()) ?? region.uppercased()
        requests.append(DiscoverPlan.Request(
            kind: .region(region),
            title: "Top in \(regionName)",
            storefront: region,
            genreID: nil,
            languages: []
        ))
        return DiscoverPlan(region: region, requests: requests)
    }

    /// Values ordered by how many podcasts mention them, each podcast counting once per value.
    private static func ranked<Value: Hashable & Comparable>(_ perPodcast: [[Value]]) -> [Value] {
        var counts: [Value: Int] = [:]
        for values in perPodcast {
            for value in Set(values) {
                counts[value, default: 0] += 1
            }
        }
        return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    static func storefront(forLanguage code: String) -> String? {
        Locale.Language(identifier: code).maximalIdentifier
            .split(separator: "-")
            .last
            .flatMap { $0.count == 2 ? $0.lowercased() : nil }
    }

    static func language(ofRegion region: String) -> String? {
        let likely = Locale.Language(identifier: "und-\(region.uppercased())").maximalIdentifier
        return Locale.Language(identifier: likely).languageCode?.identifier
    }
}

enum LanguageDetector {
    private static let minimumConfidence = 0.6

    /// The dominant ISO 639 language code, or nil when the text is too short or ambiguous.
    static func detect(_ text: String) -> String? {
        let plain = text
            .replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard plain.count >= 12 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(plain)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first,
              confidence >= minimumConfidence,
              language != .undetermined
        else {
            return nil
        }
        return Locale.Language(identifier: language.rawValue).languageCode?.identifier
    }
}

@MainActor
@Observable
final class DiscoverDirectory {
    enum State: Equatable {
        case idle, loading, loaded, failed
    }

    nonisolated static let chartLimit = 25
    nonisolated static let sectionLimit = 15
    nonisolated static let minimumSectionSize = 3
    static let freshness: TimeInterval = 6 * 60 * 60

    private(set) var sections: [DiscoverSection] = []
    private(set) var state = State.idle

    private let client: PodcastDirectoryClient
    private let now: @Sendable () -> Date
    private var loadedPlan: DiscoverPlan?
    private var loadedAt: Date?

    init(client: PodcastDirectoryClient, now: @escaping @Sendable () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    /// Loads charts for the library, reusing fresh results while the plan is unchanged.
    func load(library: [StoredPodcast], region: String = Locale.current.region?.identifier ?? "US") async {
        let languages = await Self.detectLanguages(library)
        let plan = DiscoverPlanner.plan(podcasts: library, languages: languages, region: region)
        if plan == loadedPlan, let loadedAt, now().timeIntervalSince(loadedAt) < Self.freshness {
            sections = Self.excludingLibrary(sections, library: library)
            return
        }
        if sections.isEmpty { state = .loading }

        do {
            let fetched = try await Self.fetch(plan, excluding: LibraryExclusion(library), client: client)
            guard let fetched else {
                if sections.isEmpty { state = .failed }
                return
            }
            sections = Self.excludingLibrary(fetched, library: library)
            loadedPlan = plan
            loadedAt = now()
            state = .loaded
        } catch {
            // A cancelled load keeps what the screen already shows.
            if state == .loading { state = sections.isEmpty ? .idle : .loaded }
        }
    }

    @concurrent
    private static func detectLanguages(_ library: [StoredPodcast]) async -> [FeedID: String] {
        var languages: [FeedID: String] = [:]
        for podcast in library {
            let text = [podcast.title, podcast.description].compactMap(\.self).joined(separator: ". ")
            languages[podcast.feedID] = LanguageDetector.detect(text)
        }
        return languages
    }

    /// Nil when no chart could be fetched; charts that fail individually are left out.
    @concurrent
    private static func fetch(
        _ plan: DiscoverPlan,
        excluding library: LibraryExclusion,
        client: PodcastDirectoryClient
    ) async throws -> [DiscoverSection]? {
        let charts = try await withThrowingTaskGroup(of: (Int, [ChartPodcast]?).self) { group in
            for (index, request) in plan.requests.enumerated() {
                group.addTask {
                    let outcome = try await client.topPodcasts(
                        country: request.storefront,
                        genreID: request.genreID,
                        limit: chartLimit
                    )
                    return (index, try? outcome.get())
                }
            }
            var charts = [[ChartPodcast]?](repeating: nil, count: plan.requests.count)
            for try await (index, chart) in group {
                charts[index] = chart
            }
            return charts
        }
        guard charts.contains(where: { $0 != nil }) else { return nil }

        let ids = charts.compactMap(\.self).flatMap { $0.map(\.appleID) }
        guard case .success(let podcasts) = try await client.lookup(ids: ids, country: plan.region) else {
            return nil
        }

        var shown = Set<URL>()
        var sections: [DiscoverSection] = []
        for (request, chart) in zip(plan.requests, charts) {
            guard let chart else { continue }
            var items: [DirectoryPodcast] = []
            for entry in chart where items.count < sectionLimit {
                guard let podcast = podcasts[entry.appleID],
                      !shown.contains(podcast.feedURL),
                      !library.contains(podcast)
                else { continue }
                if !request.languages.isEmpty,
                   let language = LanguageDetector.detect([entry.title, entry.summary].compactMap(\.self).joined(separator: ". ")),
                   !request.languages.contains(language) {
                    continue
                }
                shown.insert(podcast.feedURL)
                items.append(podcast)
            }
            if items.count >= minimumSectionSize {
                sections.append(DiscoverSection(kind: request.kind, title: request.title, podcasts: items))
            }
        }
        return sections
    }

    static func excludingLibrary(_ sections: [DiscoverSection], library: [StoredPodcast]) -> [DiscoverSection] {
        let exclusion = LibraryExclusion(library)
        return sections.compactMap { section in
            let podcasts = section.podcasts.filter { !exclusion.contains($0) }
            guard podcasts.count >= minimumSectionSize else { return nil }
            return DiscoverSection(kind: section.kind, title: section.title, podcasts: podcasts)
        }
    }
}

/// Apple's directory can list a followed show under another feed address, so titles are compared too.
struct LibraryExclusion: Sendable {
    private let urls: Set<URL>
    private let titles: Set<String>

    init(_ library: [StoredPodcast]) {
        urls = Set(library.flatMap { [$0.requestedURL, $0.effectiveURL] }.compactMap(FeedURLNormalizer.normalize))
        titles = Set(library.map(\.title.normalizedTitle))
    }

    func contains(_ podcast: DirectoryPodcast) -> Bool {
        urls.contains(podcast.feedURL) || titles.contains(podcast.title.normalizedTitle)
    }
}

private extension String {
    var normalizedTitle: String {
        trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
