import FeedHouseCore
import SwiftUI

/// The order the group plays its podcasts in (Group Settings › Podcast order). The list is always in reorder mode.
struct PodcastOrderView: View {
    let groupID: UUID

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary

    var body: some View {
        let members = groupLibrary.group(id: groupID).map {
            GroupMembers.followed(in: $0, podcasts: libraryStore.podcasts)
        } ?? []
        List {
            Text("Plays in this order")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .listRowInsets(.init(top: 8, leading: 20, bottom: 8, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            ForEach(members, id: \.feedID) { podcast in
                PodcastRow(title: podcast.title, subtitle: podcast.author, artworkURL: podcast.artworkURL, newEpisodeCount: 0)
                    .listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowSeparator(.hidden)
                    .overlay(alignment: .bottom) {
                        if podcast.feedID != members.last?.feedID {
                            Divider()
                                .padding(.leading, 68)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("group.order.podcast.\(podcast.title)")
            }
            .onMove { source, destination in
                move(members.map(\.podcastGUID), from: source, to: destination)
            }
            Text("Drag to reorder. The first podcast plays first.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .listRowInsets(.init(top: 8, leading: 20, bottom: 8, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .environment(\.editMode, .constant(.active))
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Podcast Order")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("group.order.list")
    }

    /// Reorders the followed members; podcasts the listener no longer follows keep their place in the group.
    private func move(_ guids: [String], from source: IndexSet, to destination: Int) {
        var reordered = guids
        reordered.move(fromOffsets: source, toOffset: destination)
        guard reordered != guids else { return }
        groupLibrary.update(groupID) { group in
            group.podcastGUIDs = GroupMembers.replacingFollowed(in: group.podcastGUIDs, with: reordered)
            group.hasCustomPodcastOrder = true
        }
    }
}

#if DEBUG
#Preview("Podcast order") {
    GroupPreviewScreen { groupID in
        PodcastOrderView(groupID: groupID)
    }
}
#endif
