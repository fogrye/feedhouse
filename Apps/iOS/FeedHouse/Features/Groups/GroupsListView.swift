import FeedHouseCore
import SwiftUI

/// "Groups": the listener's groups in Groups-sheet order, suggestions below, and a reorder mode.
struct GroupsListView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(\.pushNavigationRoute) private var push
    @State private var viewModel = GroupsListViewModel()

    var body: some View {
        let groups = viewModel.groups(in: libraryStore, groups: groupLibrary)
        let suggestions = viewModel.suggestions(in: libraryStore, groups: groupLibrary)
        Group {
            if groups.isEmpty && suggestions.isEmpty {
                ContentUnavailableView {
                    Label("No Groups", systemImage: "rectangle.stack")
                } description: {
                    Text("Group podcasts to play them together.")
                } actions: {
                    Button("New Group") {
                        push(NewGroupRoute())
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("groups.new")
                }
            } else {
                list(groups: groups, suggestions: suggestions)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Groups")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(viewModel.isReordering)
        .toolbar {
            if !groups.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    if viewModel.isReordering {
                        Button("Done") {
                            viewModel.isReordering = false
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(AppTheme.primary)
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("groups.done")
                    } else {
                        Button("Edit") {
                            viewModel.isReordering = true
                        }
                        .accessibilityIdentifier("groups.edit")
                    }
                }
            }
        }
    }

    private func list(groups: [GroupShelfItem], suggestions: [GroupSuggestionItem]) -> some View {
        List {
            if !groups.isEmpty {
                Section {
                    ForEach(groups) { item in
                        GroupRow(
                            title: item.name,
                            subtitle: item.subtitle,
                            artworkURLs: item.artworkURLs,
                            mode: viewModel.isReordering ? .reorder : .disclosure,
                            isPinned: item.isPinned,
                            accessibilityIdentifier: "groups.row.\(item.name)",
                            pinAccessibilityIdentifier: "groups.row.\(item.name).pin",
                            onSelect: { push(GroupRoute(id: item.id)) },
                            onTogglePin: { viewModel.togglePin(item, groups: groupLibrary) }
                        )
                        .equatable()
                        .groupListRow()
                        .moveDisabled(!viewModel.isReordering)
                    }
                    .onMove { offsets, destination in
                        viewModel.move(from: offsets, to: destination, groups: groupLibrary)
                    }
                } header: {
                    Text("Your Groups").textCase(nil)
                } footer: {
                    Text(
                        viewModel.isReordering
                            ? "Drag to reorder. Order here is the order in the Groups sheet. "
                                + "A pin shows the group on the Up Next bar."
                            : "Order here is the order in the Groups sheet. A pin shows the group on the Up Next bar."
                    )
                }
            }
            if !suggestions.isEmpty {
                Section {
                    ForEach(suggestions) { suggestion in
                        GroupRow(
                            title: suggestion.category,
                            subtitle: suggestion.followedSubtitle,
                            artworkURLs: suggestion.artworkURLs,
                            accessibilityIdentifier: "groups.suggested.\(suggestion.category)",
                            onSelect: { push(suggestion.route) }
                        )
                        .equatable()
                        .groupListRow()
                    }
                } header: {
                    Text("Suggested").textCase(nil)
                } footer: {
                    Text("Based on the categories of podcasts you follow that aren’t in a group yet.")
                }
            }
        }
        .listStyle(.grouped)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, .constant(viewModel.isReordering ? .active : .inactive))
        .accessibilityIdentifier("groups.list")
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
    }
}

private extension View {
    /// Full-width Group Row: edge-to-edge surface, and a separator that starts under the title like the design's.
    func groupListRow() -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
            .alignmentGuide(.listRowSeparatorLeading) { _ in GroupArtworkStack.size.width + 12 }
    }
}

#if DEBUG
#Preview("Groups") {
    PreviewHost { _ in
        NavigationStack {
            GroupsListView()
        }
    }
}
#endif
