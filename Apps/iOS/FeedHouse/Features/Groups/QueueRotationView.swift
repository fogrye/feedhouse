import FeedHouseCore
import SwiftUI

/// How the group's podcasts take turns in the queue (Group Settings › Queue rotation).
struct QueueRotationView: View {
    let groupID: UUID

    @Environment(GroupLibrary.self) private var groupLibrary

    var body: some View {
        let current = groupLibrary.group(id: groupID)?.rules.rotation
        Form {
            Section {
                ForEach(GroupRotation.allCases, id: \.self) { rotation in
                    Button {
                        groupLibrary.update(groupID) { $0.rules.rotation = rotation }
                    } label: {
                        QueueRotationRow(rotation: rotation, isSelected: rotation == current)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(GroupFormat.label(rotation)), \(Self.subtitle(rotation))")
                    .accessibilityValue(rotation == current ? "Selected" : "Not selected")
                    .accessibilityAddTraits(rotation == current ? [.isSelected] : [])
                    .accessibilityIdentifier("group.rotation.\(rotation.rawValue)")
                }
            } footer: {
                Text(
                    "Podcasts take turns in the order set under Podcast order. "
                        + "Episode order still decides which episode each podcast plays next."
                )
            }
        }
        .navigationTitle("Queue Rotation")
        .navigationBarTitleDisplayMode(.inline)
    }

    static func subtitle(_ rotation: GroupRotation) -> String {
        switch rotation {
        case .onePerPodcast: "Takes turns: one episode from each podcast."
        case .byReleaseDate: "Mixes every podcast by publish date."
        case .podcastByPodcast: "Plays one podcast’s episodes, then the next."
        }
    }
}

private struct QueueRotationRow: View {
    let rotation: GroupRotation
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(GroupFormat.label(rotation))
                    .foregroundStyle(.primary)
                Text(QueueRotationView.subtitle(rotation))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.labelAccent)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

#if DEBUG
#Preview("Queue rotation") {
    GroupPreviewScreen { groupID in
        QueueRotationView(groupID: groupID)
    }
}
#endif
