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
                EpisodeFilterRows(filters: filters, identifierPrefix: "group.filters") { edited in
                    groupLibrary.update(groupID) { $0.rules.filters = edited }
                }
            } footer: {
                Text("Only episodes that match play from this group. Episodes you add to Up Next yourself always play.")
            }
        }
        .navigationTitle("Episode Filters")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The filter rows a group and Everything else share: maximum length, published within, and trailers & bonus
/// episodes. Accessibility identifiers are `<identifierPrefix>.maximumLength` and so on.
struct EpisodeFilterRows: View {
    let filters: GroupEpisodeFilters
    let identifierPrefix: String
    let onChange: (GroupEpisodeFilters) -> Void

    var body: some View {
        Picker(
            "Per podcast",
            selection: Binding(
                get: { filters.perPodcastLimit },
                set: { value in
                    var edited = filters
                    edited.perPodcastLimit = value
                    onChange(edited)
                }
            )
        ) {
            ForEach([nil] + GroupEpisodeFilters.perPodcastLimitOptions.map { Optional($0) }, id: \.self) { limit in
                Text(GroupSettingsFormat.perPodcast(limit)).tag(limit)
            }
        }
        .tint(AppTheme.labelAccent)
        .pickerStyle(.menu)
        .accessibilityIdentifier("\(identifierPrefix).perPodcast")
        Picker(
            "Maximum length",
            selection: Binding(
                get: { filters.maximumLength },
                set: { value in
                    var edited = filters
                    edited.maximumLength = value
                    onChange(edited)
                }
            )
        ) {
            ForEach(lengthOptions(including: filters.maximumLength), id: \.self) { length in
                Text(GroupSettingsFormat.maximumLength(length)).tag(length)
            }
        }
        .tint(AppTheme.labelAccent)
        .pickerStyle(.menu)
        .accessibilityIdentifier("\(identifierPrefix).maximumLength")
        Picker(
            "Published within",
            selection: Binding(
                get: { filters.publishedWithin },
                set: { value in
                    var edited = filters
                    edited.publishedWithin = value
                    onChange(edited)
                }
            )
        ) {
            ForEach(GroupPublishedWithin.allCases, id: \.self) { within in
                Text(GroupSettingsFormat.publishedWithin(within)).tag(within)
            }
        }
        .tint(AppTheme.labelAccent)
        .pickerStyle(.menu)
        .accessibilityIdentifier("\(identifierPrefix).publishedWithin")
        Toggle(
            "Skip trailers & bonus episodes",
            isOn: Binding(
                get: { filters.skipsTrailersAndBonus },
                set: { value in
                    var edited = filters
                    edited.skipsTrailersAndBonus = value
                    onChange(edited)
                }
            )
        )
        .accessibilityIdentifier("\(identifierPrefix).skipTrailers")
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
