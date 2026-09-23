import PodKnotCore
import SwiftUI
import UIKit

struct AddPodcastSheet: View {
    private enum Method {
        case name
        case rss
    }

    private enum Destination: Hashable {
        case preview(Podcast)
        case detail(FeedID)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let directoryClient: PodcastDirectoryClient
    private let rssClient: RSSClient

    @State private var method = Method.name
    @State private var path = NavigationPath()
    @State private var query = ""
    @State private var rssAddress = ""
    @State private var directoryOutcome: DirectorySearchOutcome?
    @State private var feedFailure: LoadingFailure?
    @State private var loading = false
    @State private var requestID = UUID()
    @State private var requestTask: Task<Void, Never>?
    @State private var selectedFeedURL: URL?
    @State private var loadingFeed = false

    init() {
#if DEBUG
        if let scenario = UITestFixtureCatalog.currentScenario {
            directoryClient = UITestFixtureCatalog.directoryClient(for: scenario)
            rssClient = UITestFixtureCatalog.rssClient(for: scenario)
        } else {
            directoryClient = PodcastDirectoryClient()
            rssClient = RSSClient()
        }
#else
        directoryClient = PodcastDirectoryClient()
        rssClient = RSSClient()
#endif
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("Add Podcast")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: dismiss.callAsFunction)
                    }
                }
                .navigationDestination(for: Destination.self) { destination in
                    switch destination {
                    case .preview(let podcast):
                        PodcastPreviewView(podcast: podcast) { feedID in
                            path.removeLast()
                            path.append(Destination.detail(feedID))
                        } onChooseAnother: {
                            path.removeLast()
                        }
                    case .detail(let feedID):
                        PodcastDetailView(feedID: feedID)
                    }
                }
        }
        .onDisappear {
            requestTask?.cancel()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch method {
        case .name:
            nameSearch
        case .rss:
            rssEntry
        }
    }

    private var nameSearch: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if loading {
                    loadingStatusCard
                } else if let directoryOutcome {
                    directoryContent(for: directoryOutcome)
                } else {
                    nameSearchIntroduction
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AddPodcastMethodSwitch(title: "Add by RSS Link") {
                changeMethod(to: .rss)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(uiColor: .systemGroupedBackground))
        }
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Podcast name"
        )
        .submitLabel(.search)
        .onSubmit(of: .search, searchByName)
    }

    private var nameSearchIntroduction: some View {
        AddPodcastCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("Find a podcast by name", systemImage: "magnifyingglass")
                    .font(.title3.weight(.semibold))
                Text("Search the podcast directory, then preview a show before following it.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var loadingStatusCard: some View {
        AddPodcastCard {
            HStack(alignment: .center, spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                VStack(alignment: .leading, spacing: 4) {
                    Text(loadingFeed ? "Loading Feed" : "Searching Podcasts")
                        .font(.headline)
                    Text(loadingFeed ? "Getting the podcast preview ready." : "Looking for matching podcasts.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func directoryContent(for outcome: DirectorySearchOutcome) -> some View {
        switch outcome {
        case .success(let podcasts):
            Text("Results (\(podcasts.count))")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            ForEach(podcasts, id: \.feedURL) { podcast in
                directoryResultRow(podcast)
            }

            if let feedFailure {
                feedFailureCard(feedFailure)
            }
        case .noResults:
            AddPodcastCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("No Podcasts Found", systemImage: "magnifyingglass")
                        .font(.title3.weight(.semibold))
                    Text("Try a different search.")
                        .foregroundStyle(.secondary)
                    Button("Change Search") {
                        query = ""
                        directoryOutcome = nil
                    }
                    .buttonStyle(.bordered)
                }
            }
        case .failure(let failure):
            AddPodcastCard {
                VStack(alignment: .leading, spacing: 12) {
                    Label("Couldn’t Search Podcasts", systemImage: "wifi.exclamationmark")
                        .font(.title3.weight(.semibold))
                    Text(directoryFailureDescription(for: failure))
                        .foregroundStyle(.secondary)
                    Button("Try Again", action: searchByName)
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func directoryResultRow(_ podcast: DirectoryPodcast) -> some View {
        Button {
            previewFeed(at: podcast.feedURL)
        } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 12) {
                            ArtworkView(
                                url: podcast.artworkURL,
                                size: 56,
                                accessibilityLabel: "Artwork for \(podcast.title)"
                            )
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        directoryResultDetails(podcast)
                    }
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        ArtworkView(
                            url: podcast.artworkURL,
                            size: 56,
                            accessibilityLabel: "Artwork for \(podcast.title)"
                        )
                        directoryResultDetails(podcast)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            .padding(.horizontal, 16)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(resultIdentifier(for: podcast))
        .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Previews this podcast before following.")
    }

    private func directoryResultDetails(_ podcast: DirectoryPodcast) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(podcast.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let author = podcast.author, !author.isEmpty {
                Text(author)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var rssEntry: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Text("Paste a podcast’s RSS feed link. Preview it before following it.")
                    .foregroundStyle(.secondary)

                AddPodcastCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("RSS FEED URL")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Button("Paste Link") {
                                if let address = UIPasteboard.general.string {
                                    rssAddress = address
                                }
                            }
                            .font(.subheadline.weight(.semibold))
                        }

                        TextField("https://example.com/feed.xml", text: $rssAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                Color(uiColor: .systemBackground),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .accessibilityIdentifier("rss.address")

                        rssHint

                        Button(action: previewRSSAddress) {
                            HStack(spacing: 8) {
                                if loading {
                                    ProgressView()
                                        .tint(Color(uiColor: .secondaryLabel))
                                }
                                Text("Preview Podcast")
                            }
                        }
                        .buttonStyle(AddPodcastPrimaryButtonStyle())
                        .disabled(previewButtonDisabled)
                        .accessibilityIdentifier("rss.preview")
                        .accessibilityLabel(loading ? "Loading podcast feed" : "Preview RSS podcast")

                        if canRetryFeed {
                            Button("Try Again", action: retryFeed)
                                .buttonStyle(.bordered)
                        }
                    }
                }

                AddPodcastCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("Where do I find the link?", systemImage: "questionmark.circle")
                            .font(.headline)
                        Text("Your podcast host lists the feed link in your show settings.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            AddPodcastMethodSwitch(title: "Search by Name") {
                changeMethod(to: .name)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(uiColor: .systemGroupedBackground))
        }
        .onChange(of: rssAddress) { _, address in
            guard FeedURLNormalizer.normalize(address) != nil else { return }
            if case .invalidInput? = feedFailure {
                feedFailure = nil
            }
        }
    }

    @ViewBuilder
    private var rssHint: some View {
        if loading {
            Label("Loading the podcast feed…", systemImage: "arrow.triangle.2.circlepath")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if let feedFailure {
            Label(feedFailureDescription(for: feedFailure), systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        } else {
            Text("Use the RSS feed link, not a website or an Apple Podcasts page.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var previewButtonDisabled: Bool {
        loading || rssAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || invalidRSSAddress
    }

    private var invalidRSSAddress: Bool {
        guard case .invalidInput? = feedFailure else { return false }
        return FeedURLNormalizer.normalize(rssAddress) == nil
    }

    private var canRetryFeed: Bool {
        guard let feedFailure = feedFailure, selectedFeedURL != nil else { return false }
        if case .invalidInput = feedFailure {
            return false
        }
        return true
    }

    private func changeMethod(to method: Method) {
        requestTask?.cancel()
        requestID = UUID()
        loading = false
        loadingFeed = false
        self.method = method
    }

    private func searchByName() {
        let submittedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !submittedQuery.isEmpty else {
            directoryOutcome = .failure(.invalidInput)
            return
        }
        requestTask?.cancel()
        let id = UUID()
        requestID = id
        loading = true
        directoryOutcome = nil
        feedFailure = nil
        loadingFeed = false
        let client = directoryClient

        requestTask = Task {
            do {
                let outcome = try await client.search(query: submittedQuery)
                guard requestID == id, !Task.isCancelled else { return }
                directoryOutcome = outcome
                loading = false
            } catch is CancellationError {
                return
            } catch {
                guard requestID == id, !Task.isCancelled else { return }
                directoryOutcome = .failure(.transport(.unknown))
                loading = false
            }
        }
    }

    private func previewRSSAddress() {
        guard let url = FeedURLNormalizer.normalize(rssAddress) else {
            feedFailure = .invalidInput
            return
        }
        previewFeed(at: url)
    }

    private func previewFeed(at url: URL) {
        requestTask?.cancel()
        let id = UUID()
        requestID = id
        loading = true
        feedFailure = nil
        loadingFeed = true
        selectedFeedURL = url
        let client = rssClient

        requestTask = Task {
            do {
                let outcome = try await client.preview(url: url)
                guard requestID == id, !Task.isCancelled else { return }
                loading = false
                switch outcome {
                case .success(let podcast):
                    path.append(Destination.preview(podcast))
                case .failure(let failure):
                    feedFailure = failure
                }
            } catch is CancellationError {
                return
            } catch {
                guard requestID == id, !Task.isCancelled else { return }
                loading = false
                feedFailure = .transport(.unknown)
            }
        }
    }

    private func retryFeed() {
        if let selectedFeedURL {
            previewFeed(at: selectedFeedURL)
        }
    }

    private func resultIdentifier(for podcast: DirectoryPodcast) -> String {
        let firstWord = podcast.title
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .first
            .map(String.init) ?? "podcast"
        return "directory.result.\(firstWord)"
    }

    private func directoryFailureDescription(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput:
            "Enter a podcast name to search."
        case .httpStatus(let status):
            "The directory returned HTTP \(status). Try again shortly."
        case .transport, .decoding:
            "Check your connection and try again."
        case .invalidFeed:
            "The directory returned an invalid response. Try again."
        }
    }

    private func feedFailureDescription(for failure: LoadingFailure) -> String {
        switch failure {
        case .invalidInput:
            "Enter a valid HTTP or HTTPS RSS address."
        case .invalidFeed, .decoding:
            "This address does not contain a usable podcast feed."
        case .httpStatus(let status):
            "The feed returned HTTP \(status). Check the address and try again."
        case .transport:
            "Check your connection and try again."
        }
    }

    private func feedFailureCard(_ failure: LoadingFailure) -> some View {
        AddPodcastCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Couldn’t Load Feed", systemImage: "exclamationmark.triangle")
                    .font(.title3.weight(.semibold))
                Text(feedFailureDescription(for: failure))
                    .foregroundStyle(.secondary)
                if canRetryFeed {
                    Button("Try Again", action: retryFeed)
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

private struct PodcastPreviewView: View {
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let podcast: Podcast
    let onFollow: (FeedID) -> Void
    let onChooseAnother: () -> Void

    @State private var followFailed = false
    @State private var isFollowing = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                AddPodcastCard {
                    previewHeader
                }

                AddPodcastCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("About")
                            .font(.headline)
                        if let description = podcast.description, !description.isEmpty {
                            Text(description)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        } else {
                            Text("No description available.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                AddPodcastCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Feed Source")
                            .font(.headline)
                        Text(podcast.effectiveURL.absoluteString)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }

                if alreadyFollowing {
                    AddPodcastCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("You’re already following this podcast.")
                                .font(.headline)
                            Button("Open Podcast", action: follow)
                                .buttonStyle(AddPodcastPrimaryButtonStyle())
                                .disabled(isFollowing)
                                .accessibilityIdentifier("podcast.follow")
                                .accessibilityLabel("Open \(podcast.title)")
                        }
                    }
                } else {
                    Button("Follow Podcast", action: follow)
                        .buttonStyle(AddPodcastPrimaryButtonStyle())
                        .disabled(isFollowing)
                        .accessibilityIdentifier("podcast.follow")
                        .accessibilityLabel("Follow \(podcast.title)")
                }

                AddPodcastMethodSwitch(title: "Choose Another Podcast", action: onChooseAnother)
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("podcast.preview")
        .navigationTitle("Podcast Preview")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t Follow Podcast", isPresented: $followFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again before leaving this preview.")
        }
    }

    @ViewBuilder
    private var previewHeader: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 16) {
                ArtworkView(
                    url: podcast.artworkURL,
                    size: 88,
                    accessibilityLabel: "Artwork for \(podcast.title)"
                )
                previewDetails
            }
        } else {
            HStack(alignment: .top, spacing: 16) {
                ArtworkView(
                    url: podcast.artworkURL,
                    size: 88,
                    accessibilityLabel: "Artwork for \(podcast.title)"
                )
                previewDetails
                Spacer(minLength: 0)
            }
        }
    }

    private var previewDetails: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(podcast.title)
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
            if let author = podcast.author, !author.isEmpty {
                Text(author)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("\(podcast.episodes.count) \(podcast.episodes.count == 1 ? "Episode" : "Episodes")")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var alreadyFollowing: Bool {
        let previewURLs = Set([podcast.requestedURL, podcast.effectiveURL])
        return libraryStore.snapshot.podcasts.contains {
            !previewURLs.isDisjoint(with: [$0.requestedURL, $0.effectiveURL])
        }
    }

    private func follow() {
        guard !isFollowing else { return }
        isFollowing = true
        Task { @MainActor in
            defer { isFollowing = false }
            do {
                let feedID: FeedID
                switch try await libraryStore.follow(podcast) {
                case .followed(let id), .alreadyFollowing(let id):
                    feedID = id
                }
                onFollow(feedID)
            } catch {
                followFailed = true
            }
        }
    }
}
