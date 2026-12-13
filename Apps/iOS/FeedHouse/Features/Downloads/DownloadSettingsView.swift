import SwiftUI

struct DownloadSettingsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @AppStorage(DownloadPreferences.autoDownloadKey) private var autoDownload = false
    @AppStorage(DownloadPreferences.upNextKey) private var downloadsUpNext = false
    @AppStorage(DownloadPreferences.wifiOnlyKey) private var wifiOnly = true
    @AppStorage(DownloadPreferences.chargingOnlyKey) private var chargingOnly = false
    @AppStorage(DownloadPreferences.playedCleanupKey) private var playedCleanup = PlayedDownloadCleanup.afterOneDay
    @AppStorage(DownloadPreferences.expiryKey) private var expiry = DownloadExpiry.thirtyDays
    @AppStorage(OvernightTranscription.enabledKey) private var overnightTranscription = false

    var body: some View {
        Form {
            Section {
                Toggle("Auto-download new episodes", isOn: Binding(
                    get: { autoDownload },
                    set: { DownloadPreferences.setAutoDownload($0) }
                ))
                .accessibilityIdentifier("settings.downloads.autoDownload")
                Toggle("Download Up Next", isOn: $downloadsUpNext)
                    .accessibilityIdentifier("settings.downloads.upNext")
                Toggle("Wi-Fi only", isOn: $wifiOnly)
                    .accessibilityIdentifier("settings.downloads.wifiOnly")
                Toggle("Only while charging", isOn: $chargingOnly)
                    .accessibilityIdentifier("downloadSettings.chargingOnly")
            } header: {
                Text("Automatic downloads")
            } footer: {
                Text("New episodes of the podcasts you follow download as they come out. You can turn this on or off for one podcast from its Following menu, and a group can have its own download settings. Download Up Next keeps the next 5 episodes in Up Next on this iPhone. Downloads you start yourself don’t wait for Wi-Fi or charging.")
            }

            Section {
                Picker("Delete played downloads", selection: $playedCleanup) {
                    ForEach(PlayedDownloadCleanup.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("settings.downloads.playedCleanup")
                Picker("Remove automatic downloads after", selection: $expiry) {
                    ForEach(DownloadExpiry.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("downloadSettings.expiry")
            } header: {
                Text("Clean-up")
            } footer: {
                Text("The episode that is playing and the ones in Up Next are never removed. Downloads you start yourself stay until you play or remove them. Removing a download doesn’t mark the episode as played.")
            }

            Section {
                Toggle("Transcribe downloads while charging", isOn: $overnightTranscription)
                    .accessibilityIdentifier("settings.downloads.overnightTranscription")
            } footer: {
                Text("Downloaded episodes without a publisher transcript are transcribed on this iPhone while it charges, usually overnight. The first run may download a speech model of up to about 650 MB.")
            }
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview("Download Settings") {
    PreviewHost { _ in
        NavigationStack {
            DownloadSettingsView()
        }
    }
}
#endif
