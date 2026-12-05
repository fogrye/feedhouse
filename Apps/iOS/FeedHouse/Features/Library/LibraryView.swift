import FeedHouseCore
import SwiftUI
import UIKit

struct LibraryView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    /// AppShell owns the view model: its toolbar (`LibraryToolbar`) lives on the shell so it morphs between tabs.
    init(
        viewModel: LibraryViewModel,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.viewModel = viewModel
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerProxy.self) private var player
    @Environment(StudioDirectory.self) private var studioDirectory
    @Environment(DiscoveryClients.self) private var discoveryClients
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(UpNextPlanner.self) private var planner
    @Environment(FeedRefreshService.self) private var feedRefresh

    @Environment(\.pushNavigationRoute) private var push

    @Bindable private var viewModel: LibraryViewModel

    var body: some View {
        let visiblePodcasts = viewModel.podcasts(in: libraryStore, groups: groupLibrary)
        Group {
            if libraryStore.libraryList.podcasts.isEmpty {
                ContentUnavailableView {
                    Label("No Podcasts", systemImage: "books.vertical")
                } description: {
                    Text("Add a podcast to start your library.")
                } actions: {
                    Button("Add Podcast") {
                        push(LibraryRoute.addPodcast)
                    }
                    .accessibilityIdentifier("library.addPodcast")
                }
            } else {
                podcastList(visiblePodcasts)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Library")
        .toolbarTitleDisplayMode(.large)
        .onChange(of: groupLibrary.groups.map(\.id), initial: true) { _, ids in
            viewModel.dropMissingGroupFilter(groupIDs: ids)
        }
        .alert("Couldn’t Unfollow Podcast", isPresented: $viewModel.unfollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
        .navigationDestination(for: FeedID.self) { feedID in
            PodcastDetailView(feedID: feedID, onPlaybackDockScroll: onPlaybackDockScroll)
        }
        .episodeRouteDestinations(onPlaybackDockScroll: onPlaybackDockScroll)
        .navigationDestination(for: LibraryRoute.self) { route in
            switch route {
            case .downloads:
                DownloadsView(onPlaybackDockScroll: onPlaybackDockScroll)
            case .studio(let name):
                StudioView(name: name, onPlaybackDockScroll: onPlaybackDockScroll)
            case .addPodcast:
                AddPodcastView(clients: discoveryClients, onPlaybackDockScroll: onPlaybackDockScroll)
            }
        }
    }

    /// Library's search, the first row under the title. A field rather than `.searchable`: the shared navigation
    /// stack swaps tab roots under one bar, and a root swapped in that way never gets its search drawer installed.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search Library", text: $viewModel.searchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("library.search")
            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Search")
                .accessibilityIdentifier("library.search.clear")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    private func podcastList(_ visiblePodcasts: [StoredPodcast]) -> some View {
        let showsGroups = !viewModel.isSearching
        return List {
            searchField
                .padding(.horizontal, 16)
                .padding(.bottom, 4)
                .plainListRow()
            if visiblePodcasts.isEmpty {
                // Kept inside the List so the search field stays the same view, and focused, as results come and go.
                emptyResult
                    .frame(maxWidth: .infinity, minHeight: 360)
                    .plainListRow()
            } else if showsGroups {
                shortcuts
                groupsSection
                sectionTitle("Podcasts")
                    .accessibilityIdentifier("library.podcasts.title")
            }
            ForEach(visiblePodcasts, id: \.feedID) { podcast in
                NavigationLink(value: podcast.feedID) {
                    PodcastRow(
                        title: podcast.title,
                        subtitle: podcast.author,
                        artworkURL: podcast.artworkURL,
                        newEpisodeCount: libraryStore.libraryList.recentUnplayedCountByFeed[podcast.feedID] ?? 0
                    )
                }
                .task(id: podcast.author) {
                    if let author = podcast.author {
                        studioDirectory.load(author: author)
                    }
                }
                .contextMenu {
                    PodcastActionMenu(
                        feedID: podcast.feedID,
                        player: player,
                        isUnfollowing: viewModel.pendingUnfollows.contains(podcast.feedID),
                        identifierPrefix: "library.podcast",
                        studioName: viewModel.studioName(
                            for: podcast, directory: studioDirectory, libraryStore: libraryStore
                        ),
                        openStudio: { if let author = podcast.author { push(LibraryRoute.studio(author)) } },
                        unfollow: { viewModel.unfollow(podcast, libraryStore: libraryStore) }
                    )
                }
                .overlay(alignment: .bottom) {
                    if podcast.feedID != visiblePodcasts.last?.feedID {
                        Divider()
                            .padding(.leading, 68)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 20))
                .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
                .accessibilityIdentifier("library.podcast.\(podcast.title)")
                .accessibilityValue(
                    libraryStore.libraryList.recentUnplayedCountByFeed[podcast.feedID]
                        .map { PodcastRow.badgeLabel(for: $0) } ?? ""
                )
            }
        }
        .listStyle(.plain)
        .listSectionSeparator(.hidden, edges: .top)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, 0)
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .refreshable { _ = await feedRefresh.refreshAllFeeds() }
    }

    @ViewBuilder
    private var emptyResult: some View {
        if viewModel.isSearching {
            ContentUnavailableView.search(text: viewModel.searchText)
        } else {
            ContentUnavailableView {
                switch viewModel.filter {
                case .downloaded:
                    Label("No Downloaded Podcasts", systemImage: "arrow.down.circle")
                case .unplayed:
                    Label("Nothing Unplayed", systemImage: "checkmark.circle")
                case .group:
                    Label("No Podcasts in This Group", systemImage: "rectangle.stack")
                case .all:
                    Label("No Podcasts", systemImage: "books.vertical")
                }
            } description: {
                switch viewModel.filter {
                case .downloaded:
                    Text("Podcasts with a downloaded episode appear here.")
                case .unplayed:
                    Text("Podcasts with new episodes appear here.")
                case .group:
                    Text(
                        viewModel.filteredGroupName(in: groupLibrary).map {
                            "You don’t follow any podcasts in \($0) yet."
                        } ?? "This group has no followed podcasts."
                    )
                case .all:
                    EmptyView()
                }
            } actions: {
                Button("Show All Podcasts") {
                    viewModel.filter = .all
                }
                .accessibilityIdentifier("library.filter.clear")
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(Color(uiColor: .label))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)
            .accessibilityAddTraits(.isHeader)
            .plainListRow()
    }

    /// "Groups" title with See All, then the shelf: group cards and the first suggestion, or the New Group card.
    @ViewBuilder
    private var groupsSection: some View {
        let shelf = GroupShelfItem.items(groups: groupLibrary.groups, podcasts: libraryStore.podcasts)
        let suggestion = GroupSuggestionItem.items(
            podcasts: libraryStore.podcasts,
            groups: groupLibrary.groups,
            dismissedCategories: groupLibrary.dismissedSuggestionCategories
        ).first
        let playable = viewModel.groupsWithLineup(shelf, planner: planner)
        HStack {
            Text("Groups")
                .font(.headline)
                .foregroundStyle(Color(uiColor: .label))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if !shelf.isEmpty {
                Button("See All") {
                    push(GroupsListRoute())
                }
                .font(.body)
                .foregroundStyle(AppTheme.labelAccent)
                .accessibilityIdentifier("library.groups.seeAll")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .plainListRow()
        ScrollView(.horizontal) {
            LazyHStack(spacing: 12) {
                ForEach(shelf) { item in
                    GroupCard(
                        title: item.name,
                        subtitle: item.subtitle,
                        artworkURLs: item.artworkURLs,
                        showsPlayButton: playable.contains(item.id),
                        accessibilityIdentifier: "library.group.\(item.name)",
                        actionAccessibilityIdentifier: "library.group.\(item.name).play",
                        onSelect: { push(GroupRoute(id: item.id)) },
                        onAction: { planner.playNow(item.id) }
                    )
                    .equatable()
                }
                if let suggestion {
                    suggestionCard(suggestion)
                }
                if shelf.isEmpty {
                    GroupCard(
                        title: "New Group",
                        subtitle: "Play podcasts together",
                        artworkURLs: [],
                        style: .new,
                        accessibilityIdentifier: "library.groups.new",
                        onSelect: { push(NewGroupRoute()) }
                    )
                    .equatable()
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("library.groups")
        .plainListRow()
    }

    /// The dashed suggestion card is the label of a pull-down menu: the card and its "+" both open it.
    private func suggestionCard(_ suggestion: GroupSuggestionItem) -> some View {
        Menu {
            Section("Based on the \(suggestion.category) category") {
                Button {
                    push(suggestion.route)
                } label: {
                    Label("Create Group", systemImage: "plus")
                }
                .accessibilityIdentifier("library.groups.suggestion.create")
                Button {
                    groupLibrary.dismissSuggestion(category: suggestion.category)
                } label: {
                    Label("Not Interested", systemImage: "minus.circle")
                }
                .accessibilityIdentifier("library.groups.suggestion.dismiss")
            }
        } label: {
            GroupCard(
                title: suggestion.category,
                subtitle: suggestion.suggestedSubtitle,
                artworkURLs: suggestion.artworkURLs,
                style: .suggested,
                accessibilityIdentifier: "library.groups.suggestion",
                onSelect: {}
            )
            .equatable()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(suggestion.category), \(suggestion.suggestedSubtitle)")
        .accessibilityIdentifier("library.groups.suggestion")
    }

    private var shortcuts: some View {
        HStack(spacing: 8) {
            shortcutPill("Downloads", systemImage: "arrow.down.circle", destination: LibraryRoute.downloads)
                .accessibilityIdentifier("library.downloads")
            shortcutPill("History", systemImage: "arrow.counterclockwise", destination: HistoryRoute())
                .accessibilityIdentifier("library.history")
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .listRowInsets(.init(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    private func shortcutPill(_ title: String, systemImage: String, destination: any Hashable) -> some View {
        Button {
            push(destination)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: 20))
                    .foregroundStyle(.tint)
                    .frame(width: 22, height: 22)
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(uiColor: .label))
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .frame(height: 44)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// Library's root toolbar: Filter and Add. AppShell hosts it so the glass morphs between tabs.
struct LibraryToolbar: ToolbarContent {
    let viewModel: LibraryViewModel

    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(\.pushNavigationRoute) private var push

    var body: some ToolbarContent {
        if !libraryStore.libraryList.podcasts.isEmpty {
            ToolbarItemGroup(placement: .topBarTrailing) {
                filterMenu
                addMenu
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            filterChoice("All", filter: .all, identifier: "library.filter.all")
            filterChoice("Downloaded", filter: .downloaded, identifier: "library.filter.downloaded")
            filterChoice("Unplayed", filter: .unplayed, identifier: "library.filter.unplayed")
            if !groupLibrary.groups.isEmpty {
                Section("Groups") {
                    ForEach(groupLibrary.groups) { group in
                        Button {
                            viewModel.toggleGroupFilter(group.id)
                        } label: {
                            if viewModel.filter == .group(group.id) {
                                Label(group.name, systemImage: "checkmark")
                            } else {
                                Text(group.name)
                            }
                        }
                        .accessibilityIdentifier("library.filter.group.\(group.name)")
                    }
                }
            }
        } label: {
            Image(
                systemName: viewModel.isFiltering
                    ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
            )
            .foregroundStyle(viewModel.isFiltering ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .accessibilityLabel("Filter")
        .accessibilityValue(viewModel.isFiltering ? "On" : "Off")
        .accessibilityIdentifier("library.filter")
    }

    private func filterChoice(_ title: String, filter: LibraryViewModel.Filter, identifier: String) -> some View {
        Button {
            viewModel.filter = filter
        } label: {
            if viewModel.filter == filter {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityIdentifier(identifier)
    }

    private var addMenu: some View {
        Menu {
            Button {
                push(LibraryRoute.addPodcast)
            } label: {
                Label("Add Podcast", systemImage: "magnifyingglass")
            }
            .accessibilityIdentifier("library.addPodcast")
            Button {
                push(NewGroupRoute())
            } label: {
                Label("New Group", systemImage: "plus")
            }
            .accessibilityIdentifier("library.addGroup")
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Add")
        .accessibilityIdentifier("library.add")
    }
}

/// Library's screens, pushed through the tab's path so reselecting Library pops them.
private enum LibraryRoute: Hashable {
    case downloads
    case studio(String)
    case addPodcast
}

#if DEBUG
#Preview("Library") {
    @Previewable @State var viewModel = LibraryViewModel()
    PreviewHost { _ in
        NavigationStack {
            LibraryView(viewModel: viewModel)
                .toolbar { LibraryToolbar(viewModel: viewModel) }
        }
    }
}

#Preview("Library - Empty") {
    @Previewable @State var viewModel = LibraryViewModel()
    PreviewHost(.empty) { _ in
        NavigationStack {
            LibraryView(viewModel: viewModel)
                .toolbar { LibraryToolbar(viewModel: viewModel) }
        }
    }
}
#endif
