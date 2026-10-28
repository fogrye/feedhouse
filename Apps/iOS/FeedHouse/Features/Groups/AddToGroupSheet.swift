import SwiftUI

/// Picks the groups a followed podcast belongs to. Done saves the selection; Cancel discards it.
struct AddToGroupSheet: View {
    let podcastGUID: String
    let podcastTitle: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.pushNavigationRoute) private var push
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @State private var selection: Set<UUID>?

    private var currentSelection: Set<UUID> {
        selection ?? Set(groupLibrary.groups(containing: podcastGUID).map(\.id))
    }

    var body: some View {
        let selected = currentSelection
        let artwork = Dictionary(
            libraryStore.podcasts.map { ($0.podcastGUID, $0.artworkURL) },
            uniquingKeysWith: { first, _ in first }
        )
        NavigationStack {
            List {
                Section {
                    ForEach(groupLibrary.groups) { group in
                        let members = group.podcastGUIDs.filter { artwork[$0] != nil }
                        GroupRow(
                            title: group.name,
                            subtitle: "\(members.count) \(members.count == 1 ? "podcast" : "podcasts") · \(GroupFormat.label(group.rules.episodeOrder))",
                            artworkURLs: members.map { artwork[$0] ?? nil },
                            mode: .selectable(isOn: selected.contains(group.id)),
                            accessibilityIdentifier: "addToGroup.row.\(group.name)",
                            onSelect: { toggle(group.id) }
                        )
                        .equatable()
                        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
                    }
                } header: {
                    Text("\(podcastTitle) · In \(selected.count) \(selected.count == 1 ? "Group" : "Groups")")
                        .textCase(nil)
                        .accessibilityIdentifier("addToGroup.header")
                } footer: {
                    Text("Podcasts can belong to more than one group.")
                        .accessibilityIdentifier("addToGroup.footer")
                }

                Section {
                    Button {
                        let guid = podcastGUID
                        dismiss()
                        push(NewGroupRoute(podcastGUIDs: [guid]))
                    } label: {
                        Text("New Group…")
                            .foregroundStyle(.tint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowBackground(
                        Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground))
                    )
                    .listRowSeparator(.hidden)
                    .accessibilityIdentifier("addToGroup.new")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Add to Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Color(uiColor: .label))
                        .accessibilityIdentifier("addToGroup.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) {
                        groupLibrary.setGroups(selected, forPodcast: podcastGUID)
                        dismiss()
                    }
                    .accessibilityIdentifier("addToGroup.done")
                }
            }
        }
        .accessibilityIdentifier("addToGroup.sheet")
    }

    private func toggle(_ id: UUID) {
        var updated = currentSelection
        if !updated.insert(id).inserted { updated.remove(id) }
        selection = updated
    }
}
