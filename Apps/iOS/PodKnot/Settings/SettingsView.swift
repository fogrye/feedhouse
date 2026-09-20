import SwiftUI

struct SettingsView: View {
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }) {
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(PlayerProxy.self) private var player

    private let rates = [0.5, 1.0, 1.25, 1.5, 2.0]

    @AppStorage(AppTheme.storageKey) private var themeRawValue = AppTheme.petrol.rawValue

    var body: some View {
        Form {
            Section("Playback") {
                Picker("Default Playback Speed", selection: rate) {
                    ForEach(rates, id: \.self) { value in
                        Text(rateLabel(value))
                            .tag(value)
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
        .navigationTitle("Settings")
    }

    private var rate: Binding<Double> {
        Binding(
            get: { player.playback.rate },
            set: { player.setRate($0) }
        )
    }

    private func rateLabel(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))×" : "\(value)×"
    }

    private var currentTheme: AppTheme {
        AppTheme(rawValue: themeRawValue) ?? .petrol
    }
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
