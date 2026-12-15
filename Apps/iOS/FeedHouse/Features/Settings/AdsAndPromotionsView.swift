import FeedHouseCore
import SwiftUI

extension SectionAction {
    var label: String {
        switch self {
        case .play: "Play"
        case .speedUp: "Speed Up"
        case .skip: "Skip"
        }
    }
}

/// What playback does with the parts of an episode that aren't its content: the ads a podcast host inserts and the
/// promotions found in the audio. The player reads the stored choices (`SectionPlaybackSettings`) as they change.
struct AdsAndPromotionsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @AppStorage(SectionPlaybackSettings.insertedAdsKey) private var insertedAds = SectionAction.skip
    @AppStorage(SectionPlaybackSettings.promotionsKey) private var promotions = SectionAction.speedUp
    @AppStorage(SectionPlaybackSettings.speedUpRateKey) private var speedUpRate = 2.0

    private static let rates = [1.5, 2, 3]

    var body: some View {
        Form {
            Section {
                actionPicker("Inserted ads", selection: $insertedAds)
                    .accessibilityIdentifier("settings.sections.insertedAds")
            } footer: {
                Text("Ads a podcast host adds to each download, such as Megaphone's.")
            }

            Section {
                actionPicker("Promotions", selection: $promotions)
                    .accessibilityIdentifier("settings.sections.promotions")
            } footer: {
                Text("Sponsor reads and the show promoting itself, found by your FeedHouse server.")
            }

            Section {
                Picker("Speed-up rate", selection: $speedUpRate) {
                    ForEach(rateOptions, id: \.self) { rate in
                        Text(PlaybackSpeedRates.text(rate)).tag(rate)
                    }
                }
                .tint(AppTheme.labelAccent)
                .accessibilityIdentifier("settings.sections.speedUpRate")
            } footer: {
                Text("Speed Up plays a section at this speed, or at your own speed if that is faster, and goes back when the section ends.")
            }

            PodcastSectionOverridesSection()
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .navigationTitle("Ads and Promotions")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.sections.screen")
    }

    private func actionPicker(_ title: String, selection: Binding<SectionAction>) -> some View {
        Picker(title, selection: selection) {
            ForEach(SectionAction.allCases, id: \.self) { action in
                Text(action.label).tag(action)
            }
        }
        .tint(AppTheme.labelAccent)
    }

    /// A rate synced from another device that isn't one of the choices stays selectable.
    private var rateOptions: [Double] {
        Self.rates.contains(speedUpRate) ? Self.rates : (Self.rates + [speedUpRate]).sorted()
    }
}

/// Settings' row for the screen above, with the two actions in a line. The only reader of the stored choices on
/// the Settings list.
struct AdsAndPromotionsRow: View {
    @AppStorage(SectionPlaybackSettings.insertedAdsKey) private var insertedAds = SectionAction.skip
    @AppStorage(SectionPlaybackSettings.promotionsKey) private var promotions = SectionAction.speedUp

    var body: some View {
        NavigationLink(value: SettingsRoute.sections) {
            VStack(alignment: .leading) {
                Text("Ads and Promotions")
                Text("Ads: \(insertedAds.label) · Promotions: \(promotions.label)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("settings.sections")
    }
}

#if DEBUG
#Preview("Ads and Promotions") {
    PreviewHost { _ in
        NavigationStack {
            AdsAndPromotionsView()
        }
    }
}
#endif
