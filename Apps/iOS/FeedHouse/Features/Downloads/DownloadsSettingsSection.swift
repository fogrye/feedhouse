import SwiftUI

/// Settings' Downloads row: opens the one screen that holds every download setting.
struct DownloadsSettingsSection: View {
    @AppStorage(DownloadPreferences.autoDownloadKey) private var autoDownload = false

    var body: some View {
        Section {
            NavigationLink(value: SettingsRoute.downloadSettings) {
                VStack(alignment: .leading) {
                    Text("Downloads")
                    Text(autoDownload ? "Auto-download on" : "Auto-download off")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.downloads.settings")
        }
    }
}
