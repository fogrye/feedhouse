import SwiftUI

/// Settings' Downloads section: the settings people change most, so they aren't only reachable from Download
/// Settings. The downloaded episodes themselves live in Library.
struct DownloadsSettingsSection: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @AppStorage(DownloadPreferences.autoDownloadKey) private var autoDownload = false
    @AppStorage(DownloadPreferences.wifiOnlyKey) private var wifiOnly = true
    @AppStorage(DownloadPreferences.playedCleanupKey) private var playedCleanup = PlayedDownloadCleanup.afterOneDay
    @AppStorage(OvernightTranscription.enabledKey) private var overnightTranscription = false

    var body: some View {
        Section {
            Toggle("Auto-download new episodes", isOn: Binding(
                get: { autoDownload },
                set: { DownloadPreferences.setAutoDownload($0) }
            ))
            .accessibilityIdentifier("settings.downloads.autoDownload")

            Toggle("Wi-Fi only", isOn: $wifiOnly)
                .accessibilityIdentifier("settings.downloads.wifiOnly")

            Picker("Delete played downloads", selection: $playedCleanup) {
                ForEach(PlayedDownloadCleanup.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("settings.downloads.playedCleanup")

            Toggle("Transcribe downloads while charging", isOn: $overnightTranscription)
                .accessibilityIdentifier("settings.downloads.overnightTranscription")

            NavigationLink("Download Settings") {
                DownloadSettingsView(onPlaybackDockScroll: onPlaybackDockScroll)
            }
            .accessibilityIdentifier("settings.downloads.settings")
        } header: {
            Text("Downloads")
        } footer: {
            Text("Downloaded episodes without a publisher transcript are transcribed on this iPhone while it charges, usually overnight. The first run may download a speech model of up to about 650 MB.")
        }
    }

}
