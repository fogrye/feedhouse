import FeedHouseCore
import SwiftUI
import UIKit

struct PlayerTitleBlock: View {
    let prepared: PreparedSnapshot
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void
    @Environment(PlayerMorphCoordinator.self) private var morph

    var body: some View {
        let episodeID = prepared.identity.episodeID

        VStack(alignment: .leading, spacing: 5) {
            MarqueeText(
                prepared.title,
                uiFont: .systemFont(
                    ofSize: UIFont.preferredFont(forTextStyle: .title2).pointSize,
                    weight: .semibold
                ),
                isPaused: !morph.chromeVisible || morph.isMorphing,
                viewportStyle: .expandedPlayer,
                // Shared with the mini player, which takes over its position.
                progressIdentity: "player-title:\(prepared.marqueeIdentity)",
                resetToken: Int(truncatingIfNeeded: prepared.revision)
            )
            .overlay {
                link(identifier: "player.episodeTitle", label: prepared.title) {
                    onOpenEpisode(episodeID, false)
                }
            }

            MarqueeText(
                prepared.podcastTitle,
                uiFont: .preferredFont(forTextStyle: .title3),
                textColor: .secondaryLabel,
                isPaused: !morph.chromeVisible || morph.isMorphing,
                viewportStyle: .expandedPlayer,
                progressIdentity: "player-podcast:\(prepared.marqueeIdentity)",
                resetToken: Int(truncatingIfNeeded: prepared.revision)
            )
            .overlay {
                link(identifier: "player.podcastTitle", label: prepared.podcastTitle) {
                    onOpenPodcast(episodeID.feedID)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func link(
        identifier: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Color.clear
                .contentShape(Rectangle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
    }
}

#if DEBUG
#Preview("Player Title") {
    PreviewHost { context in
        PlayerTitleBlock(
            prepared: context.prepared,
            onOpenEpisode: { _, _ in },
            onOpenPodcast: { _ in }
        )
        .padding()
    }
}
#endif
