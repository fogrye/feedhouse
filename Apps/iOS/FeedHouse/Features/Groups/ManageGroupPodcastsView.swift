import FeedHouseCore
import SwiftUI

/// The sheet that picks which followed podcasts belong to a group. Done saves; Cancel discards.
struct ManageGroupPodcastsView: View {
    let groupID: UUID

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary

    var body: some View {
        if let group = groupLibrary.group(id: groupID) {
            ManageGroupPodcastsContent(group: group, podcasts: libraryStore.podcasts)
        }
    }
}

/// Split from the sheet so its view model is built once, from the group as the sheet opened.
private struct ManageGroupPodcastsContent: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @State private var viewModel: ManageGroupPodcastsViewModel

    init(group: PodcastGroup, podcasts: [StoredPodcast]) {
        _viewModel = State(initialValue: ManageGroupPodcastsViewModel(group: group, podcasts: podcasts))
    }

    var body: some View {
        let byGUID = Dictionary(
            libraryStore.podcasts.map { ($0.podcastGUID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let rows = viewModel.rowOrder.compactMap { byGUID[$0] }.filter(viewModel.matchesSearch)
        NavigationStack {
            List {
                Section {
                    searchField
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                } header: {
                    Text("\(viewModel.groupName) · \(viewModel.selectedCount) Selected")
                        .textCase(nil)
                        .accessibilityIdentifier("group.manage.selectedCount")
                }
                Section {
                    ForEach(rows, id: \.feedID) { podcast in
                        ManagePodcastRow(
                            title: podcast.title,
                            author: podcast.author,
                            artworkURL: podcast.artworkURL,
                            isOn: viewModel.isSelected(podcast.podcastGUID),
                            onToggle: { viewModel.toggle(podcast.podcastGUID) }
                        )
                        .equatable()
                        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                    }
                } footer: {
                    Text("Podcasts can belong to more than one group.")
                        .accessibilityIdentifier("group.manage.footer")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Manage Podcasts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Color(uiColor: .label))
                        .accessibilityIdentifier("group.manage.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) {
                        viewModel.commit(to: groupLibrary)
                        dismiss()
                    }
                    .tint(AppTheme.primary)
                    .accessibilityIdentifier("group.manage.done")
                }
            }
            .accessibilityIdentifier("group.manage.list")
        }
        .accessibilityIdentifier("group.manage.sheet")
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
                .accessibilityIdentifier("group.manage.search")
            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("group.manage.search.clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

/// A followed podcast with a check circle (Sketch "Group Row/Selectable").
private struct ManagePodcastRow: View, Equatable {
    let title: String
    let author: String?
    let artworkURL: URL?
    let isOn: Bool
    let onToggle: () -> Void

    nonisolated static func == (lhs: ManagePodcastRow, rhs: ManagePodcastRow) -> Bool {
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
            .frame(minHeight: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, author].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(isOn ? "Selected" : "Not selected")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .accessibilityIdentifier("group.manage.podcast.\(title)")
        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
    }
}

#if DEBUG
#Preview("Manage podcasts") {
    GroupPreviewScreen { groupID in
        ManageGroupPodcastsView(groupID: groupID)
    }
}

#Preview("Manage podcasts · dark") {
    GroupPreviewScreen { groupID in
        ManageGroupPodcastsView(groupID: groupID)
    }
    .preferredColorScheme(.dark)
}
#endif
