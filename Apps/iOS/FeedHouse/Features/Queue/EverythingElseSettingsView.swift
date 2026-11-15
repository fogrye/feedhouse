import FeedHouseCore
import SwiftUI

/// What Everything else plays by: the podcasts in no group of the play order, while Up Next plays everything else
/// (Up Next › the Then row's menu › Everything Else Settings). A change applies at once: what the rules no longer
/// admit leaves Up Next.
struct EverythingElseSettingsView: View {
    @Environment(GroupLibrary.self) private var groups
    @Environment(UpNextPlanner.self) private var planner
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let rules = groups.plan.everythingElseRules
        NavigationStack {
            Form {
                Section("Playback Rules") {
                    Picker("Episode order", selection: binding(rules, \.episodeOrder)) {
                        ForEach(GroupEpisodeOrder.allCases, id: \.self) { order in
                            Text(GroupFormat.label(order)).tag(order)
                        }
                    }
                    .tint(AppTheme.labelAccent)
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("everythingElse.episodeOrder")
                    Picker("Queue rotation", selection: binding(rules, \.rotation)) {
                        ForEach(GroupRotation.allCases, id: \.self) { rotation in
                            Text(GroupFormat.label(rotation)).tag(rotation)
                        }
                    }
                    .tint(AppTheme.labelAccent)
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("everythingElse.rotation")
                    Picker("Played episodes", selection: binding(rules, \.playedEpisodes)) {
                        ForEach(GroupPlayedEpisodes.allCases, id: \.self) { played in
                            Text(GroupFormat.label(played)).tag(played)
                        }
                    }
                    .tint(AppTheme.labelAccent)
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("everythingElse.played")
                }
                Section {
                    EpisodeFilterRows(filters: rules.filters, identifierPrefix: "everythingElse.filters") { edited in
                        var updated = rules
                        updated.filters = edited
                        planner.setEverythingElseRules(updated)
                    }
                } header: {
                    Text("Episode Filters")
                } footer: {
                    Text(
                        "For podcasts in no group of your play order, while Up Next plays everything else. "
                            + "Podcasts take turns in Library order."
                    )
                }
            }
            .navigationTitle("Everything Else")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("everythingElse.done")
                }
            }
        }
    }

    private func binding<Value: Hashable>(
        _ rules: GroupPlaybackRules, _ keyPath: WritableKeyPath<GroupPlaybackRules, Value>
    ) -> Binding<Value> {
        Binding(
            get: { rules[keyPath: keyPath] },
            set: { value in
                var updated = rules
                updated[keyPath: keyPath] = value
                planner.setEverythingElseRules(updated)
            }
        )
    }
}
