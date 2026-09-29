import SwiftUI
import UIKit
import WatchKit
import PodKnotCore

// Tokens and components mirror "Components — watchOS" in the PodKnot Design System (dark-only, Petrol accent).
enum WatchStyle {
    static let accent = Color(red: 0x27 / 255, green: 0xAA / 255, blue: 0x98 / 255)
    static let primary = Color(red: 0, green: 0x6F / 255, blue: 0x68 / 255)
    static let platter = Color.white.opacity(0.14)
    static let hairline = Color.white.opacity(0.18)
    static let accentSoft = accent.opacity(0.2)
    static let track = Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255).opacity(0.24)
    static let attention = Color(red: 1, green: 0x92 / 255, blue: 0x30 / 255)
    static let destructive = Color(red: 1, green: 0x42 / 255, blue: 0x45 / 255)
    static let disabledLabel = Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.3)
    static let disabledFill = Color(red: 118 / 255, green: 118 / 255, blue: 128 / 255).opacity(0.18)
    static let rowRadius: CGFloat = 18
    /// The design's 8pt margin, less the ~3pt horizontal safe area watchOS already applies.
    static let screenMargin: CGFloat = 5
    static var headerTopInset: CGFloat {
        max(0, 1 + (WKInterfaceDevice.current().screenBounds.height - 223) / 10)
    }

    static func time(_ seconds: TimeInterval) -> String {
        let value = seconds.isFinite ? Int(max(0, seconds)) : 0
        return value >= 3_600
            ? String(format: "%d:%02d:%02d", value / 3_600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    static func remaining(_ episode: StoredEpisode) -> String {
        if episode.isPlayed { return "Played" }
        guard let duration = episode.duration, duration > 0 else { return "Not played" }
        return episode.progress > 0 ? remaining(duration - episode.progress) : minutes(duration)
    }

    static func remaining(_ seconds: TimeInterval) -> String {
        "\(Int(ceil(max(0, seconds) / 60))) min left"
    }

    static func minutes(_ seconds: TimeInterval) -> String {
        "\(Int(ceil(max(0, seconds) / 60))) min"
    }

    static func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }

    /// "0.75×", "1×", "1.5×" regardless of locale decimal separator.
    static func rate(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + "×"
    }

    static func rateDescription(_ value: Double) -> String {
        value == 1 ? "1× · Normal" : rate(value)
    }
}

/// Type ramp from the design at 46 mm, where Dynamic Type defaults to XL. Sizes the system styles don't hit
/// exactly are scaled from the nearest style, so they still follow the device and the user's text size.
enum WatchFont {
    static var title: Font { .headline }                          // Semibold 17
    static var rowTitle: Font { .body.weight(.medium) }           // Medium 17
    static var body: Font { .body }                               // Regular 17
    static var meta: Font { .footnote }                           // Regular 14
    static var metaMedium: Font { .footnote.weight(.medium) }     // Medium 14
    static var section: Font { scaled(13, .footnote, reference: 14, weight: .semibold) }
    static var contentTitle: Font { scaled(19, .title3, reference: 20, weight: .semibold) }
    /// Row titles use a 21pt line height; SF Compact 17 sets 19.5 by default.
    static let rowTitleLineSpacing: CGFloat = 1.5

    private static func scaled(_ size: CGFloat, _ style: UIFont.TextStyle, reference: CGFloat,
                               weight: Font.Weight) -> Font {
        .system(size: UIFont.preferredFont(forTextStyle: style).pointSize * size / reference, weight: weight)
    }
}

/// Scrolling screen body: 8pt screen margins, 6pt between rows, 2pt below the header (design grid).
struct WatchPage<Content: View>: View {
    var spacing: CGFloat = 6
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WatchStyle.screenMargin)
                .padding(.top, 2)
                .padding(.bottom, 16)
        }
    }
}

extension View {
    /// List row platter: 18pt corners; 12/13 × 14 padding, or 15/16 × 14 for single-line rows.
    func watchPlatter(singleLine: Bool = false) -> some View {
        padding(EdgeInsets(top: singleLine ? 15 : 12, leading: 14, bottom: singleLine ? 16 : 13, trailing: 14))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(WatchStyle.platter, in: RoundedRectangle(cornerRadius: WatchStyle.rowRadius))
            .contentShape(RoundedRectangle(cornerRadius: WatchStyle.rowRadius))
    }

    /// Text that aligns with row content (22pt from the screen edge).
    func watchTextInset() -> some View {
        padding(.leading, 14).padding(.trailing, 8)
    }
}

/// Rows are tappable platters; pressing dims them like system list rows.
struct WatchRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension ButtonStyle where Self == WatchRowButtonStyle {
    static var watchRow: WatchRowButtonStyle { WatchRowButtonStyle() }
}

