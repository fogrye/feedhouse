import FeedHouseCore
import SwiftUI

/// The chapter title and current-chapter treatment shared by Episode Info and the player.
struct ChapterRowContent: View {
    enum Layout: Equatable {
        case episodeDetail(timestampWidth: CGFloat)
        case player
    }

    let chapter: Chapter
    let active: Bool
    let layout: Layout
    var ad: ChapterAdLabel.Summary?
    /// False where the caller draws the label itself outside the row; the row then only leaves room for it.
    var showsAdInline = true

    var body: some View {
        HStack(spacing: layout == .player ? 12 : 10) {
            Text(PlaybackProgressFormat.time(chapter.startTime))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .modifier(TimestampWidth(layout: layout))
            Text(chapter.title)
                .font(layout == .player ? .subheadline : .body)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let ad {
                // The player draws the label itself, outside the row's button, so it keeps its own identifier;
                // here it only keeps the title clear of it.
                ChapterAdLabel(summary: ad)
                    .opacity(showsAdInline ? 1 : 0)
                    .accessibilityHidden(!showsAdInline)
            }
        }
        .padding(.leading, layout == .player ? 20 : 24)
        .padding(.trailing, layout == .player ? 20 : 16)
        .padding(.vertical, layout == .player ? 14 : 6)
        .frame(maxWidth: .infinity, minHeight: layout == .player ? 56 : 48, alignment: .leading)
        .background {
            if active {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .padding(.horizontal, 8)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.accentColor)
                            .frame(width: 4)
                            .padding(.leading, 12)
                            .padding(.vertical, 12)
                    }
            }
        }
        .contentShape(Rectangle())
    }
}

private struct TimestampWidth: ViewModifier {
    let layout: ChapterRowContent.Layout

    @ViewBuilder
    func body(content: Content) -> some View {
        switch layout {
        case let .episodeDetail(width):
            content.frame(width: width, alignment: .leading)
        case .player:
            content.frame(minWidth: 48, alignment: .leading)
        }
    }
}

#if DEBUG
#Preview("Chapter rows · active and inactive") {
    VStack(spacing: 12) {
        ChapterRowContent(
            chapter: Chapter(title: "The long road to a more thoughtful city", startTime: 330),
            active: true,
            layout: .player
        )
        ChapterRowContent(
            chapter: Chapter(title: "The next chapter", startTime: 650),
            active: false,
            layout: .episodeDetail(timestampWidth: 64)
        )
    }
    .padding()
}
#endif
