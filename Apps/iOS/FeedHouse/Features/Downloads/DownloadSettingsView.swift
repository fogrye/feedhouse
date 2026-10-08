import SwiftUI

struct DownloadSettingsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @AppStorage(DownloadPreferences.chargingOnlyKey) private var chargingOnly = false
    @AppStorage(DownloadPreferences.expiryKey) private var expiry = DownloadExpiry.thirtyDays

    var body: some View {
        Form {
            // Auto-download, Wi-Fi only and played cleanup live in Settings' Downloads section.
            Section {
                Toggle("Only while charging", isOn: $chargingOnly)
                    .accessibilityIdentifier("downloadSettings.chargingOnly")
                Picker("Remove downloads after", selection: $expiry) {
                    ForEach(DownloadExpiry.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("downloadSettings.expiry")
            } header: {
                Text("Automatic Downloads")
            } footer: {
                Text("Downloads stay available offline. Removing a download doesn’t mark the episode as played.")
            }
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .navigationTitle("Download Settings")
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
