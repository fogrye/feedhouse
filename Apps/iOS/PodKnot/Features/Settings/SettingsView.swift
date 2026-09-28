import UIKit
import SwiftUI

struct SettingsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(PlayerProxy.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(ArtworkStore.self) private var artworkStore

    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue
    @AppStorage("playback.customRate") private var customRate = 0.0
    @State private var viewModel = SettingsViewModel()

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

            Section("Downloads") {
                NavigationLink {
                    DownloadsView(onPlaybackDockScroll: onPlaybackDockScroll)
                } label: {
                    Label("Downloads", systemImage: "arrow.down.circle")
                }
                .accessibilityIdentifier("settings.downloads")
            }

            Section("Artwork Cache") {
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

                Text("Artwork is stored temporarily, up to 150 MB, and cleaned automatically. Clearing it won't remove downloaded audio or your library. Covers may reload as you browse.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Privacy") {
                Text("Your library and downloads stay on this device.")
            }

            if Diagnostics.isEnabled {
                Section {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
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
        .navigationTitle("Settings")
    }

    @Environment(GPodderSyncService.self) private var gPodderSync


    private var rate: Binding<Double> {
        Binding(
            get: { player.playback.rate },
            set: { value in
                viewModel.setRate(value, customRate: customRate, player: player)
                customRate = 0
            }
        )
    }


    private func rateLabel(_ value: Double) -> String {
        PlaybackSpeedRates.text(value)
    }

    private var currentTheme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .petrol
    }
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