struct WatchProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(WatchStyle.track)
                Capsule().fill(WatchStyle.accent)
                    .frame(width: proxy.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 3)
        .padding(.top, 5)
        .accessibilityHidden(true)
    }
}

struct WatchEpisodeRow: View {
    enum Status: Equatable {
        case queued
        case downloading(Double)
        case failed(String)
        case cancelled
    }

    let episode: StoredEpisode
    let podcastTitle: String
    var showsPodcast = true
    var showsDownloadBadge = true
    var isNew = false
    var status: Status?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top, spacing: 10) {
                Text(episode.title)
                    .font(WatchFont.rowTitle)
                    .lineSpacing(WatchFont.rowTitleLineSpacing)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: episode.isPlayed ? "checkmark" : "play.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 16, height: 16)
                    .padding(.top, 3)
                    .accessibilityHidden(true)
            }
            if case .failed(let message) = status {
                Text(message)
                    .font(WatchFont.meta)
                    .foregroundStyle(WatchStyle.attention)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(meta)
                    .font(WatchFont.meta)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            // One variant at a time, as in the design: progress (in progress or downloading) or the On Watch badge.
            if case .downloading(let progress) = status {
                WatchProgressBar(value: progress)
            } else if let listened {
                WatchProgressBar(value: listened)
            } else if showsDownloadBadge, status == nil, episode.download != nil {
                Label("On Watch", systemImage: "arrow.down.circle.fill")
                    .labelStyle(WatchBadgeLabelStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(episode.title), \(podcastTitle), \(meta)")
        .accessibilityValue(episode.download == nil ? "Not downloaded on Watch" : "Downloaded on Watch")
    }

    private var listened: Double? {
        guard status == nil, !episode.isPlayed, episode.progress > 0,
              let duration = episode.duration, duration > 0 else { return nil }
        return episode.progress / duration
    }

    private var meta: String {
        switch status {
        case .queued: return "Waiting to download"
        case .downloading(let progress): return "Downloading · \(Int(progress * 100))%"
        case .cancelled: return "Download cancelled"
        case .failed(let message): return message
        case nil:
            let base = showsPodcast ? "\(podcastTitle) · \(WatchStyle.remaining(episode))" : WatchStyle.remaining(episode)
            return isNew ? "\(base) · New" : base
        }
    }
}

struct WatchTitleRow: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(WatchFont.rowTitle).lineSpacing(WatchFont.rowTitleLineSpacing).lineLimit(3)
            Text(subtitle).font(WatchFont.meta).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WatchSelectableRow: View {
    let title: String
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(title).font(WatchFont.rowTitle).lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(WatchStyle.accent)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct WatchIconRow: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(WatchStyle.accent)
                .frame(width: 22, height: 21)
                .accessibilityHidden(true)
            Text(title).font(WatchFont.rowTitle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Watch/Section Header: a 30pt block with the label 8pt from its top and 22pt from the screen edge.
/// Inside a 6pt-spaced page the block shrinks by the spacing on each side, so rows touch it as in the design.
struct WatchSectionHeader: View {
    let title: String
    var isFirst = false

    init(_ title: String, isFirst: Bool = false) {
        self.title = title
        self.isFirst = isFirst
    }

    var body: some View {
        Text(title)
            .font(WatchFont.section)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            // The first header starts at the nav bar's bottom edge (the page adds 2pt).
            .padding(.top, isFirst ? 6 : 2)
            .frame(height: isFirst ? 22 : 18, alignment: .topLeading)
            .watchTextInset()
            .accessibilityAddTraits(.isHeader)
    }
}

struct WatchContentHeader: View {
    let eyebrow: String
    let title: String
    let meta: String
    var titleLineLimit: Int?
    var titleIdentifier: String?
    /// Reports whether the line limit hides part of the title.
    var onTruncationChange: ((Bool) -> Void)?
    @State private var clampedHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(eyebrow)
                .font(WatchFont.metaMedium)
                .foregroundStyle(WatchStyle.accent)
                .lineLimit(1)
            Text(title)
                .font(WatchFont.contentTitle)
                .lineLimit(titleLineLimit)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { clampedHeight = $0 }
                .background {
                    if titleLineLimit != nil {
                        Text(title)
                            .font(WatchFont.contentTitle)
                            .fixedSize(horizontal: false, vertical: true)
                            .hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    }
                }
                .accessibilityLabel(title)
                .accessibilityIdentifier(titleIdentifier ?? "")
            Text(meta)
                .font(WatchFont.meta)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .watchTextInset()
        .onChange(of: fullHeight > clampedHeight + 1) { _, truncated in onTruncationChange?(truncated) }
    }
}

struct WatchStateMessage: View {
    let title: String
    let message: String
    let symbol: String

    /// Watch/State Message: 44pt glyph platter, title 10pt below, message 4pt below that; 176pt wide.
    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(WatchStyle.accent)
                .frame(width: 44, height: 44)
                .background(WatchStyle.accentSoft, in: Circle())
                .accessibilityHidden(true)
                .padding(.bottom, 10)
            Text(title).font(WatchFont.title)
                .padding(.bottom, 4)
            Text(message).font(WatchFont.meta).lineSpacing(0.5).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        // The component is 120pt tall with two message lines; it sits 4pt below the bar.
        .padding(.top, 2)
        .padding(.bottom, 7)
    }
}

/// 48pt capsule actions: Petrol for playback, platter for secondary, red label for destructive.
struct WatchButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }

    var kind: Kind
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(WatchButtonLabelStyle(iconColor: isEnabled && kind == .secondary ? WatchStyle.accent : labelColor))
            .font(WatchFont.title)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(labelColor)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 16)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }

    private var labelColor: Color {
        guard isEnabled else { return WatchStyle.disabledLabel }
        return kind == .destructive ? WatchStyle.destructive : .white
    }

    private var fill: Color {
        guard isEnabled else { return WatchStyle.disabledFill }
        return kind == .primary ? WatchStyle.primary : WatchStyle.platter
    }
}

