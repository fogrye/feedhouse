import SwiftUI

/// Card surface shared by the statistics screens (Sketch "Card": inset 16, radius 26).
extension View {
    func statisticsCard() -> some View {
        background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
    }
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

// MARK: Total

/// The period's total: "12 h 45 m", the period line and the change against the previous period.
struct StatisticsTotalCard: View, Equatable {
    let total: String
    let periodLabel: String
    let comparison: String?
    let accessibilityIdentifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(total)
                .font(.title.bold())
                .foregroundStyle(.primary)
            if !periodLabel.isEmpty {
                Text(periodLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let comparison {
                Text(comparison)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 20)
        .statisticsCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var spokenLabel: String {
        [total, periodLabel, comparison ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

// MARK: Value rows

struct StatisticsValueRow: Equatable, Identifiable {
    /// The row's accessibility identifier.
    let id: String
    let label: String
    let value: String
}

/// Read-only label and value rows in one card (17 pt label, 17 pt secondary value, inset separators).
struct StatisticsValueCard: View, Equatable {
    let rows: [StatisticsValueRow]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                if index > 0 {
                    Divider().padding(.horizontal, 16)
                }
                StatisticsValueRowView(row: row)
            }
        }
        .statisticsCard()
    }
}

/// One label and value: side by side, or stacked at accessibility text sizes so neither is squeezed into a few
/// characters per line. Kept apart from the card so the card stays plainly `Equatable`.
private struct StatisticsValueRowView: View {
    let row: StatisticsValueRow

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.label)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Text(row.value)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.label)
                        .font(.body)
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Text(row.value)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.label), \(row.value)")
        .accessibilityIdentifier(row.id)
    }
}

// MARK: Chart

/// Bars drawn with plain shapes: the largest in the accent colour, the rest in system gray.
struct StatisticsBarChartCard: View, Equatable {
    let title: String
    let callout: String?
    let bars: [StatisticsBar]
    let accessibilityIdentifier: String

    private static let maxBarHeight: CGFloat = 84
    private static let stubHeight: CGFloat = 4

    var body: some View {
        let maxSeconds = bars.lazy.map(\.seconds).max() ?? 0
        let layout = Self.layout(barCount: bars.count)
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    chartTitle
                    Spacer(minLength: 8)
                    chartCallout
                }
                // At large text sizes the callout drops below the title instead of colliding with it.
                VStack(alignment: .leading, spacing: 2) {
                    chartTitle
                    chartCallout
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: layout.gap) {
                ForEach(bars) { bar in
                    column(bar, maxSeconds: maxSeconds, maxBarWidth: layout.maxBarWidth)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
        .statisticsCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(callout.map { "\(title), \($0)" } ?? title)
        .accessibilityValue(spokenBars)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var chartTitle: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var chartCallout: some View {
        if let callout {
            Text(callout)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func column(_ bar: StatisticsBar, maxSeconds: TimeInterval, maxBarWidth: CGFloat) -> some View {
        VStack(spacing: 8) {
            ZStack(alignment: .bottom) {
                Color.clear.frame(height: Self.maxBarHeight)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(bar.isHighlighted ? AnyShapeStyle(AppTheme.glyphAccent) : AnyShapeStyle(Color(uiColor: .systemGray4)))
                    .frame(maxWidth: maxBarWidth)
                    .frame(height: Self.height(seconds: bar.seconds, maxSeconds: maxSeconds))
            }
            // The invisible digit gives the row its height; the label overlays it, so a label wider than a
            // narrow slot ("15" over a month's bars) spills evenly to both sides instead of truncating.
            // Labels stop growing at xxxLarge so neighbouring columns never overlap.
            Text("0")
                .font(.caption)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay {
                    Text(bar.label)
                        .font(.caption)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
        }
        .frame(maxWidth: .infinity)
    }

    private static func height(seconds: TimeInterval, maxSeconds: TimeInterval) -> CGFloat {
        guard seconds > 0, maxSeconds > 0 else { return stubHeight }
        return max(stubHeight, CGFloat(seconds / maxSeconds) * maxBarHeight)
    }

    /// 7 bars are 28 pt wide; a month's days and a year's months fill their slot with a small gap.
    private static func layout(barCount: Int) -> (gap: CGFloat, maxBarWidth: CGFloat) {
        switch barCount {
        case ...7: (0, 28)
        case ...12: (3, .infinity)
        default: (2, .infinity)
        }
    }

    private var spokenBars: String {
        let listened = bars.filter { $0.seconds > 0 }
        return listened.isEmpty ? "No listening" : listened.map(\.accessibilityLabel).joined(separator: ". ")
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
    ScrollView {
        VStack(spacing: 12) {
            StatisticsTotalCard(
                total: "12 h 45 m", periodLabel: "Week of 21 September",
                comparison: "18% more than the week before", accessibilityIdentifier: "statistics.total"
            )
            StatisticsValueCard(rows: [
                StatisticsValueRow(id: "a", label: "Episodes completed", value: "8"),
                StatisticsValueRow(id: "b", label: "Longest listening day", value: "Saturday"),
                StatisticsValueRow(id: "c", label: "Current streak", value: "6 days")
            ])
            StatisticsBarChartCard(
                title: "Daily listening", callout: "Sat · 2 h 18 m",
                bars: ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"].enumerated().map { index, label in
                    let seconds: TimeInterval = [2400, 3600, 2900, 4800, 3300, 8280, 3900][index]
                    return StatisticsBar(
                        id: index, label: label, accessibilityLabel: "\(label), \(seconds)",
                        seconds: seconds, isHighlighted: index == 5
                    )
                },
                accessibilityIdentifier: "statistics.chart"
            )
        }
        .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
}
#endif
