import FeedHouseCore
import SwiftUI

extension PodcastSectionOverride {
    /// Changes one podcast's choices, dropping the entry once it matches the global settings again. Writes only on change.
    static func update(
        podcastGUID: String, in defaults: UserDefaults = .standard,
        _ change: (inout PodcastSectionOverride) -> Void
    ) {
        let stored = overrides(in: defaults)
        var entry = stored[podcastGUID] ?? PodcastSectionOverride()
        change(&entry)
        var updated = stored
        updated[podcastGUID] = entry.isEmpty ? nil : entry
        if updated != stored { setOverrides(updated, in: defaults) }
    }
}

/// The two pickers for one podcast: each starts with "Default (current global action)", then the three actions.
/// Meant for a menu or a form row.
struct PodcastSectionPickers: View {
    @AppStorage(PodcastSectionOverride.storageKey) private var overridesData = Data()
    @AppStorage(SectionPlaybackSettings.insertedAdsKey) private var globalInsertedAds = SectionAction.skip
    @AppStorage(SectionPlaybackSettings.promotionsKey) private var globalPromotions = SectionAction.speedUp

    let podcastGUID: String
    let identifierPrefix: String

    var body: some View {
        let override = PodcastSectionOverride.decode(overridesData)[podcastGUID]
        picker("Inserted Ads", selection: Binding(
            get: { override?.insertedAds },
            set: { value in PodcastSectionOverride.update(podcastGUID: podcastGUID) { $0.insertedAds = value } }
        ), global: globalInsertedAds)
            .accessibilityIdentifier("\(identifierPrefix).insertedAds")
        picker("Promotions", selection: Binding(
            get: { override?.promotions },
            set: { value in PodcastSectionOverride.update(podcastGUID: podcastGUID) { $0.promotions = value } }
        ), global: globalPromotions)
            .accessibilityIdentifier("\(identifierPrefix).promotions")
    }

    private func picker(_ title: String, selection: Binding<SectionAction?>, global: SectionAction) -> some View {
        Picker(title, selection: selection) {
            Text("Default (\(global.label))").tag(SectionAction?.none)
            ForEach(SectionAction.allCases, id: \.self) { action in
                Text(action.label).tag(SectionAction?.some(action))
            }
        }
        .pickerStyle(.menu)
    }
}

/// The Following menu's "Ads and Promotions" submenu.
struct PodcastSectionMenu: View {
    let podcastGUID: String

    var body: some View {
        Menu("Ads and Promotions") {
            PodcastSectionPickers(podcastGUID: podcastGUID, identifierPrefix: "podcast.sections")
        }
        .accessibilityIdentifier("podcast.sections")
    }
}

/// Settings › Ads and Promotions › Podcasts: the podcasts with a choice of their own.
struct PodcastSectionOverridesSection: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(PodcastSectionOverride.storageKey) private var overridesData = Data()

    var body: some View {
        // Entries of podcasts no longer followed stay stored but hidden, so they return on a re-follow.
        let overrides = PodcastSectionOverride.decode(overridesData)
        let podcasts = library.podcasts
            .filter { overrides[$0.podcastGUID] != nil }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        Section {
            if podcasts.isEmpty {
                Text("No podcast has its own choices yet.")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings.sections.podcasts.empty")
            } else {
                ForEach(podcasts, id: \.podcastGUID) { podcast in
                    let entry = overrides[podcast.podcastGUID]
                    Menu {
                        PodcastSectionPickers(
                            podcastGUID: podcast.podcastGUID, identifierPrefix: "settings.sections.podcast"
                        )
                    } label: {
                        VStack(alignment: .leading) {
                            Text(podcast.title).foregroundStyle(.primary)
                            Text("Ads: \(entry?.insertedAds?.label ?? "Default") · Promotions: \(entry?.promotions?.label ?? "Default")")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .tint(AppTheme.labelAccent)
                    .accessibilityIdentifier("settings.sections.podcast.\(podcast.title)")
                    .swipeActions(edge: .trailing) {
                        Button("Use Default", role: .destructive) {
                            PodcastSectionOverride.update(podcastGUID: podcast.podcastGUID) { $0 = PodcastSectionOverride() }
                        }
                    }
                }
            }
        } header: {
            Text("Podcasts")
        } footer: {
            Text("You can also choose these from a podcast's Following menu.")
        }
    }
}
