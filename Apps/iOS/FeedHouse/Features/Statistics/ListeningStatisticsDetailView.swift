import FeedHouseCore
import SwiftUI

/// One podcast's or group's listening for the span chosen on the overview (`StatisticsDetailRoute`); pages on its own from there.
struct ListeningStatisticsDetailView: View {
    let route: StatisticsDetailRoute
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        route: StatisticsDetailRoute,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.route = route
        self.onPlaybackDockScroll = onPlaybackDockScroll
        _viewModel = State(initialValue: ListeningStatisticsViewModel(period: route.period, offset: route.offset))
    }

    @Environment(ListeningStatistics.self) private var statistics
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @State private var viewModel: ListeningStatisticsViewModel
    /// Bumped when the calendar day changes or the app returns to the foreground.
    @State private var dayToken = 0

    var body: some View {
        let report = viewModel.report(statistics: statistics, scope: route.scope, now: currentDate())
        let header = viewModel.detailHeader(
            for: route.scope, report: report, libraryStore: libraryStore, groupLibrary: groupLibrary
        )
        Group {
            if let header {
                content(report, header: header)
            } else {
                ContentUnavailableView(
                    "Not Available",
                    systemImage: "chart.bar",
                    description: Text("This podcast or group is no longer in your library.")
                )
                .accessibilityIdentifier("statistics.detail.unavailable")
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(header?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .refreshesOnNewDay($dayToken)
    }

    /// Reading the token makes the body depend on it, so bumping it re-evaluates with a fresh date.
    private func currentDate() -> Date {
        _ = dayToken
        return Date()
    }

    private func content(_ report: ListeningStatisticsReport, header: StatisticsDetailHeader) -> some View {
        let footer = StatisticsFormat.footer(report, includesPrivacy: false)
        let recent = report.mostRecentSession?.components(separatedBy: " · ")
        let recentValue = recent?.first ?? "—"
        let recentDetail: String? = recent.flatMap { $0.count > 1 ? $0.dropFirst().joined(separator: " · ") : nil }
        let tiles = [
            StatisticsTile(
                id: "statistics.detail.episodesCompleted", title: "Episodes finished",
                value: "\(report.episodesCompleted)"
            ),
            StatisticsTile(
                id: "statistics.detail.longestDay", title: "Longest day",
                value: report.longestDaySeconds.map(StatisticsFormat.total) ?? "—",
                detail: report.longestDay
            ),
            StatisticsTile(
                id: "statistics.detail.averageSession", title: "Average session",
                value: report.averageSessionSeconds.map(StatisticsFormat.session) ?? "—"
            ),
            StatisticsTile(
                id: "statistics.detail.recentSession", title: "Most recent",
                value: recentValue, detail: recentDetail
            )
        ]
        return ScrollView {
            VStack(spacing: 12) {
                StatisticsDetailHeaderView(header: header)
                    .equatable()
                StatisticsSummaryCard(report: report, identifierPrefix: "statistics.detail.") { step in
                    withAnimation(.snappy) { viewModel.page(by: step) }
                }
                .equatable()
                StatisticsTileGrid(tiles: tiles)
                    .equatable()
                if !footer.isEmpty {
                    Text(footer)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 24)
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .accessibilityIdentifier("statistics.detail.root")
    }
}

/// Artwork or group stack, name and "The Verge · 14 episodes played".
private struct StatisticsDetailHeaderView: View, Equatable {
    let header: StatisticsDetailHeader

    var body: some View {
        HStack(spacing: 12) {
            StatisticsArtworkView(
                artwork: header.artwork, coverSize: 48, ringColor: Color(uiColor: .systemGroupedBackground)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(header.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                if let subtitle = header.subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([header.title, header.subtitle].compactMap { $0 }.joined(separator: ", "))
        .accessibilityIdentifier("statistics.detail.header")
    }
}

#if DEBUG
#Preview("Statistics detail") {
    PreviewHost { context in
        NavigationStack {
            ListeningStatisticsDetailView(route: StatisticsDetailRoute(scope: .podcast(context.podcast.feedID), period: .week))
        }
        .environment(previewDetailStatistics(feedID: context.podcast.feedID))
    }
}

#Preview("Statistics detail · not available") {
    PreviewHost { _ in
        NavigationStack {
            ListeningStatisticsDetailView(
                route: StatisticsDetailRoute(scope: .group(UUID()), period: .month)
            )
        }
        .environment(ListeningStatistics())
    }
}

@MainActor
private func previewDetailStatistics(feedID: FeedID) -> ListeningStatistics {
    let statistics = ListeningStatistics()
    let calendar = Calendar.current
    let now = Date()
    var counters = ListeningStatistics.Counters()
    for offset in 0..<14 {
        guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
        let seconds = Double(900 + (offset * 1_300) % 4_800)
        counters.secondsByDay[ListeningStatistics.dayKey(day, calendar: calendar)] = [feedID.rawValue: seconds]
        counters.sessions.append(
            .init(start: day.addingTimeInterval(-seconds), end: day, feedID: feedID.rawValue, groupID: nil, seconds: seconds)
        )
        counters.completions.append(.init(date: day, feedID: feedID.rawValue, groupID: nil))
    }
    statistics.replaceForFixtures(counters)
    return statistics
}
#endif
