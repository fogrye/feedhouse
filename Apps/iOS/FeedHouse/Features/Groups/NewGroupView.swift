import FeedHouseCore
import SwiftUI

/// "New Group": name, followed podcasts to include, then Create Group, which replaces this screen with the group.
struct NewGroupView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        route: NewGroupRoute,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
        _viewModel = State(initialValue: NewGroupViewModel(route: route))
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(\.pushNavigationRoute) private var push
    @State private var viewModel: NewGroupViewModel

    var body: some View {
        let podcasts = viewModel.podcasts(in: libraryStore)
        let selectedCount = viewModel.selection(in: libraryStore).count
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Group name", text: $viewModel.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .accessibilityIdentifier("newGroup.name")
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            } header: {
                Text("Group Name").textCase(nil)
            }
            .listSectionSeparator(.hidden)

            Section {
                searchField
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            } header: {
                Text("Podcasts · \(selectedCount) Selected")
                    .textCase(nil)
                    .accessibilityIdentifier("newGroup.selectedCount")
            }
            .listSectionSeparator(.hidden)

            Section {
                ForEach(podcasts, id: \.feedID) { podcast in
                    NewGroupPodcastRow(
                        title: podcast.title,
                        author: podcast.author,
                        artworkURL: podcast.artworkURL,
                        isOn: viewModel.isSelected(podcast.podcastGUID),
                        onToggle: { viewModel.toggle(podcast.podcastGUID) }
                    )
                    .equatable()
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 56 + 12 }
                }
            } footer: {
                Text(viewModel.footer)
            }
            .listSectionSeparator(.hidden)

            Section {
                Button {
                    create()
                } label: {
                    Text("Create Group")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppTheme.primary)
                .buttonBorderShape(.capsule)
                .disabled(!viewModel.canCreate)
                .accessibilityIdentifier("newGroup.create")
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("New Group")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("newGroup.list")
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .alert("Couldn’t Create Group", isPresented: $viewModel.creationFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Groups on this iPhone can’t be changed right now.")
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search your podcasts", text: $viewModel.searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("newGroup.search")
            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("newGroup.search.clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func create() {
        guard let group = viewModel.create(in: groupLibrary, libraryStore: libraryStore) else { return }
        push.replacingTop(with: GroupRoute(id: group.id))
    }
}

/// A followed podcast with a check circle (Sketch "Group Row/Selectable").
private struct NewGroupPodcastRow: View, Equatable {
    let title: String
    let author: String?
    let artworkURL: URL?
    let isOn: Bool
    let onToggle: () -> Void

    nonisolated static func == (lhs: NewGroupPodcastRow, rhs: NewGroupPodcastRow) -> Bool {
        lhs.title == rhs.title && lhs.author == rhs.author && lhs.artworkURL == rhs.artworkURL && lhs.isOn == rhs.isOn
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                ArtworkView(url: artworkURL, size: 56, accessibilityLabel: "Podcast artwork")
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let author {
                        Text(author)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 24))
                    .foregroundStyle(isOn ? AnyShapeStyle(AppTheme.primary) : AnyShapeStyle(.tertiary))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 80)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, author].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(isOn ? "Selected" : "Not selected")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityIdentifier("newGroup.podcast.\(title)")
        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
    }
}

#if DEBUG
#Preview("New Group") {
    PreviewHost { _ in
        NavigationStack {
            NewGroupView(route: NewGroupRoute(name: "Design", suggestedCategory: "Design"))
        }
    }
}
#endif
