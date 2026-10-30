import FeedHouseCore
import SwiftUI

/// Which episodes may play from the group (Group Settings › Episode filters).
struct EpisodeFiltersView: View {
    let groupID: UUID

    @Environment(GroupLibrary.self) private var groupLibrary

    var body: some View {
        let filters = groupLibrary.group(id: groupID)?.rules.filters ?? .none
        Form {
            Section {
                Picker(
                    "Maximum length",
                    selection: Binding(
                        get: { filters.maximumLength },
                        set: { value in groupLibrary.update(groupID) { $0.rules.filters.maximumLength = value } }
                    )
                ) {
                    ForEach(lengthOptions(including: filters.maximumLength), id: \.self) { length in
                        Text(GroupSettingsFormat.maximumLength(length)).tag(length)
                    }
                }
                .tint(AppTheme.labelAccent)
                .pickerStyle(.menu)
                .accessibilityIdentifier("group.filters.maximumLength")
                Picker(
                    "Published within",
                    selection: Binding(
                        get: { filters.publishedWithin },
                        set: { value in groupLibrary.update(groupID) { $0.rules.filters.publishedWithin = value } }
                    )
                ) {
                    ForEach(GroupPublishedWithin.allCases, id: \.self) { within in
                        Text(GroupSettingsFormat.publishedWithin(within)).tag(within)
                    }
                }
                .tint(AppTheme.labelAccent)
                .pickerStyle(.menu)
                .accessibilityIdentifier("group.filters.publishedWithin")
                Toggle(
                    "Skip trailers & bonus episodes",
                    isOn: Binding(
                        get: { filters.skipsTrailersAndBonus },
                        set: { value in
                            groupLibrary.update(groupID) { $0.rules.filters.skipsTrailersAndBonus = value }
                        }
                    )
                )
                .accessibilityIdentifier("group.filters.skipTrailers")
            } footer: {
                Text("Only episodes that match play from this group. Episodes you add to Up Next yourself always play.")
            }
        }
        .navigationTitle("Episode Filters")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Any length and the standard limits; a limit set some other way (synced from another build) stays listed.
    private func lengthOptions(including current: TimeInterval?) -> [TimeInterval?] {
        var options: [TimeInterval?] = [nil] + GroupSettingsFormat.maximumLengthOptions.map { Optional($0) }
        if let current, !GroupSettingsFormat.maximumLengthOptions.contains(current) {
            options.append(current)
            options.sort { ($0 ?? 0) < ($1 ?? 0) }
        }
        return options
    }
}

#if DEBUG
#Preview("Episode filters") {
    GroupPreviewScreen { groupID in
        EpisodeFiltersView(groupID: groupID)
    }
}
#endif
