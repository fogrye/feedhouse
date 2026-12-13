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

            AudioStorageSection()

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

/// Downloads and the streaming cache side by side: downloads stay until you remove them or clean-up does
/// (Settings › Downloads), the cache looks after itself.
private struct AudioStorageSection: View {
    @Environment(DownloadService.self) private var downloads
    @Environment(MediaCache.self) private var cache
    @State private var confirmingClear = false

    var body: some View {
        Section {
            LabeledContent("Downloads", value: bytes(downloads.storageSummary.downloadedBytes))
                .accessibilityIdentifier("settings.storage.downloads")
            LabeledContent("Cache", value: bytes(cache.cachedBytes))
                .accessibilityIdentifier("settings.storage.cache")
            Picker("Cache Limit", selection: Binding(get: { cache.limit }, set: { cache.setLimit($0) })) {
                ForEach(MediaCache.Limit.allCases) { limit in
                    Text(limit.label).tag(limit)
                }
            }
            .tint(AppTheme.labelAccent)
            .accessibilityIdentifier("settings.storage.cacheLimit")
            Button("Clear Cache", role: .destructive) {
                confirmingClear = true
            }
            .disabled(cache.cachedBytes == 0)
            .accessibilityIdentifier("settings.storage.clearCache")
        } header: {
            Text("Audio")
        } footer: {
            Text("""
            Downloads stay until you remove them or clean-up does (Settings › Downloads). The cache keeps what you stream: the rest of the episode \
            you’re playing and the next two in Up Next, so seeking and skipping don’t wait for the network. \
            The oldest goes once the cache passes its limit, and iOS may clear it when space runs low.
            """)
        }
        .confirmationDialog("Clear Cache?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear Cache", role: .destructive) { cache.clear() }
        } message: {
            Text("Streamed episodes load from the network again. Downloads stay.")
        }
    }

    private func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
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
