import SwiftUI
import PodKnotCore

enum WatchStyle {
    static let accent = Color(red: 0.27, green: 0.85, blue: 0.82)
    static let primary = Color(red: 0, green: 0.48, blue: 0.49)
    static let card = Color(white: 0.14)

    static func time(_ seconds: TimeInterval) -> String {
        let value = seconds.isFinite ? Int(max(0, seconds)) : 0
        return value >= 3_600
            ? String(format: "%d:%02d:%02d", value / 3_600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    static func remaining(_ episode: StoredEpisode) -> String {
        if episode.isPlayed { return "Played" }
        guard let duration = episode.duration, duration > 0 else { return "Not played" }
        return "\(Int(ceil(max(0, duration - episode.progress) / 60))) min left"
    }
}

struct WatchEpisodeRow: View {
    let episode: StoredEpisode
    let podcastTitle: String
    var showsPodcast = true

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(episode.title)
                    .font(.body.weight(.medium))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Text(showsPodcast ? "\(podcastTitle) · \(WatchStyle.remaining(episode))" : WatchStyle.remaining(episode))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if episode.download != nil {
                    Label("On Watch", systemImage: "arrow.down.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(WatchStyle.accent)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: episode.isPlayed ? "checkmark" : "play.fill")
                .font(.caption)
                .accessibilityHidden(true)
                .padding(.top, 3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(episode.title), \(podcastTitle), \(WatchStyle.remaining(episode))")
        .accessibilityValue(episode.download == nil ? "Not downloaded on Watch" : "Downloaded on Watch")
    }
}

struct WatchEmptyState: View {
    let title: String
    let message: String
    let symbol: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(WatchStyle.accent)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(message).font(.footnote).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}

extension DownloadFailure {
    var watchMessage: String {
        switch self {
        case .transport: "Download interrupted. Connect to Wi-Fi or cellular and retry."
        case .httpStatus(let code): "The publisher returned an error (\(code)). Try again later."
        case .storageFull: "Not enough space. Remove a download and retry."
        case .missingFile: "This audio file is missing. Download it again."
        case .invalidTaskIdentity: "This episode is no longer available. Refresh the podcast."
        case .persistence: "The download could not be saved. Try again."
        }
    }
}
