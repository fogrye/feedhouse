import SwiftUI

/// The group's own download settings (Group Settings › Downloads). Until the first change the screen shows the
/// listener's default download settings; changing anything saves an override that starts from them.
struct GroupDownloadsView: View {
    let groupID: UUID

    @Environment(GroupLibrary.self) private var groupLibrary

    var body: some View {
        let settings = groupLibrary.group(id: groupID)?.downloads ?? Self.defaultSettings()
        Form {
            Section {
                Toggle(
                    "Auto-download new episodes",
                    isOn: Binding(
                        get: { settings.autoDownload },
                        set: { value in
                            change { draft in
                                // Turning it on starts from now, so the back catalogue isn't downloaded.
                                if value && !draft.autoDownload { draft.enabledAt = Date() }
                                draft.autoDownload = value
                            }
                        }
                    )
                )
                .accessibilityIdentifier("group.downloads.auto")
                Picker(
                    "Keep",
                    selection: Binding(
                        get: { settings.keepLatest },
                        set: { value in change { $0.keepLatest = value } }
                    )
                ) {
                    ForEach(keepOptions(including: settings.keepLatest), id: \.self) { count in
                        Text(GroupSettingsFormat.keepLatest(count)).tag(count)
                    }
                }
                .tint(AppTheme.labelAccent)
                .pickerStyle(.menu)
                .accessibilityIdentifier("group.downloads.keep")
                Toggle(
                    "Wi-Fi only",
                    isOn: Binding(
                        get: { settings.wifiOnly },
                        set: { value in change { $0.wifiOnly = value } }
                    )
                )
                .accessibilityIdentifier("group.downloads.wifiOnly")
            } footer: {
                Text(
                    "These settings replace your default download settings for podcasts in this group. "
                        + "Played downloads beyond the ones it keeps are removed after the time set in Settings."
                )
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The listener's current download settings, as the group's override would start.
    private static func defaultSettings() -> GroupDownloadSettings {
        let defaults = DownloadPreferences(defaults: .standard)
        return GroupDownloadSettings(
            autoDownload: defaults.autoDownload, keepLatest: 3, wifiOnly: defaults.wifiOnly, enabledAt: Date()
        )
    }

    private func change(_ edit: @escaping (inout GroupDownloadSettings) -> Void) {
        groupLibrary.update(groupID) { group in
            var settings = group.downloads ?? Self.defaultSettings()
            edit(&settings)
            group.downloads = settings
        }
    }

    private func keepOptions(including current: Int) -> [Int] {
        GroupSettingsFormat.keepLatestOptions.contains(current)
            ? GroupSettingsFormat.keepLatestOptions
            : (GroupSettingsFormat.keepLatestOptions + [current]).sorted()
    }
}

#if DEBUG
#Preview("Group downloads") {
    GroupPreviewScreen { groupID in
        GroupDownloadsView(groupID: groupID)
    }
}
#endif
