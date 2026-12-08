import SwiftUI

/// Each podcast's own starting speed, and whether the app learns them (`PodcastSpeeds`).
struct PodcastSpeedsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var library
    @Environment(PodcastSpeeds.self) private var speeds
    @AppStorage(PlaybackPreferences.learnsPodcastRatesKey) private var learns = true
    @AppStorage(PlaybackPreferences.podcastRatesKey) private var ratesData = Data()

    var body: some View {
        // Entries of podcasts no longer followed stay stored but hidden, so they return on a re-follow.
        let rates = PlaybackPreferences.podcastRates(from: ratesData)
        let podcasts = library.podcasts
            .filter { rates[$0.podcastGUID] != nil }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        Form {
            Section {
                Toggle("Learn Podcast Speeds", isOn: $learns)
                    .accessibilityIdentifier("settings.podcastSpeeds.learn")
            } footer: {
                Text("When you change the speed to about the same value in three episodes of a podcast, its new episodes start at that speed.")
            }

            Section {
                if podcasts.isEmpty {
                    Text("No podcast has its own speed yet.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("settings.podcastSpeeds.empty")
                } else {
                    ForEach(podcasts, id: \.podcastGUID) { podcast in
                        PodcastSpeedPicker(
                            podcastGUID: podcast.podcastGUID,
                            title: podcast.title,
                            accessibilityIdentifier: "settings.podcastSpeed.\(podcast.title)"
                        )
                        .tint(AppTheme.labelAccent)
                        .swipeActions(edge: .trailing) {
                            Button("Use Default", role: .destructive) {
                                speeds.setRate(nil, forPodcast: podcast.podcastGUID)
                            }
                        }
                    }
                }
            } header: {
                Text("Podcasts")
            } footer: {
                Text("You can also choose a podcast's speed from its Following menu.")
            }
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .navigationTitle("Podcast Speeds")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.podcastSpeeds")
    }
}

#if DEBUG
#Preview("Podcast Speeds") {
    PreviewHost { _ in
        NavigationStack {
            PodcastSpeedsView()
        }
    }
}
#endif
