import SwiftUI

/// A shelf card for a group (Sketch "Group Card", "Group Card/Suggested", "Group Card/New").
/// Home reads "Next · <podcast>", the Library "3 podcasts · Newest first": the subtitle is the caller's.
struct GroupCard: View, Equatable {
    enum Style: Equatable {
        /// Solid card with a play button (unless `showsPlayButton` is off).
        case standard
        /// Dashed card proposing a group. It draws a decorative "+" and no controls: callers wrap it in a `Menu`
        /// label so the whole card opens the suggestion menu.
        case suggested
        /// Dashed "New Group" card; the whole card is the control.
        case new
    }

    static let cornerRadius: CGFloat = 26
    static let defaultWidth: CGFloat = 177

    let title: String
    let subtitle: String
    let artworkURLs: [URL?]
    var style: Style = .standard
    var width: CGFloat = GroupCard.defaultWidth
    /// `false` for a group with nothing to play: the card keeps its title and opens the group, with no play button.
    var showsPlayButton = true
    var accessibilityIdentifier = "group.card"
    var actionAccessibilityIdentifier = "group.card.action"
    let onSelect: () -> Void
    /// Play (standard) or the suggestion menu (suggested); unused by `.new`.
    var onAction: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: GroupCard, rhs: GroupCard) -> Bool {
        lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.artworkURLs == rhs.artworkURLs
            && lhs.style == rhs.style && lhs.width == rhs.width && lhs.showsPlayButton == rhs.showsPlayButton
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
            && lhs.actionAccessibilityIdentifier == rhs.actionAccessibilityIdentifier
    }

    var body: some View {
        if style == .suggested {
            content
                .background(cardShape.fill(Color(uiColor: .secondarySystemGroupedBackground)))
                .overlay { dashedBorder }
                .overlay(alignment: .topTrailing) { actionButton }
                .contentShape(cardShape)
        } else {
            Button(action: onSelect) {
                content
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityTitle)
            .accessibilityIdentifier(accessibilityIdentifier)
            .background(cardShape.fill(Color(uiColor: .secondarySystemGroupedBackground)))
            .overlay { dashedBorder }
            .overlay(alignment: .topTrailing) { actionButton }
            .contentShape(cardShape)
        }
    }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if style == .new {
                plusBadge
                    .padding(.leading, 12)
                    .padding(.top, 14)
            } else {
                GroupArtworkStack(artworkURLs: artworkURLs)
                    .padding(.leading, 10)
                    .padding(.top, 10)
            }
            Spacer(minLength: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .frame(width: width, alignment: .topLeading)
        .frame(minHeight: 112, alignment: .topLeading)
    }

    private var plusBadge: some View {
        Image(systemName: "plus")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(AppTheme.glyphAccent)
            .frame(width: 36, height: 36)
            .background(AppTheme.softFill, in: Circle())
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var actionButton: some View {
        switch style {
        case .standard:
            if showsPlayButton {
                Button(action: onAction) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(AppTheme.primary, in: Circle())
                        .contentShape(Circle().inset(by: -4))
                }
                .buttonStyle(.plain)
                .padding(.top, 14)
                .padding(.trailing, 12)
                .accessibilityLabel("Play \(title)")
                .accessibilityIdentifier(actionAccessibilityIdentifier)
            }
        case .suggested:
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(AppTheme.glyphAccent)
                .frame(width: 36, height: 36)
                .background(AppTheme.softFill, in: Circle())
                .padding(.top, 14)
                .padding(.trailing, 12)
                .accessibilityHidden(true)
        case .new:
            EmptyView()
        }
    }

    @ViewBuilder
    private var dashedBorder: some View {
        if style != .standard {
            cardShape
                .strokeBorder(
                    AppTheme.glyphAccent.opacity(0.4),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
                .allowsHitTesting(false)
        }
    }

    private var accessibilityTitle: String {
        switch style {
        case .standard: "\(title), \(subtitle)"
        case .suggested: "\(title), \(subtitle)"
        case .new: "\(title), \(subtitle)"
        }
    }
}

#if DEBUG
private struct GroupCardPreviewContent: View {
    let artwork: URL?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                GroupCard(
                    title: "Design & Architecture",
                    subtitle: "Next · Field Atlas",
                    artworkURLs: [artwork, nil, artwork],
                    onSelect: {},
                    onAction: {}
                )
                GroupCard(
                    title: "Technology",
                    subtitle: "Suggested · 4 podcasts",
                    artworkURLs: [artwork, nil, artwork],
                    style: .suggested,
                    onSelect: {},
                    onAction: {}
                )
                GroupCard(
                    title: "New Group",
                    subtitle: "Play podcasts together",
                    artworkURLs: [],
                    style: .new,
                    onSelect: {}
                )
                GroupCard(
                    title: "A very long group name that needs room",
                    subtitle: "3 podcasts · Newest first",
                    artworkURLs: [artwork],
                    onSelect: {},
                    onAction: {}
                )
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

#Preview("Group cards · light") {
    PreviewHost { context in
        GroupCardPreviewContent(artwork: context.podcast.artworkURL)
    }
}

#Preview("Group cards · dark") {
    PreviewHost { context in
        GroupCardPreviewContent(artwork: context.podcast.artworkURL)
    }
    .preferredColorScheme(.dark)
}

#Preview("Group card · accessibility size") {
    PreviewHost { context in
        GroupCard(
            title: "Design & Architecture",
            subtitle: "Next · Field Atlas",
            artworkURLs: [context.podcast.artworkURL],
            onSelect: {},
            onAction: {}
        )
        .padding()
        .environment(\.dynamicTypeSize, .accessibility1)
    }
}
#endif
