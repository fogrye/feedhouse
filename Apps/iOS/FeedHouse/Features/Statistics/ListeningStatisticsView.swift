import FeedHouseCore
import SwiftUI

/// "Listening Statistics": totals, a daily chart and the podcasts and groups behind them, for the period picked
/// at the top. Everything is counted on this iPhone.
struct ListeningStatisticsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(ListeningStatistics.self) private var statistics
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @State private var viewModel = ListeningStatisticsViewModel()
    /// Bumped when the calendar day changes or the app returns to the foreground, so an open screen re-reads "now".
    @State private var dayToken = 0

    var body: some View {
        let report = viewModel.report(statistics: statistics, scope: .all, now: currentDate())
        Group {
            if report.hasAnyListening {
                content(report)
            } else {
                ContentUnavailableView(
                    "No Listening Yet",
                    systemImage: "chart.bar",
                    description: Text("Time you spend listening on this iPhone appears here.")
                )
                .accessibilityIdentifier("statistics.empty")
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .refreshesOnNewDay($dayToken)
        .navigationTitle("Listening Statistics")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: StatisticsDetailRoute.self) { route in
            ListeningStatisticsDetailView(route: route, onPlaybackDockScroll: onPlaybackDockScroll)
        }
    }

    /// Reading the token makes the body depend on it, so bumping it re-evaluates with a fresh date.
    private func currentDate() -> Date {
        _ = dayToken
        return Date()
    }

    private func content(_ report: ListeningStatisticsReport) -> some View {
        let groups = viewModel.groupItems(in: report, libraryStore: libraryStore, groupLibrary: groupLibrary)
        let podcasts = viewModel.podcastItems(in: report, libraryStore: libraryStore)
        return ScrollView {
            LazyVStack(spacing: 0) {
                Picker("Period", selection: $viewModel.period) {
                    ForEach(StatisticsPeriod.allCases) { period in
                        Text(period.title).tag(period)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("statistics.period")
                .padding(.horizontal, 16)
                .padding(.top, 16)

                StatisticsTotalCard(
                    total: StatisticsFormat.total(report.totalSeconds),
                    periodLabel: report.periodLabel,
                    comparison: report.comparison,
                    accessibilityIdentifier: "statistics.total"
                )
                .equatable()
                .padding(.horizontal, 16)
                .padding(.top, 12)

                StatisticsValueCard(rows: [
                    StatisticsValueRow(
                        id: "statistics.episodesCompleted", label: "Episodes completed",
                        value: "\(report.episodesCompleted)"
                    ),
                    StatisticsValueRow(
                        id: "statistics.longestDay", label: "Longest listening day",
                        value: report.longestDay ?? "—"
                    ),
                    StatisticsValueRow(
                        id: "statistics.streak", label: "Current streak",
                        value: StatisticsFormat.streak(report.currentStreakDays)
                    )
                ])
                .equatable()
                .padding(.horizontal, 16)
                .padding(.top, 12)

                StatisticsBarChartCard(
                    title: report.chart.title,
                    callout: report.chart.callout,
                    bars: report.chart.bars,
                    accessibilityIdentifier: "statistics.chart"
                )
                .equatable()
                .padding(.horizontal, 16)
                .padding(.top, 12)

                if !groups.isEmpty {
                    sectionHeader("By Group", identifier: "statistics.groups.header", topPadding: 32)
                    shareRows(groups, period: report.period, identifierPrefix: "statistics.group.")
                    Text("Time counts toward a group when you play from that group.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 32)
                        .padding(.top, 18)
                }

                if !podcasts.isEmpty {
                    sectionHeader(
                        "By Podcast", identifier: "statistics.podcasts.header", topPadding: groups.isEmpty ? 32 : 48
                    )
                    shareRows(podcasts, period: report.period, identifierPrefix: "statistics.podcast.")
                }

                Text("Calculated on this iPhone. Listening history is never included in usage analytics.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.top, groups.isEmpty && podcasts.isEmpty ? 24 : 18)
                    .accessibilityIdentifier("statistics.footer")
            }
            .padding(.bottom, 24)
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .accessibilityIdentifier("statistics.root")
    }

    /// 17 pt regular in the label colour, 20 pt from the edge (Sketch section title).
    private func sectionHeader(_ title: String, identifier: String, topPadding: CGFloat) -> some View {
        Text(title)
            .font(.body)
            .foregroundStyle(Color(uiColor: .label))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, topPadding)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(identifier)
    }

    /// Rows are direct children of the lazy stack, so only the visible ones are built.
    private func shareRows(
        _ items: [StatisticsShareItem], period: StatisticsPeriod, identifierPrefix: String
    ) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            StatisticsShareLinkRow(
                item: item, period: period, identifier: identifierPrefix + item.id, showsSeparator: index > 0
            )
            .equatable()
        }
    }
}

/// A full-width row that pushes a podcast's or group's detail: the share row, a chevron and the separator above it.
private struct StatisticsShareLinkRow: View, Equatable {
    let item: StatisticsShareItem
    let period: StatisticsPeriod
    let identifier: String
    let showsSeparator: Bool

    private static let leadingInset: CGFloat = 20

    var body: some View {
        let row = StatisticsShareRow(item: item)
        NavigationLink(value: StatisticsDetailRoute(scope: item.scope, period: period)) {
            HStack(spacing: 0) {
                row
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, height: 44)
                    .accessibilityHidden(true)
            }
            .padding(.leading, Self.leadingInset)
            .padding(.trailing, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel)
        .accessibilityIdentifier(identifier)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .top) {
            if showsSeparator {
                Divider().padding(.leading, Self.leadingInset + row.separatorLeading)
            }
        }
    }
}

#if DEBUG
@MainActor
private func previewStatistics(feedID: FeedID) -> ListeningStatistics {
    let statistics = ListeningStatistics()
    let calendar = Calendar.current
    let now = Date()
    var counters = ListeningStatistics.Counters()
    for offset in 0..<21 {
        guard let day = calendar.date(byAdding: .day, value: -offset, to: now) else { continue }
        let seconds = Double(1_200 + (offset * 1_700) % 6_000)
        counters.secondsByDay[ListeningStatistics.dayKey(day, calendar: calendar)] = [feedID.rawValue: seconds]
        counters.sessions.append(.init(start: day.addingTimeInterval(-seconds), end: day, feedID: feedID.rawValue, groupID: nil, seconds: seconds))
        if offset % 3 == 0 {
            counters.completions.append(.init(date: day, feedID: feedID.rawValue, groupID: nil))
        }
    }
    statistics.replaceForFixtures(counters)
    return statistics
}

#Preview("Listening Statistics") {
    PreviewHost { context in
        NavigationStack {
            ListeningStatisticsView()
        }
        .environment(previewStatistics(feedID: context.podcast.feedID))
    }
}

#Preview("Listening Statistics · dark") {
    PreviewHost { context in
        NavigationStack {
            ListeningStatisticsView()
        }
        .environment(previewStatistics(feedID: context.podcast.feedID))
    }
    .preferredColorScheme(.dark)
}

#Preview("Listening Statistics · empty") {
    PreviewHost { _ in
        NavigationStack {
            ListeningStatisticsView()
        }
        .environment(ListeningStatistics())
    }
}
#endif
