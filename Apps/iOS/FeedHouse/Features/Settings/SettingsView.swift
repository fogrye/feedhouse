import UIKit
import SwiftUI

struct SettingsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var library

    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue
    @AppStorage(PlaybackPreferences.defaultRateKey) private var defaultRate = 1.0
    @AppStorage(PlaybackPreferences.keepInterruptedEpisodeKey) private var keepsInterruptedEpisode = false
    @AppStorage(PlaybackPreferences.headphoneControlsKey) private var headphoneControls = HeadphoneControls.skip
    @State private var viewModel = SettingsViewModel()

    var body: some View {
        Form {
            Section {
                Picker("Default Playback Speed", selection: $defaultRate) {
                    ForEach(defaultRateOptions, id: \.self) { rate in
                        Text(PlaybackSpeedRates.text(rate)).tag(rate)
                    }
                }
                .tint(AppTheme.labelAccent)
                .accessibilityIdentifier("settings.rate")

                Toggle("Queue Interrupted Episode", isOn: $keepsInterruptedEpisode)
                    .accessibilityIdentifier("settings.keepInterruptedEpisode")
                Picker("Headphone Controls", selection: $headphoneControls) {
                    ForEach(HeadphoneControls.allCases) { controls in
                        Text(controls.label).tag(controls)
                    }
                }
                .tint(AppTheme.labelAccent)
                .accessibilityIdentifier("settings.headphoneControls")
            } header: {
                Text("Playback")
            } footer: {
                Text((keepsInterruptedEpisode
                    ? "Playing an episode from outside Up Next puts the current one back in Up Next. "
                    : "Playing an episode from outside Up Next replaces the current one. ")
                    + "Each podcast can override this from its Following menu.\n\n"
                    + (headphoneControls == .skip
                        ? "A headset's or AirPods' next and previous skip forward 30 seconds and back 15."
                        : "A headset's or AirPods' next plays the next episode in Up Next; previous skips back 15 seconds."))
            }

            Section {
                NavigationLink(value: SettingsRoute.statistics) {
                    Text("Listening Statistics")
                }
                .accessibilityIdentifier("settings.statistics")
            }

            Section("Appearance") {
                Picker("Time Format", selection: $durationDisplayStyleRawValue) {
                    ForEach(DurationDisplayStyle.allCases) { style in
                        Text(style.label).tag(style.rawValue)
                    }
                }
                .tint(AppTheme.labelAccent)
                .accessibilityIdentifier("settings.durationFormat")
            }

            Section("SYNC & STORAGE") {
                NavigationLink(value: SettingsRoute.libraryStorage) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("On this iPhone")
                            Text(backup.isEnabled ? "iCloud Backup on" : "Primary")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .accessibilityIdentifier("settings.sync.local")

                NavigationLink(value: SettingsRoute.gPodder) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("gPodder Sync Server")
                            Text(viewModel.gPodderServerStatus(for: gPodderSync))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .accessibilityIdentifier("settings.sync.gpodder")
            }

            Section("Subscriptions") {
                ShareLink(item: SubscriptionExport(library: library), preview: SharePreview("FeedHouse Subscriptions")) {
                    Label("Export Subscriptions (OPML)", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("settings.subscriptions.export")
            }

            DownloadsSettingsSection()

            Section("Chapters") {
                CloudModelSettingsRow()
            }

            Section("About") {
                LabeledContent("FeedHouse", value: "Podcast player")
                LabeledContent("Version", value: Self.appVersion)
                    .accessibilityIdentifier("settings.about.version")
            }
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .accessibilityIdentifier("settings.root")
        .navigationDestination(for: SettingsRoute.self) { route in
            switch route {
            case .libraryStorage: LibraryStorageView()
            case .gPodder: GPodderSettingsView()
            case .downloadSettings: DownloadSettingsView(onPlaybackDockScroll: onPlaybackDockScroll)
            case .diagnostics: DiagnosticsView()
            case .statistics: ListeningStatisticsView(onPlaybackDockScroll: onPlaybackDockScroll)
            case .cloudModel: CloudModelSettingsView()
            }
        }
        .navigationTitle("Settings")
    }

    /// Marketing version and build number, as TestFlight shows them: "1.0 (35)".
    private static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    @Environment(GPodderSyncService.self) private var gPodderSync
    @Environment(ICloudBackupService.self) private var backup


    /// New episodes start at this speed; the player's speed only lasts for the episode it was set on.
    private var defaultRateOptions: [Double] {
        PlaybackSpeedRates.presets.contains(defaultRate)
            ? PlaybackSpeedRates.presets
            : (PlaybackSpeedRates.presets + [defaultRate]).sorted()
    }
}


/// Settings' screens, pushed by value so reselecting the Settings tab pops them.
enum SettingsRoute: Hashable {
    case libraryStorage
    case gPodder
    case downloadSettings
    case diagnostics
    case cloudModel
    case statistics
}

#if DEBUG
#Preview("Settings") {
    PreviewHost { _ in
        NavigationStack {
            SettingsView()
        }
    }
}
#endif
