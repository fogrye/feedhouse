import PodKnotCore
import SwiftUI
import UIKit

struct PlayerTitleBlock: View {
    let prepared: PreparedSnapshot
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void

    var body: some View {
        let episodeID = prepared.identity.episodeID

        VStack(alignment: .leading, spacing: 5) {
            MarqueeText(
                prepared.title,
                uiFont: .systemFont(
                    ofSize: UIFont.preferredFont(forTextStyle: .title2).pointSize,
                    weight: .semibold
                ),
                isActive: PlayerMorphCoordinator.shared.chromeVisible
                    && !PlayerMorphCoordinator.shared.isMorphing,
                initialDelay: 2,
                viewportStyle: .expandedPlayer,
                progressIdentity: progressIdentity("expanded-player", episodeID: episodeID),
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
                isActive: PlayerMorphCoordinator.shared.chromeVisible
                    && !PlayerMorphCoordinator.shared.isMorphing,
                initialDelay: 2,
                viewportStyle: .expandedPlayer,
                progressIdentity: progressIdentity("expanded-player-podcast", episodeID: episodeID),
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

    private func progressIdentity(_ prefix: String, episodeID: EpisodeID) -> String {
        "\(prefix):\(episodeID.feedID.rawValue)|\(episodeID.guid)|\(prepared.identity.itemGeneration)"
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
