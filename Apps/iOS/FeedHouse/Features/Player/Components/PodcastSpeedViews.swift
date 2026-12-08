import SwiftUI

/// A podcast's starting speed: a menu picker whose default option clears the podcast's own speed.
struct PodcastSpeedPicker: View {
    @Environment(PodcastSpeeds.self) private var speeds
    @AppStorage(PlaybackPreferences.podcastRatesKey) private var ratesData = Data()
    @AppStorage(PlaybackPreferences.defaultRateKey) private var storedDefaultRate = 1.0

    let podcastGUID: String
    let title: String
    let accessibilityIdentifier: String

    var body: some View {
        let podcastRate = PlaybackPreferences.podcastRates(from: ratesData)[podcastGUID]
        let defaultRate = storedDefaultRate.isFinite && storedDefaultRate > 0 ? storedDefaultRate : 1
        let options = PlaybackSpeedRates.podcastOptions(podcastRate: podcastRate, defaultRate: defaultRate)
        Picker(title, selection: Binding(
            get: { podcastRate ?? defaultRate },
            set: { speeds.setRate($0, forPodcast: podcastGUID) }
        )) {
            ForEach(options, id: \.self) { rate in
                let text = PlaybackSpeedRates.text(rate)
                Text(abs(rate - defaultRate) < 0.001 ? "\(text) (Default)" : text).tag(rate)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// The toast announcing a learned podcast speed. It reads the notice itself, so a notice redraws only the toast.
struct PodcastSpeedNoticeToast: View {
    @Environment(PodcastSpeeds.self) private var speeds

    let edge: Edge

    var body: some View {
        ZStack {
            if let notice = speeds.notice {
                UndoToast(
                    message: "\(notice.podcastTitle) will now start at \(PlaybackSpeedRates.text(notice.rate))",
                    accessibilityIdentifier: "podcastSpeed.toast",
                    onUndo: { speeds.undo(notice) },
                    onDismiss: { speeds.dismissNotice() }
                )
                .transition(.move(edge: edge).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: speeds.notice)
    }
}
