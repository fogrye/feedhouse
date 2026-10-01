import UIKit
import SwiftUI

struct SettingsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(LibraryStore.self) private var library
    @Environment(ArtworkStore.self) private var artworkStore

    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue
    @AppStorage(PlaybackPreferences.defaultRateKey) private var defaultRate = 1.0
    @AppStorage(PlaybackPreferences.keepInterruptedEpisodeKey) private var keepsInterruptedEpisode = false
    @State private var viewModel = SettingsViewModel()

    var body: some View {
        Form {
            Section {
                Picker("Default Playback Speed", selection: $defaultRate) {
                    ForEach(defaultRateOptions, id: \.self) { rate in
                        Text(rateLabel(rate)).tag(rate)
                    }
                }
                .accessibilityIdentifier("settings.rate")

                Toggle("Queue Interrupted Episode", isOn: $keepsInterruptedEpisode)
                    .accessibilityIdentifier("settings.keepInterruptedEpisode")
            } header: {
                Text("Playback")
            } footer: {
                Text(keepsInterruptedEpisode
                    ? "Playing an episode from outside Up Next moves the current one to the top of the queue."
                    : "Playing an episode from outside Up Next replaces the current one. "
                        + "Episodes played from Up Next always keep the current one queued.")
            }

            Section("Appearance") {
                NavigationLink(value: SettingsRoute.theme) {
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
                NavigationLink(value: SettingsRoute.libraryStorage) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("On this iPhone")
                            Text(backup.isEnabled ? "iCloud Backup on" : "Primary")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .accessibilityIdentifier("settings.sync.local")

                NavigationLink(value: SettingsRoute.gPodder) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text("gPodder Sync Server")
                            Text(viewModel.gPodderServerStatus(for: gPodderSync))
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
                    viewModel.exportSubscriptions(from: library)
                } label: {
                    Label("Export Subscriptions (OPML)", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("settings.subscriptions.export")
            }

            DownloadsSettingsSection()

            Section {
                LabeledContent(
                    "Storage used",
                    value: viewModel.artworkCacheUsageDescription
                )
                .accessibilityIdentifier("settings.artworkCache.usage")

                Button("Clear Artwork Cache", role: .destructive) {
                    Task { await viewModel.clearArtworkCache(in: artworkStore) }
                }
                .disabled(viewModel.artworkCacheBusy)
                .accessibilityIdentifier("settings.artworkCache.clear")

                if let artworkCacheMessage = viewModel.artworkCacheMessage {
                    Text(artworkCacheMessage)
                        .font(.subheadline)
                        .foregroundStyle(viewModel.artworkCacheMessageIsError ? Color.red : Color.secondary)
                        .accessibilityIdentifier("settings.artworkCache.status")
                }

            } header: {
                Text("Artwork Cache")
            } footer: {
                Text("Up to 150 MB, cleaned automatically. Downloads aren't affected.")
            }

            Section("Privacy") {
                Text(backup.isEnabled
                    ? "Your library and settings are backed up to your iCloud. Downloads stay on this device."
                    : "Your library and downloads stay on this device.")
            }

            if Diagnostics.isEnabled {
                Section {
                    NavigationLink(value: SettingsRoute.diagnostics) {
                        Label("Diagnostics", systemImage: "stethoscope")
                    }
                    .accessibilityIdentifier("settings.diagnostics")
                } footer: {
                    Text("Prototype build")
                }
            }

            Section("About") {
                LabeledContent("PodKnot", value: "Podcast player")
            }
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .accessibilityIdentifier("settings.root")
        .task {
            await viewModel.loadArtworkCacheUsage(from: artworkStore)
        }
        .sheet(item: $viewModel.exportFile) { file in
            SubscriptionShareSheet(url: file.url)
        }
        .alert("Couldn't Export Subscriptions", isPresented: Binding(
            get: { viewModel.exportError != nil },
            set: { if !$0 { viewModel.exportError = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.exportError = nil }
        } message: {
            Text(viewModel.exportError ?? "")
        }
        .navigationDestination(for: SettingsRoute.self) { route in
            switch route {
            case .theme: ThemeView(onPlaybackDockScroll: onPlaybackDockScroll)
            case .libraryStorage: LibraryStorageView()
            case .gPodder: GPodderSettingsView()
            case .downloadSettings: DownloadSettingsView(onPlaybackDockScroll: onPlaybackDockScroll)
            case .diagnostics: DiagnosticsView()
            }
        }
        .navigationTitle("Settings")
    }

    @Environment(GPodderSyncService.self) private var gPodderSync
    @Environment(ICloudBackupService.self) private var backup


    /// New episodes start at this speed; the player's speed only lasts for the episode it was set on.
    private var defaultRateOptions: [Double] {
        PlaybackSpeedRates.presets.contains(defaultRate)
            ? PlaybackSpeedRates.presets
            : (PlaybackSpeedRates.presets + [defaultRate]).sorted()
    }


    private func rateLabel(_ value: Double) -> String {
        PlaybackSpeedRates.text(value)
    }

    private var currentTheme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .petrol
    }
}


/// Settings' screens, pushed by value so reselecting the Settings tab pops them.
enum SettingsRoute: Hashable {
    case theme
    case libraryStorage
    case gPodder
    case downloadSettings
    case diagnostics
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
                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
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

#if DEBUG
#Preview("Settings") {
    PreviewHost { _ in
        NavigationStack {
            SettingsView()
        }
    }
}

#Preview("Theme Options") {
    @Previewable @State var selected = AppTheme.petrol
    VStack(spacing: 12) {
        ForEach(AppTheme.allCases, id: \.self) { theme in
            ThemeOption(theme: theme, isSelected: selected == theme) {
                selected = theme
            }
        }
    }
    .padding()
}

#Preview("Theme Picker") {
    PreviewHost { _ in
        NavigationStack {
            ThemeView()
        }
    }
}
#endif
