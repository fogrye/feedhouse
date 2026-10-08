import SwiftUI

struct LibraryStorageView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(ICloudBackupService.self) private var backup
    @State private var confirmingRestore = false

    var body: some View {
        Form {
            Section {
                Text("Your library is stored on this iPhone and stays available offline.")
                    .foregroundStyle(.secondary)
            }

            Section("Library") {
                Text("\(library.podcasts.count) subscriptions")
                Text("\(library.feedSummaries.values.reduce(0) { $0 + $1.total }) episodes saved")
            }

            Section {
                Toggle(isOn: enabled) {
                    VStack(alignment: .leading) {
                        Text("iCloud Backup")
                        Text(backup.statusDescription)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(backup.availability != .available || backup.isBusy)
                .accessibilityIdentifier("settings.storage.icloud")
            } header: {
                Text("iCloud Backup")
            } footer: {
                Text("""
                Backs up subscriptions, playback history, listening statistics, and settings, and keeps \
                settings in step on your other devices. Downloaded audio and gPodder sync stay on this iPhone. \
                Uses your Apple ID. No FeedHouse account required.
                """)
            }

            if backup.isEnabled || backup.lastBackupAt != nil || backup.isRestoreStaged {
                Section {
                    if backup.isEnabled {
                        Button("Back Up Now") {
                            Task { await backup.backUpNow() }
                        }
                        .disabled(backup.isBusy || backup.availability != .available)
                        .accessibilityIdentifier("settings.storage.backUpNow")
                    }
                    if backup.isRestoreStaged {
                        Text("Quit and reopen FeedHouse to finish restoring.")
                            .accessibilityIdentifier("settings.storage.restoreStaged")
                        Button("Cancel Restore", role: .destructive) {
                            backup.cancelRestore()
                        }
                    } else {
                        Button("Restore from Backup") {
                            confirmingRestore = true
                        }
                        .disabled(backup.isBusy || backup.availability != .available)
                        .accessibilityIdentifier("settings.storage.restore")
                    }
                } footer: {
                    if let errorMessage = backup.errorMessage {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle("On this iPhone")
        .navigationBarTitleDisplayMode(.inline)
        .task { await backup.refresh() }
        .confirmationDialog(
            "Restore from Backup?",
            isPresented: $confirmingRestore,
            titleVisibility: .visible
        ) {
            Button("Restore", role: .destructive) {
                Task { await backup.restoreFromBackup() }
            }
        } message: {
            Text("""
            Your current library on this iPhone will be replaced the next time FeedHouse opens. \
            gPodder sync will need to be connected again.
            """)
        }
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: { backup.isEnabled },
            set: { value in Task { await backup.setEnabled(value) } }
        )
    }
}

#if DEBUG
#Preview("On this iPhone") {
    PreviewHost { _ in
        NavigationStack {
            LibraryStorageView()
        }
    }
}
#endif
