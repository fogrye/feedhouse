import SwiftUI

/// Card surface shared by the statistics screens: inset 16 from the screen edge. Small tiles take a tighter radius
/// so the corner stays in proportion to the padding.
extension View {
    func statisticsCard(radius: CGFloat = StatisticsCardRadius.card) -> some View {
        background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
        )
    }
}

enum StatisticsCardRadius {
    /// The summary card and the podcast and group lists.
    static let card: CGFloat = 20
    /// The 14 pt padded tiles.
    static let tile: CGFloat = 14
}

extension View {
    /// Bumps `token` when the calendar day changes or the app becomes active again. A screen that reads the token
    /// while building its body then re-reads "now", so an idle open screen moves on at midnight.
    func refreshesOnNewDay(_ token: Binding<Int>) -> some View {
        modifier(RefreshesOnNewDay(token: token))
    }
}

private struct RefreshesOnNewDay: ViewModifier {
    @Binding var token: Int
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in
                token &+= 1
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { token &+= 1 }
            }
    }
}

enum StatisticsArtwork: Equatable {
    case cover(URL?)
    case stack([URL?])

    /// Width the artwork takes, for aligning separators under the text.
    @MainActor func width(coverSize: CGFloat) -> CGFloat {
        switch self {
        case .cover: coverSize
        case .stack: GroupArtworkStack.size.width
        }
    }
}

struct StatisticsArtworkView: View, Equatable {
    let artwork: StatisticsArtwork
    let coverSize: CGFloat
    /// Ring of a group's stack; it must match the surface the stack sits on.
    var ringColor = Color(uiColor: .secondarySystemGroupedBackground)

    var body: some View {
        switch artwork {
        case .cover(let url):
            ArtworkView(url: url, size: coverSize, accessibilityLabel: "Podcast artwork")
        case .stack(let urls):
            GroupArtworkStack(artworkURLs: urls, ringColor: ringColor)
        }
    }
}

// MARK: Summary

