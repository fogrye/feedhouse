import UIKit
import SwiftUI

struct SettingsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(PlayerProxy.self) private var player
    @Environment(LibraryStore.self) private var library

    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue
    @AppStorage("playback.customRate") private var customRate = 0.0
    @State private var exportFile: ExportedSubscriptions?
    @State private var exportError: String?

    var body: some View {
        Form {
            Section("Playback") {
                Picker("Default Playback Speed", selection: rate) {
                    ForEach(PlaybackSpeedRates.options(custom: customRate), id: \.self) { option in
                        Text(rateLabel(option.displayed)).tag(option.displayed)
                    }
                }
                .accessibilityIdentifier("settings.rate")
            }

            Section("Appearance") {
                NavigationLink {
                    ThemeView(onPlaybackDockScroll: onPlaybackDockScroll)
                } label: {
                    HStack {
                        Text("Theme")
                        Spacer()
                        ThemePaletteDots(theme: currentTheme)
                    }
                }
                .accessibilityIdentifier("settings.theme.link")

                Picker("Time Format", selection: $durationDisplayStyleRawValue) {
                    ForEach(DurationDisplayStyle.allCases) { style in
                        Text(style.label).tag(style.rawValue)
                    }
                }
                .accessibilityIdentifier("settings.durationFormat")
            }

            Section("SYNC & STORAGE") {
                HStack {
                    VStack(alignment: .leading) {
                        Text("On this iPhone")
                        Text("Primary")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .accessibilityIdentifier("settings.sync.local")

                NavigationLink {
                    GPodderSettingsView()
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("gPodder Sync Server")
                            Text(gPodderServerStatus)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .accessibilityIdentifier("settings.sync.gpodder")
            }

            Section("Subscriptions") {
                Button {
                    do {
                        let url = try SubscriptionOPML(podcasts: library.snapshot.podcasts).writeTemporaryFile()
                        exportFile = ExportedSubscriptions(url: url)
                    } catch {
                        exportError = error.localizedDescription
                    }
                } label: {
                    Label("Export Subscriptions (OPML)", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("settings.subscriptions.export")
            }

            Section("Downloads") {
                NavigationLink {
                    DownloadsView(onPlaybackDockScroll: onPlaybackDockScroll)
                } label: {
                    Label("Downloads", systemImage: "arrow.down.circle")
                }
                .accessibilityIdentifier("settings.downloads")
            }

            Section("Privacy") {
                Text("Your library and downloads stay on this device.")
            }

            Section("About") {
                LabeledContent("PodKnot", value: "Podcast player")
            }
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .accessibilityIdentifier("settings.root")
        .sheet(item: $exportFile) { file in
            SubscriptionShareSheet(url: file.url)
        }
        .alert("Couldn't Export Subscriptions", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) { exportError = nil }
        } message: {
            Text(exportError ?? "")
        }
        .navigationTitle("Settings")
    }

    @Environment(GPodderSyncService.self) private var gPodderSync

    private var rate: Binding<Double> {
        Binding(
            get: { player.playback.rate },
            set: { value in
                let preset = PlaybackSpeedRates.options(custom: customRate)
                    .first { $0.displayed == value }?.preset ?? value
                customRate = 0
                player.setRate(preset)
            }
        )
    }

    private var gPodderServerStatus: String {
        if gPodderSync.isConnecting {
            return "Connecting…"
        }
        guard gPodderSync.isConnected else { return "Not connected" }
        if gPodderSync.isSyncingSubscriptions || gPodderSync.isSyncingPlayback {
            return "Syncing…"
        }
        if let message = gPodderSync.errorMessage {
            return "Sync failed: \(message)"
        }
        return gPodderSync.configuration?.serverURL.host ?? "Not connected"
    }

    private func rateLabel(_ value: Double) -> String {
        PlaybackSpeedRates.text(value)
    }

    private var currentTheme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .petrol
    }
}

private struct ExportedSubscriptions: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct SubscriptionShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct ThemeView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(
                    "Theme changes playback, progress, selected navigation,\n"
                        + "and action accents. Podcast artwork remains unchanged."
                )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                ForEach(AppTheme.allCases) { theme in
                    ThemeOption(theme: theme, isSelected: currentTheme == theme) {
                        themeRawValue = theme.rawValue
                    }
                }
            }
            .padding(16)
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .background(Color(uiColor: .systemGroupedBackground))
        .accessibilityIdentifier("settings.theme")
        .navigationTitle("Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var currentTheme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .petrol
    }
}

private struct ThemeOption: View {
    let theme: AppTheme
    let isSelected: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(theme.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(theme.mood)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                ThemePaletteDots(theme: theme)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings.theme.\(theme.rawValue)")
    }
}

private struct ThemePaletteDots: View {
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(theme.primary)
            Circle().fill(theme.surface)
            Circle().fill(theme.highlight)
        }
        .frame(width: 38, height: 10)
    }
}
