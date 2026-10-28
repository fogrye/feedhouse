import SwiftUI

/// Renames the group (Group Settings › Group name). The name is saved, trimmed, when the field is submitted or the
/// screen goes away; an empty name is never saved.
struct GroupNameView: View {
    let groupID: UUID

    @Environment(\.dismiss) private var dismiss
    @Environment(GroupLibrary.self) private var groupLibrary
    /// `nil` until the listener types, so the field shows the stored name without copying it in on appear.
    @State private var edited: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        let stored = groupLibrary.group(id: groupID)?.name ?? ""
        Form {
            Section {
                TextField(
                    "Group name",
                    text: Binding(get: { edited ?? stored }, set: { edited = $0 })
                )
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .focused($isFocused)
                .onSubmit {
                    commit()
                    dismiss()
                }
                .accessibilityIdentifier("group.name.field")
            } header: {
                Text("Group Name")
            }
        }
        .navigationTitle("Group Name")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { isFocused = true }
        .onDisappear { commit() }
    }

    private func commit() {
        guard let edited else { return }
        let trimmed = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        groupLibrary.update(groupID) { $0.name = trimmed }
    }
}

#if DEBUG
#Preview("Group name") {
    GroupPreviewScreen { groupID in
        GroupNameView(groupID: groupID)
    }
}
#endif
