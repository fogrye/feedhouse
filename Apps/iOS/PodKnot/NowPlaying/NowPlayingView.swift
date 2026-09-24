import PodKnotCore
import SwiftUI
import UIKit
struct NowPlayingView: View {
    let player: PlayerProxy
    let presentedIdentity: PlaybackIdentity
    let onMinimize: () -> Void
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var presentingQueue = false
    @State private var presentingChapters = false
    @State private var markingPlayedFailed = false
    @State private var pendingPlayedMutations: Set<EpisodeID> = []
    @AppStorage("playback.customRate") private var customRate = 0.0
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue
    @State private var dialRate: Double?
    @State private var dialOrigin = 1.0
    @State private var dialOffset: CGFloat = 0
    @State private var spinStage = 0
    @State private var menuOpen = false
    @State private var speedControlHidden = false
    @State private var sleepMenuOpen = false
    @State private var sleepMenuFormed = false
    @State private var highlightedSleepOption: SleepMenuOption?
    @State private var sleepMenuFrames: [SleepMenuOption: CGRect] = [:]
    var body: some View {
        GeometryReader { viewport in
            Group {
                if let prepared = player.prepared, prepared.identity == presentedIdentity {
                    playerView(prepared, in: viewport.size)
                } else {
                    Color.clear
                }
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
        }
        .ignoresSafeArea()
        .onChange(of: player.prepared?.identity) { _, _ in
            presentingChapters = false
        }
        .interactiveDismissDisabled()
        .alert("Couldn’t Update Episode Status", isPresented: $markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }
}
private extension NowPlayingView {
    private func playerView(_ prepared: PreparedSnapshot, in viewport: CGSize) -> some View {
        let safeArea = PlayerMorphCoordinator.shared.fullscreenSafeAreaInsets
        let contentWidth = max(0, viewport.width - safeArea.leading - safeArea.trailing)
        return ZStack {
            Color.clear
                .frame(width: viewport.width, height: viewport.height)
                .allowsHitTesting(false)
                .accessibilityIdentifier("player.nowPlaying")
            ambient(for: prepared)
            VStack(spacing: 0) {
                if presentingQueue {
                    PlayerQueueView(
                        player: player,
                        prepared: prepared,
                        onMinimize: onMinimize,
                        onCollapseQueue: { presentingQueue = false },
                        onOpenEpisode: onOpenEpisode,
                        onOpenPodcast: onOpenPodcast
                    )
                    .frame(width: contentWidth)
                    .frame(maxHeight: .infinity)
                    expandedListBoundary(width: contentWidth)
                    expandedPlaybackFooter(prepared, width: contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                } else if presentingChapters,
                          player.playback.identity == prepared.identity,
                          let chapters = PlaybackProgressView.availableChapters(
                            prepared.chapters, duration: player.playback.duration
                          ) {
                    PlayerChaptersView(
                        player: player,
                        prepared: prepared,
                        chapters: chapters,
                        onMinimize: onMinimize,
                        onCollapse: { presentingChapters = false }
                    )
                    .frame(width: contentWidth)
                    .frame(maxHeight: .infinity)
                    expandedListBoundary(width: contentWidth)
                    expandedPlaybackFooter(prepared, width: contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    minimizeControl
                        .frame(height: 26)
                    playbackMode(prepared)
                        .frame(width: contentWidth)
                        .frame(maxHeight: .infinity)
                        .clipped()
                    playbackFooter(prepared, width: contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(safeArea)
            .frame(width: viewport.width, height: viewport.height)
            .opacity(PlayerMorphCoordinator.shared.chromeVisible ? 1 : 0)
            .transaction { $0.animation = nil }
        }
        .overlay(alignment: .bottomLeading) {
            PlaybackSpeedOverlay(
                rate: $dialRate,
                origin: dialOrigin,
                offset: dialOffset,
                spinStage: $spinStage, speedControlHidden: $speedControlHidden,
                onSelect: selectDialRate
            )
        }
        .frame(width: viewport.width, height: viewport.height)
        .overlay {
            if menuOpen {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { menuOpen = false }
            }
        }
        .overlayPreferenceValue(SleepMenuAnchorKey.self) { anchor in
            GeometryReader { geometry in
                if sleepMenuOpen, let anchor {
                    let icon = geometry[anchor]
                    ZStack(alignment: .bottomTrailing) {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { sleepMenuOpen = false }
                        sleepMenuContents(prepared)
                            .offset(x: icon.maxX - viewport.width, y: icon.maxY - viewport.height)
                    }
                    .frame(width: viewport.width, height: viewport.height)
                }
            }
        }
    }
    private func playbackMode(_ prepared: PreparedSnapshot) -> some View {
        ViewThatFits(in: .vertical) {
            regularPlaybackMode(prepared)
            compactPlaybackMode(prepared)
        }
    }
    private func regularPlaybackMode(_ prepared: PreparedSnapshot) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            playerArtwork(prepared)
                .frame(width: 256, height: 256)
                .layoutPriority(-1)
            Spacer(minLength: 32)
            titleBlock(prepared)
                .padding(.horizontal, 20)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .padding(.bottom, 18)
    }
    private func compactPlaybackMode(_ prepared: PreparedSnapshot) -> some View {
        HStack(spacing: 16) {
            playerArtwork(prepared)
                .frame(width: 96, height: 96)
            titleBlock(prepared)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .frame(minWidth: 0, maxWidth: .infinity)
    }
    private func playerArtwork(_ prepared: PreparedSnapshot) -> some View {
        PreparedArtworkView(prepared: prepared, cornerRadius: 24)
            .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
            .opacity(PlayerMorphCoordinator.shared.realArtworkVisible ? 1 : 0)
            .background {
                PlayerMorphEndpointProbe(endpoint: .expandedArtwork)
            }
    }
    private func titleBlock(_ prepared: PreparedSnapshot) -> some View {
        PlayerTitleBlock(
            prepared: prepared,
            onOpenEpisode: onOpenEpisode,
            onOpenPodcast: onOpenPodcast
        )
    }
    private func playbackFooter(_ prepared: PreparedSnapshot, width: CGFloat) -> some View {
        let sectionWidth = max(0, width - 32)
        return VStack(spacing: 0) {
            playbackProgress(prepared, width: sectionWidth)
            episodeContext(prepared)
                .frame(width: sectionWidth, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
            playerControls(prepared, width: width)
        }
        .frame(width: width)
    }
    private func expandedPlaybackFooter(_ prepared: PreparedSnapshot, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            playbackProgress(prepared, width: max(0, width - 32), showsChapterHeading: false)
            playerControls(prepared, width: width)
        }
        .frame(width: width)
    }
    private func playbackProgress(
        _ prepared: PreparedSnapshot,
        width: CGFloat,
        showsChapterHeading: Bool = true
    ) -> some View {
        PlaybackProgressView(
            player: player,
            chapters: prepared.chapters,
            showsChapterHeading: showsChapterHeading
        ) {
            guard player.playback.identity == prepared.identity else { return }
            presentingChapters = true
        }
        .frame(width: width, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }
    private func expandedListBoundary(width: CGFloat) -> some View {
        Divider()
            .padding(.horizontal, 16)
            .frame(width: width)
            .accessibilityHidden(true)
    }

    private func playerControls(_ prepared: PreparedSnapshot, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 26) {
                speedControl
                PlaybackControls(player: player)
                sleepMenu(prepared)
            }
            .frame(width: width)
            .padding(.top, 20)
            bottomDock(prepared)
                .frame(width: width)
                .padding(.top, 16)
                .padding(.bottom, 16)
                .opacity(!speedControlHidden && !menuOpen ? 1 : 0)
                .allowsHitTesting(!speedControlHidden && !menuOpen)
                .accessibilityHidden(speedControlHidden || menuOpen)
                .overlay(alignment: .bottom) { if menuOpen { PlaybackSpeedMenuHint() } }
        }
    }
    private func ambient(for prepared: PreparedSnapshot) -> some View {
        PlayerAmbient(artworkColor: prepared.palette.background)
    }
    private var minimizeControl: some View {
        Button(action: onMinimize) {
            Capsule()
                .fill(.primary.opacity(0.55))
                .frame(width: 36, height: 5)
                .frame(width: 44, height: 26)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.grabber")
        .accessibilityLabel("Minimize player")
        .frame(maxWidth: .infinity, alignment: .center)
        .frame(height: 26, alignment: .bottom)
        .opacity(PlayerMorphCoordinator.shared.grabberOpacity)
        .transaction { $0.animation = nil }
    }
}
private extension NowPlayingView {
    private func episodeContext(_ prepared: PreparedSnapshot) -> some View {
        Button {
            onOpenEpisode(prepared.identity.episodeID, true)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("ABOUT THIS EPISODE")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                if let description = prepared.description, !description.isEmpty {
                    FadingEpisodeDescription(notes: description)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.primary)
                } else {
                    Text(transportLabel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.description")
        .accessibilityHint(
            prepared.description?.isEmpty == false
                ? "Opens the episode information with its description expanded."
                : "Opens the episode information."
        )
    }
    private func bottomDock(_ prepared: PreparedSnapshot) -> some View {
        HStack(spacing: 0) {
            airPlayDockControl
            queueDockControl
            moreDockControl(for: prepared.identity.episodeID)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
    private var airPlayDockControl: some View {
        VStack(spacing: 4) {
            AudioRoutePicker()
                .frame(width: 44, height: 28)
            Text("AirPlay")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
    private var queueDockControl: some View {
        Button {
            presentingChapters = false
            presentingQueue.toggle()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(height: 28)
                Text("Up Next")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.queue")
        .accessibilityLabel("Up Next")
    }
    private func moreDockControl(for episodeID: EpisodeID) -> some View {
        Menu {
            moreMenuActions(for: episodeID)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "ellipsis")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .frame(height: 28)
                Text("More")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
            }
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .accessibilityIdentifier("player.more")
        .accessibilityLabel("More")
    }
    @ViewBuilder
    private func moreMenuActions(for episodeID: EpisodeID) -> some View {
        let isPlayed = isPlayed(episodeID)
        Button(isPlayed ? "Mark as Unplayed" : "Mark as Played",
            systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle") {
            setPlayed(episodeID, isPlayed: !isPlayed)
        }
        .accessibilityIdentifier(isPlayed ? "player.markUnplayed" : "player.markPlayed")
        .disabled(pendingPlayedMutations.contains(episodeID))
        Button("Episode Info", systemImage: "info.circle") {
            onOpenEpisode(episodeID, false)
        }
        .accessibilityIdentifier("player.episodeInfo")
        Button("View Podcast", systemImage: "mic") {
            onOpenPodcast(episodeID.feedID)
        }
        .accessibilityIdentifier("player.viewPodcast")
    }
    private func isPlayed(_ episodeID: EpisodeID) -> Bool {
        guard let episode = libraryStore.episode(id: episodeID) else { return false }
        return ProgressRules.isComplete(position: episode.progress, duration: episode.duration)
    }
    private func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool) {
        guard pendingPlayedMutations.insert(episodeID).inserted else { return }
        Task { @MainActor in
            defer { pendingPlayedMutations.remove(episodeID) }
            do {
                try await libraryStore.setPlayed(episodeID, isPlayed: isPlayed)
            } catch {
                markingPlayedFailed = true
            }
        }
    }
    private var transportLabel: String {
        switch player.playback.state {
        case .idle:
            "Idle"
        case .loading:
            "Loading"
        case .playing:
            "Playing"
        case .paused:
            "Paused"
        case .buffering:
            "Buffering"
        case .failed:
            "Unable to play this episode"
        }
    }
    private var speedControl: some View {
        PlaybackSpeedButton(
            player: player,
            dialRate: $dialRate,
            dialOrigin: $dialOrigin,
            dialOffset: $dialOffset,
            spinStage: $spinStage, speedControlHidden: $speedControlHidden,
            menuOpen: $menuOpen,
            onSelect: selectDialRate
        )
    }
    private func selectDialRate(_ rate: Double) {
        guard rate != dialRate else { return }
        dialRate = rate
        customRate = rate
        player.setRate(rate)
    }
    private func sleepMenu(_ prepared: PreparedSnapshot) -> some View {
        Button {
            highlightedSleepOption = selectedSleepOption
            sleepMenuFrames = [:]
            sleepMenuFormed = false
            sleepMenuOpen = true
        } label: {
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                Group {
                    if sleepIsActive {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(0.18))
                            MoonPhase(fullness: sleepFullness(at: timeline.date, prepared: prepared))
                                .fill(Color.primary.opacity(0.72))
                        }
                        .frame(width: 21, height: 21)
                        .animation(.linear(duration: 0.3), value: sleepFullness(at: timeline.date, prepared: prepared))
                    } else {
                        Image(systemName: "moon.fill")
                    }
                }
                .foregroundStyle(sleepIsActive ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.72)))
                .frame(width: 44, height: 44)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.sleepTimer")
        .accessibilityLabel(sleepLabel)
        .anchorPreference(key: SleepMenuAnchorKey.self, value: .bounds) { $0 }
    }

    private func sleepMenuContents(_ prepared: PreparedSnapshot) -> some View {
        let chapterEnd = chapterEnd(for: prepared)
        let shell = LiquidSpeedDialShape(progress: sleepMenuFormed ? 1 : 0)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    sleepMenuCell(.minutes(minutes), height: 48) {
                        Text(minutes == 60 && durationDisplayStyle == .hoursMinutesSeconds ? "1h" : "\(minutes)m")
                    }
                    .frame(width: 77.5)
                    .accessibilityIdentifier("player.sleep.\(minutes)")
                }
            }
            Divider().padding(.horizontal, 12)
            HStack(spacing: 0) {
                if let chapterEnd {
                    sleepMenuCell(.chapter, height: 68, alignment: .leading, horizontalInset: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("End of chapter").font(.subheadline)
                            Text(remainingText(until: chapterEnd))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 155)
                    .accessibilityIdentifier("player.sleep.chapter")
                }
                sleepMenuCell(.episode, height: 68, alignment: .leading, horizontalInset: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("End of episode").font(.subheadline)
                        if let duration = player.playback.duration {
                            Text(remainingText(until: duration))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: chapterEnd == nil ? nil : 155)
                .accessibilityIdentifier("player.sleep.episode")
            }
            .frame(width: 310)
            if sleepIsActive {
                Divider().padding(.horizontal, 12)
                sleepMenuCell(.cancel, height: 44) {
                    Text("Cancel timer")
                        .foregroundStyle(.red)
                }
                .accessibilityIdentifier("player.sleep.cancel")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .frame(width: 310)
        .opacity(sleepMenuFormed ? 1 : 0)
        .animation(.easeOut(duration: 0.14).delay(0.16), value: sleepMenuFormed)
        .background {
            if reduceTransparency {
                shell.fill(Color(uiColor: .systemBackground))
                    .scaleEffect(x: -1)
            } else {
                Color.clear
                    .glassEffect(.regular, in: shell)
                    .scaleEffect(x: -1)
            }
        }
        .mask { shell.scaleEffect(x: -1) }
        .onAppear {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) {
                sleepMenuFormed = true
            }
        }
        .coordinateSpace(name: "sleepMenu")
        .onPreferenceChange(SleepMenuItemFramesKey.self) { sleepMenuFrames = $0 }
        // Drag hit testing uses full button bounds, including space around the labels.
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("sleepMenu"))
                .onChanged { gesture in
                    highlightedSleepOption = sleepMenuOption(at: gesture.location)
                }
                .onEnded { gesture in
                    let option = sleepMenuOption(at: gesture.location)
                    highlightedSleepOption = nil
                    if let option { selectSleepMenuOption(option) }
                }
        )
    }

    private func sleepMenuCell<Content: View>(
        _ option: SleepMenuOption,
        height: CGFloat,
        alignment: Alignment = .center,
        horizontalInset: CGFloat = 0,
        @ViewBuilder content: () -> Content
    ) -> some View {
        Button {
            selectSleepMenuOption(option)
        } label: {
            content()
                .padding(.horizontal, horizontalInset)
                .frame(maxWidth: .infinity, minHeight: height, alignment: alignment)
                .contentShape(Rectangle())
                .background {
                    if highlightedSleepOption == option {
                        RoundedRectangle(cornerRadius: 16)
                            .fill(.tint)
                            .opacity(0.10)
                            .padding(3)
                    }
                }
        }
        .background {
            GeometryReader { geometry in
                Color.clear.preference(
                    key: SleepMenuItemFramesKey.self,
                    value: [option: geometry.frame(in: .named("sleepMenu"))]
                )
            }
        }
    }

    private var selectedSleepOption: SleepMenuOption? {
        switch player.sleepTimer {
        case .inactive: nil
        case let .duration(_, _, total):
            switch total {
            case 900, 1800, 2700, 3600: .minutes(Int(total / 60))
            default: nil
            }
        case .endOfChapter: .chapter
        case .endOfEpisode: .episode
        }
    }

    private func sleepMenuOption(at point: CGPoint) -> SleepMenuOption? {
        sleepMenuFrames.first { $0.value.contains(point) }?.key
    }

    private func selectSleepMenuOption(_ option: SleepMenuOption) {
        switch option {
        case let .minutes(minutes): player.setSleepDuration(TimeInterval(minutes * 60))
        case .chapter: player.setSleepEndOfChapter()
        case .episode: player.setSleepEndOfEpisode()
        case .cancel: player.cancelSleepTimer()
        }
        sleepMenuOpen = false
    }

    private func chapterEnd(for prepared: PreparedSnapshot) -> TimeInterval? {
        SleepChapterBoundary.next(
            in: prepared.chapters,
            after: player.clock.position,
            duration: player.playback.duration
        )
    }

    private func remainingPlaybackTime(until end: TimeInterval) -> TimeInterval {
        max(0, (end - player.clock.position) / player.playback.rate)
    }

    private var durationDisplayStyle: DurationDisplayStyle {
        DurationDisplayStyle(rawValue: durationDisplayStyleRawValue) ?? .hoursMinutesSeconds
    }

    private func sleepTimeLabel(_ remaining: TimeInterval) -> String {
        let minutes = max(0, Int(ceil(remaining / 60)))
        if durationDisplayStyle == .minutes {
            return "\(minutes) min"
        }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest)m" }
        if rest == 0 { return "\(hours)h" }
        return "\(hours)h \(rest)m"
    }

    private func remainingText(until end: TimeInterval) -> String {
        "\(sleepTimeLabel(remainingPlaybackTime(until: end))) left"
    }

    private func sleepFullness(at date: Date, prepared: PreparedSnapshot) -> Double {
        let remaining: TimeInterval?
        let total: TimeInterval?
        switch player.sleepTimer {
        case .inactive: return 1
        case let .duration(deadline, _, initial):
            remaining = max(0, deadline.timeIntervalSince(date))
            total = initial
        case let .endOfChapter(_, end, initial):
            remaining = max(0, end - player.clock.position)
            total = initial
        case let .endOfEpisode(_, initial):
            remaining = player.playback.duration.map { max(0, $0 - player.clock.position) }
            total = initial
        }
        guard let remaining, let total, total > 0 else { return 1 }
        return min(1, max(0, remaining / total))
    }

    private var sleepIsActive: Bool {
        if case .inactive = player.sleepTimer { return false }
        return true
    }

    private var sleepLabel: String {
        switch player.sleepTimer {
        case .inactive: "Sleep timer"
        case .duration: "Sleep timer active"
        case .endOfChapter: "Sleep at end of chapter"
        case .endOfEpisode: "Sleep at end of episode"
        }
    }
}

struct MoonPhase: Shape {
    var fullness: Double

    var animatableData: Double {
        get { fullness }
        set { fullness = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let terminator = 2 * min(1, max(0, fullness)) - 1
        let control = 0.5522847498307936 * radius
        let edge = terminator * radius
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - radius))
        path.addCurve(to: CGPoint(x: center.x + edge, y: center.y),
                      control1: CGPoint(x: center.x + terminator * control, y: center.y - radius),
                      control2: CGPoint(x: center.x + edge, y: center.y - control))
        path.addCurve(to: CGPoint(x: center.x, y: center.y + radius),
                      control1: CGPoint(x: center.x + edge, y: center.y + control),
                      control2: CGPoint(x: center.x + terminator * control, y: center.y + radius))
        path.addCurve(to: CGPoint(x: center.x - radius, y: center.y),
                      control1: CGPoint(x: center.x - control, y: center.y + radius),
                      control2: CGPoint(x: center.x - radius, y: center.y + control))
        path.addCurve(to: CGPoint(x: center.x, y: center.y - radius),
                      control1: CGPoint(x: center.x - radius, y: center.y - control),
                      control2: CGPoint(x: center.x - control, y: center.y - radius))
        path.closeSubpath()
        return path
    }
}

private struct SleepMenuAnchorKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private enum SleepMenuOption: Hashable {
    case minutes(Int)
    case chapter
    case episode
    case cancel
}

private struct SleepMenuItemFramesKey: PreferenceKey {
    static let defaultValue: [SleepMenuOption: CGRect] = [:]

    static func reduce(
        value: inout [SleepMenuOption: CGRect],
        nextValue: () -> [SleepMenuOption: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}