extension ButtonStyle where Self == WatchButtonStyle {
    static var watchPrimary: WatchButtonStyle { WatchButtonStyle(kind: .primary) }
    static var watchSecondary: WatchButtonStyle { WatchButtonStyle(kind: .secondary) }
    static var watchDestructive: WatchButtonStyle { WatchButtonStyle(kind: .destructive) }
}

private struct WatchButtonLabelStyle: LabelStyle {
    let iconColor: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(iconColor)
                .accessibilityHidden(true)
            configuration.title
        }
    }
}

private struct WatchBadgeLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 13)).frame(width: 14, height: 14).accessibilityHidden(true)
            configuration.title.font(WatchFont.metaMedium)
        }
        .foregroundStyle(WatchStyle.accent)
    }
}

/// Watch/Glass Button: a 35pt black circle with a hairline, inside a 44pt hit target.
struct WatchGlassIcon: View {
    let symbol: String
    var tint: Color = .white
    var size: CGFloat = 20
    var weight: Font.Weight = .medium

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(tint)
            .frame(width: 35, height: 35)
            .background(.black, in: Circle())
            .overlay(Circle().strokeBorder(WatchStyle.hairline, lineWidth: 1))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

extension WatchGlassIcon {
    static var back: WatchGlassIcon { WatchGlassIcon(symbol: "chevron.left", size: 22, weight: .regular) }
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

extension DownloadItemState {
    var watchRowStatus: WatchEpisodeRow.Status? {
        switch self {
        case .queued: .queued
        case .downloading(let progress): .downloading(progress)
        case .failed(let failure): .failed(failure.watchMessage)
        case .cancelled: .cancelled
        case .downloaded: nil
        }
    }
}

/// One-row navigation bar from the design (Watch/Nav Bar/Root, Child, Back Only): back, accent title,
/// optional trailing control, then room for the system clock. Content scrolls under a scrim.
private struct WatchHeaderModifier<Trailing: View>: ViewModifier {
    let title: String?
    let showsBack: Bool
    let trailing: Trailing
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                HStack(spacing: 4) {
                    if showsBack {
                        Button { dismiss() } label: { WatchGlassIcon.back }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Back")
                            .accessibilityIdentifier("watch.back")
                    }
                    if let title {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(WatchStyle.accent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 0)
                    // Centred between the title and the clock (Watch/Nav Bar/Root + Now Playing).
                    trailing
                    Spacer(minLength: 0)
                    // The system draws the time here. Leave room for the wider clock watchOS shows with its
                    // iPhone-disconnected icon, so the control is never covered.
                    Color.clear.frame(width: 70, height: 1)
                }
                .frame(height: 44)
                // Sit on the system clock's line, which moves with the display: 25.5pt on 46mm, 22.5pt on 42mm.
                .padding(.top, WatchStyle.headerTopInset)
                .padding(.leading, showsBack ? 3 : 14)
                .frame(height: 48, alignment: .top)
                .background {
                    LinearGradient(colors: [.black, .black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom)
                        .padding(.bottom, -16)
                        .allowsHitTesting(false)
                }
            }
            // The header row replaces the system bar, so it shares the clock's line at the top edge.
            .ignoresSafeArea(.container, edges: .top)
    }
}

extension View {
    func watchHeader(_ title: String? = nil, showsBack: Bool = true) -> some View {
        modifier(WatchHeaderModifier(title: title, showsBack: showsBack, trailing: EmptyView()))
    }

    func watchHeader<Trailing: View>(_ title: String? = nil, showsBack: Bool = true,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        modifier(WatchHeaderModifier(title: title, showsBack: showsBack, trailing: trailing()))
    }
}