/// The span's range with ‹ › to page through earlier spans, its total, daily average, the change against the span
/// before, and the bars with a dashed average line. A horizontal swipe pages too.
struct StatisticsSummaryCard: View, Equatable {
    let report: ListeningStatisticsReport
    let identifierPrefix: String
    let onPage: (Int) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.report == rhs.report && lhs.identifierPrefix == rhs.identifierPrefix
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            rangeBar
            totals
            StatisticsBarChart(chart: report.chart)
                .accessibilityIdentifier("\(identifierPrefix)chart")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .statisticsCard()
        .contentShape(RoundedRectangle(cornerRadius: StatisticsCardRadius.card, style: .continuous))
        .simultaneousGesture(
            DragGesture(minimumDistance: 24).onEnded { value in
                let horizontal = value.translation.width
                guard abs(horizontal) > 60, abs(horizontal) > abs(value.translation.height) * 1.5 else { return }
                if horizontal > 0, report.canGoBack { onPage(-1) }
                if horizontal < 0, report.canGoForward { onPage(1) }
            }
        )
    }

    private var rangeBar: some View {
        HStack(spacing: 4) {
            pageButton("chevron.left", label: "Earlier", step: -1, enabled: report.canGoBack, id: "previous")
            Text(report.rangeLabel)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .contentTransition(.numericText())
                .accessibilityIdentifier("\(identifierPrefix)range")
            pageButton("chevron.right", label: "Later", step: 1, enabled: report.canGoForward, id: "next")
        }
    }

    private func pageButton(_ symbol: String, label: String, step: Int, enabled: Bool, id: String) -> some View {
        Button {
            onPage(step)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? AnyShapeStyle(AppTheme.glyphAccent) : AnyShapeStyle(.quaternary))
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier("\(identifierPrefix)\(id)")
    }

    private var totals: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(StatisticsFormat.total(report.totalSeconds))
                .font(.largeTitle.bold())
                .monospacedDigit()
                .contentTransition(.numericText())
            Text(report.averageText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if let comparison = report.comparison {
                Label {
                    Text(comparison)
                } icon: {
                    Image(systemName: arrow)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenTotals)
        .accessibilityIdentifier("\(identifierPrefix)total")
    }

    private var arrow: String {
        switch report.change ?? 0 {
        case 1...: "arrow.up.right"
        case ..<0: "arrow.down.right"
        default: "equal"
        }
    }

    private var spokenTotals: String {
        [StatisticsFormat.total(report.totalSeconds), report.rangeLabel, report.averageText, report.comparison ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

/// Bars drawn with plain shapes: the largest in the accent colour, the rest in system gray, and a dashed line at
/// the average with the largest bar's day and time above it.
struct StatisticsBarChart: View, Equatable {
    let chart: StatisticsChart

    private static let maxBarHeight: CGFloat = 110
    private static let stubHeight: CGFloat = 4

    var body: some View {
        let maxSeconds = chart.bars.lazy.map(\.seconds).max() ?? 0
        let layout = Self.layout(barCount: chart.bars.count)
        VStack(alignment: .leading, spacing: 8) {
            Text(chart.callout ?? " ")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(spacing: 8) {
                HStack(alignment: .bottom, spacing: layout.gap) {
                    ForEach(chart.bars) { bar in
                        RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
                            .fill(bar.isHighlighted
                                  ? AnyShapeStyle(AppTheme.glyphAccent) : AnyShapeStyle(Color(uiColor: .systemGray4)))
                            .frame(maxWidth: layout.maxBarWidth)
                            .frame(height: Self.height(seconds: bar.seconds, maxSeconds: maxSeconds))
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: Self.maxBarHeight, alignment: .bottom)
                .overlay(alignment: .bottom) { averageLine(maxSeconds: maxSeconds) }
                labels(gap: layout.gap)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chart.callout.map { "\(chart.title), \($0)" } ?? chart.title)
        .accessibilityValue(spokenBars)
    }

    @ViewBuilder
    private func averageLine(maxSeconds: TimeInterval) -> some View {
        if let average = chart.averageSeconds, maxSeconds > 0 {
            Line()
                .stroke(AppTheme.glyphAccent.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .frame(height: 1)
                .offset(y: -Self.height(seconds: average, maxSeconds: maxSeconds))
                .accessibilityHidden(true)
        }
    }

    /// The invisible digit gives the row its height; each label overlays its slot, so "15" over a month's narrow
    /// bars spills to both sides instead of truncating. Labels stop growing at xxxLarge so columns never overlap.
    private func labels(gap: CGFloat) -> some View {
        HStack(spacing: gap) {
            ForEach(chart.bars) { bar in
                Text("0")
                    .font(.caption2)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .hidden()
                    .frame(maxWidth: .infinity)
                    .overlay {
                        Text(bar.label)
                            .font(.caption2)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
            }
        }
    }

    private static func height(seconds: TimeInterval, maxSeconds: TimeInterval) -> CGFloat {
        guard seconds > 0, maxSeconds > 0 else { return stubHeight }
        return max(stubHeight, CGFloat(seconds / maxSeconds) * maxBarHeight)
    }

    /// 7 bars are 30 pt wide; a month's days and a year's months fill their slot with a small gap.
    private static func layout(barCount: Int) -> (gap: CGFloat, maxBarWidth: CGFloat, radius: CGFloat) {
        switch barCount {
        case ...7: (0, 30, 7)
        case ...12: (4, .infinity, 5)
        default: (2, .infinity, 2)
        }
    }

    private var spokenBars: String {
        let listened = chart.bars.filter { $0.seconds > 0 }
        return listened.isEmpty ? "No listening" : listened.map(\.accessibilityLabel).joined(separator: ". ")
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}

// MARK: Tiles

struct StatisticsTile: Equatable, Identifiable {
    /// The tile's accessibility identifier.
    let id: String
    let title: String
    let value: String
    /// A second line under the value ("Sat 12 Dec").
    var detail: String?
}

/// Two columns of small cards: a caption, a large value and an optional line under it. One column at
/// accessibility sizes.
struct StatisticsTileGrid: View, Equatable {
    let tiles: [StatisticsTile]

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.tiles == rhs.tiles }

    var body: some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 12, alignment: .top),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
        )
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(tiles) { tile in
                VStack(alignment: .leading, spacing: 4) {
                    Text(tile.title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(tile.value)
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(tile.detail ?? " ")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .statisticsCard(radius: StatisticsCardRadius.tile)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([tile.title, tile.value, tile.detail ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
                .accessibilityIdentifier(tile.id)
            }
        }
    }
}

// MARK: Share rows

/// One podcast or group in a By Podcast / By Group list: small values only, so a row redraws only when it changed.
struct StatisticsShareItem: Equatable, Identifiable {
    /// `FeedID.rawValue` or the group's UUID string.
    let id: String
    /// What the row opens.
    let scope: StatisticsScope
    let title: String
    /// "7 h 06 m".
    let subtitle: String
    let accessibilityLabel: String
    /// Share of the largest row, 0...1.
    let fraction: Double
    let artwork: StatisticsArtwork
}

/// Full-width 80 pt row: artwork, name, listened time and a share bar. `StatisticsShareLinkRow` adds the chevron.
struct StatisticsShareRow: View, Equatable {
    let item: StatisticsShareItem

    private static let artworkSpacing: CGFloat = 12
    private static let coverSize: CGFloat = 56

    var body: some View {
        HStack(spacing: Self.artworkSpacing) {
            StatisticsArtworkView(artwork: item.artwork, coverSize: Self.coverSize)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(item.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                StatisticsShareBar(fraction: item.fraction)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.accessibilityLabel)
    }

    /// Where the separator starts: under the title, like the Groups list.
    var separatorLeading: CGFloat {
        item.artwork.width(coverSize: Self.coverSize) + Self.artworkSpacing
    }
}

/// 4 pt capsule: a 12% gray track with an accent fill (Sketch "Share Bar").
struct StatisticsShareBar: View, Equatable {
    let fraction: Double

    var body: some View {
        Capsule()
            .fill(Color(uiColor: .tertiarySystemFill))
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(AppTheme.glyphAccent)
                        .frame(width: fraction > 0 ? max(4, proxy.size.width * min(fraction, 1)) : 0)
                }
            }
            .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview("Statistics components") {
    var counters = ListeningStatistics.Counters()
    let calendar = Calendar.current
    for offset in 0..<20 {
        let day = calendar.date(byAdding: .day, value: -offset, to: Date()) ?? Date()
        counters.secondsByDay[ListeningStatistics.dayKey(day, calendar: calendar)] = ["feed": Double(1_800 + offset * 400 % 5_000)]
    }
    let report = ListeningStatisticsReport(counters: counters, period: .week, scope: .all, now: Date(), calendar: calendar)
    return ScrollView {
        VStack(spacing: 12) {
            StatisticsSummaryCard(report: report, identifierPrefix: "statistics.", onPage: { _ in })
            StatisticsTileGrid(tiles: [
                StatisticsTile(id: "a", title: "Episodes finished", value: "8"),
                StatisticsTile(id: "b", title: "Longest day", value: "2 h 18 m", detail: "Sat 12 Dec"),
                StatisticsTile(id: "c", title: "Current streak", value: "6 days"),
                StatisticsTile(id: "d", title: "Average session", value: "27 min")
            ])
        }
        .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
}
#endif
