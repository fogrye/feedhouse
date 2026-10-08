import FeedHouseCore
import SwiftUI
import UIKit
struct NowPlayingView: View {
    let player: PlayerProxy
    let onMinimize: () -> Void
    let onOpenEpisode: (EpisodeID, Bool) -> Void
    let onOpenPodcast: (FeedID) -> Void
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(PlayerMorphCoordinator.self) private var morph
    @Environment(EpisodeActions.self) private var episodeActions
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var viewModel = NowPlayingViewModel()
    @AppStorage(PlaybackPreferences.customRateKey) private var customRate = 0.0
    @AppStorage(DurationDisplayStyle.storageKey)
    private var durationDisplayStyleRawValue = DurationDisplayStyle.hoursMinutesSeconds.rawValue
    @State private var dialRate: Double?
    @State private var dialOrigin = 1.0
    @State private var dialOffset: CGFloat = 0
    @State private var spinStage = 0
    @State private var menuOpen = false
    @State private var speedControlHidden = false
    @State private var sleepMenuOpen = false
    /// Stays true while the closed menu animates away.
    @State private var sleepMenuShown = false
    @State private var sleepMenuFormed = false
    @State private var sleepMenuUnmount: Task<Void, Never>?
    /// Whether the menu offers Cancel, held while it closes so a new timer doesn't reshape it.
    @State private var sleepMenuShowsCancel = false
    @State private var highlightedSleepOption: SleepMenuOption?
    @State private var sleepMenuFrames: [SleepMenuOption: CGRect] = [:]
    @State private var normalArtworkFrame: CGRect = .zero
    /// The prepared episode's show notes, read when it changes: the library in memory leaves them out.
    @State private var notes: (episodeID: EpisodeID, text: String)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let grabberHeight: CGFloat = 26
    private static let sleepMoonSide: CGFloat = 44
    private nonisolated static let contentSpace = "nowPlaying.content"
    var body: some View {
        GeometryReader { viewport in
            Group {
                if let prepared = player.prepared {
                    playerView(prepared, in: viewport.size)
                } else {
                    Color.clear
                }
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
        }
        .ignoresSafeArea()
        .onChange(of: player.prepared?.identity) { _, _ in
            if viewModel.panel == .chapters { viewModel.closePanel() }
        }
        .interactiveDismissDisabled()
        .alert("Couldn’t Update Episode Status", isPresented: $viewModel.markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }
}
extension NowPlayingView {
    /// The panel header shows 56 pt artwork; the resting player artwork is large enough to cap.
    static func artworkCornerRadius(expanded: Bool) -> CGFloat {
        ArtworkView.cornerRadius(for: expanded ? PlayerPanelHeader.artworkSide : .infinity)
    }
}

private extension NowPlayingView {
    private func playerView(_ prepared: PreparedSnapshot, in viewport: CGSize) -> some View {
        let safeArea = morph.fullscreenSafeAreaInsets
        let contentWidth = max(0, viewport.width - safeArea.leading - safeArea.trailing)
        let panel = resolvedPanel(for: prepared)
        return ZStack {
            Color.clear
                .frame(width: viewport.width, height: viewport.height)
                .allowsHitTesting(false)
                .accessibilityIdentifier("player.nowPlaying")
            ambient(for: prepared)
            // Switching to a list panel keeps one artwork and one footer in the
            // tree: the artwork flies to the panel header, the description
            // slides under the controls, and only list content is inserted, so
            // an interrupted toggle retargets instead of duplicating views.
            VStack(spacing: 0) {
                minimizeControl
                    .frame(height: Self.grabberHeight)
                if let panel {
                    panelHeader(prepared, panel: panel)
                        .frame(width: contentWidth)
                        .transition(.playerPanelFade(offsetY: 40))
                }
                // One persistent region between header and footer: its edges
                // animate with the layout, so content entering or leaving is
                // clipped to it instead of spilling over the moving footer.
                ZStack(alignment: .top) {
                    if let panel {
                        VStack(spacing: 0) {
                            panelList(prepared, panel: panel, width: contentWidth)
                            expandedListBoundary(width: contentWidth)
                        }
                        .transition(.playerPanelFade(offsetY: 24))
                    } else {
                        playbackMode(prepared)
                            .frame(width: contentWidth)
                            .frame(maxHeight: .infinity)
                            .transition(.playerPanelFade(offsetY: -40))
                    }
                }
                .frame(width: contentWidth)
                .frame(maxHeight: .infinity)
                .clipped()
                playbackFooter(prepared, width: contentWidth, expanded: panel != nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .overlay(alignment: .topLeading) {
                floatingArtwork(prepared, expanded: panel != nil)
            }
            .coordinateSpace(.named(Self.contentSpace))
            // The content opts out of implicit animation below; panel changes
            // alone animate, with a spring so reversals keep their velocity.
            .animation(panelAnimation, value: panel)
            .onChange(of: panel != nil, initial: true) { _, expanded in
                morph.expandedArtworkCornerRadius = Self.artworkCornerRadius(expanded: expanded)
            }
            .padding(safeArea)
            .frame(width: viewport.width, height: viewport.height)
            .opacity(morph.chromeVisible ? 1 : 0)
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
                if sleepMenuShown, let anchor {
                    let icon = geometry[anchor]
                    ZStack(alignment: .bottomTrailing) {
                        if sleepMenuOpen {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture(perform: closeSleepMenu)
                        }
                        sleepMenuContents(prepared)
                            .offset(x: icon.maxX - viewport.width, y: icon.maxY - viewport.height)
                            // Closing, it's only an animation: touches pass through to the controls.
                            .allowsHitTesting(sleepMenuOpen)
                    }
                    // Without the tap-catcher the stack shrinks to the menu; keep it pinned.
                    .frame(width: viewport.width, height: viewport.height, alignment: .bottomTrailing)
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
            artworkSlot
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
            artworkSlot
                .frame(width: 96, height: 96)
            titleBlock(prepared)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
        .frame(minWidth: 0, maxWidth: .infinity)
    }
    /// Reserves the artwork's place in the playback layout; the persistent
    /// `floatingArtwork` is drawn at the measured frame.
    private var artworkSlot: some View {
        Color.clear
            .background {
                PlayerMorphEndpointProbe(endpoint: .expandedArtwork)
            }
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(Self.contentSpace))
            } action: { frame in
                // While a panel opens, the outgoing layout is squeezed and slides
                // away; keep the resting frame so collapsing heads straight back.
                // Corrections that land mid-collapse retarget the spring.
                guard viewModel.panel == nil, frame != normalArtworkFrame else { return }
                // Mid-morph the artwork is hidden behind the morph proxy; it
                // must already rest at the slot when revealed.
                if normalArtworkFrame.isEmpty || morph.isMorphing {
                    normalArtworkFrame = frame
                } else {
                    withAnimation(panelAnimation) { normalArtworkFrame = frame }
                }
            }
    }
    private func floatingArtwork(_ prepared: PreparedSnapshot, expanded: Bool) -> some View {
        let frame = expanded
            ? PlayerPanelHeader.artworkFrame(below: Self.grabberHeight)
            : normalArtworkFrame
        return PreparedArtworkView(
            prepared: prepared,
            cornerRadius: Self.artworkCornerRadius(expanded: expanded)
        )
            .shadow(
                color: .black.opacity(expanded ? 0 : 0.18),
                radius: expanded ? 0 : 18,
                y: expanded ? 0 : 10
            )
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            .opacity(morph.realArtworkVisible && !frame.isEmpty ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(expanded)
    }
    private var panelAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.88)
    }
    private func resolvedPanel(for prepared: PreparedSnapshot) -> PlayerPanel? {
        switch viewModel.panel {
        case .queue:
            .queue
        case .chapters where panelChapters(for: prepared) != nil:
            .chapters
        case .chapters, nil:
            nil
        }
    }
    private func panelChapters(for prepared: PreparedSnapshot) -> [Chapter]? {
        guard player.playback.identity == prepared.identity else { return nil }
        return PlaybackProgressView.availableChapters(prepared.chapters, duration: player.playback.duration)
    }
    private func panelHeader(_ prepared: PreparedSnapshot, panel: PlayerPanel) -> some View {
        PlayerPanelHeader(
            prepared: prepared,
            closeIdentifier: panel == .queue ? "queue.close" : "chapters.close",
            closeLabel: panel == .queue ? "Close Up Next" : "Close Chapters",
            markerIdentifier: panel == .queue ? "queue.current" : nil,
            onCollapse: { viewModel.closePanel() }
        )
    }
    @ViewBuilder
    private func panelList(_ prepared: PreparedSnapshot, panel: PlayerPanel, width: CGFloat) -> some View {
        switch panel {
        case .queue:
            PlayerQueueView(
                player: player,
                onOpenEpisode: onOpenEpisode,
                onOpenPodcast: onOpenPodcast
            )
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .transition(.playerPanelFade(offsetY: 24))
        case .chapters:
            if let chapters = panelChapters(for: prepared) {
                PlayerChaptersView(
                    player: player,
                    prepared: prepared,
                    chapters: chapters,
                    onCollapse: { viewModel.closePanel() }
                )
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .transition(.playerPanelFade(offsetY: 24))
            }
        }
    }
    private func titleBlock(_ prepared: PreparedSnapshot) -> some View {
        PlayerTitleBlock(
            prepared: prepared,
            onOpenEpisode: onOpenEpisode,
            onOpenPodcast: onOpenPodcast
        )
    }
    private func playbackFooter(_ prepared: PreparedSnapshot, width: CGFloat, expanded: Bool) -> some View {
        let sectionWidth = max(0, width - 32)
        return VStack(spacing: 0) {
            playbackProgress(prepared, width: sectionWidth, showsChapterHeading: !expanded)
            // With a panel open the description keeps its size but its frame
            // collapses from the top, so it slides down under the controls.
            episodeContext(prepared)
                .frame(width: sectionWidth, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: expanded ? 0 : nil, alignment: .top)
                .clipped()
                .animation(expanded ? PlayerPanelFade.out : PlayerPanelFade.in) {
                    $0.opacity(expanded ? 0 : 1)
                }
                .allowsHitTesting(!expanded)
                .accessibilityHidden(expanded)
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
            viewModel.showChapters(ifCurrent: prepared.identity, on: player)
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
        PlayerAmbient(palette: prepared.palette)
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
        .opacity(morph.grabberOpacity)
        .transaction { $0.animation = nil }
    }
}
private extension NowPlayingView {
    private func episodeContext(_ prepared: PreparedSnapshot) -> some View {
        let episodeID = prepared.identity.episodeID
        let description = notes?.episodeID == episodeID ? notes?.text : nil
        return Button {
            onOpenEpisode(prepared.identity.episodeID, true)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text("ABOUT THIS EPISODE")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                if let description, !description.isEmpty {
                    FadingEpisodeDescription(notes: description)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(.primary)
                } else {
                    Text(viewModel.transportLabel(for: player))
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
            description?.isEmpty == false
                ? "Opens the episode information with its description expanded."
                : "Opens the episode information."
        )
        .task(id: episodeID) {
            let text = await libraryStore.episodeNotes(id: episodeID)
            notes = text.map { (episodeID, $0) }
        }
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
                .foregroundStyle(Color(uiColor: .secondaryLabel))
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
    private var queueDockControl: some View {
        Button {
            viewModel.toggleQueue()
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(.primary)
                    .frame(height: 28)
                Text("Up Next")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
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
                    .foregroundStyle(.primary)
                    .frame(height: 28)
                Text("More")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
            }
            .frame(maxWidth: .infinity, minHeight: 56)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("player.more")
        .accessibilityLabel("More")
    }
    @ViewBuilder
    private func moreMenuActions(for episodeID: EpisodeID) -> some View {
        let isPlayed = viewModel.isPlayed(episodeID, in: libraryStore)
        Button(isPlayed ? "Mark as Unplayed" : "Mark as Played",
            systemImage: isPlayed ? "arrow.counterclockwise" : "checkmark.circle") {
            viewModel.setPlayed(episodeID, isPlayed: !isPlayed, actions: episodeActions)
        }
        .accessibilityIdentifier(isPlayed ? "player.markUnplayed" : "player.markPlayed")
        .disabled(episodeActions.pendingPlayedMutations.contains(episodeID))
        Button("Episode Info", systemImage: "info.circle") {
            onOpenEpisode(episodeID, false)
        }
        .accessibilityIdentifier("player.episodeInfo")
        Button("View Podcast", systemImage: "mic") {
            onOpenPodcast(episodeID.feedID)
        }
        .accessibilityIdentifier("player.viewPodcast")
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
        Button(action: openSleepMenu) {
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                Group {
                    if sleepIsActive {
                        ZStack {
                            Circle()
                                .fill(AppTheme.glyphAccent.opacity(0.18))
                            MoonPhase(fullness: sleepFullness(at: timeline.date, prepared: prepared))
                                .fill(AppTheme.glyphAccent)
                        }
                        .frame(width: 21, height: 21)
                        .animation(.linear(duration: 0.3), value: sleepFullness(at: timeline.date, prepared: prepared))
                    } else {
                        Image(systemName: "moon.fill")
                    }
                }
                .foregroundStyle(.primary)
                .frame(width: Self.sleepMoonSide, height: Self.sleepMoonSide)
            }
            .modifier(SleepMoonMotion(open: sleepMenuOpen, reduceMotion: reduceMotion))
            // Stays tappable while faded, so the menu can be reopened as it closes.
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Like a system menu, it opens on touch-down, and the same touch can slide onto an option
        // and lift to pick it. The action covers VoiceOver and keyboards.
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    openSleepMenu()
                    highlightedSleepOption = sleepMenuOption(fromMoon: gesture.location) ?? selectedSleepOption
                }
                .onEnded { gesture in
                    if let option = sleepMenuOption(fromMoon: gesture.location) {
                        selectSleepMenuOption(option)
                    } else {
                        highlightedSleepOption = selectedSleepOption
                    }
                }
        )
        .accessibilityIdentifier("player.sleepTimer")
        .accessibilityLabel(sleepLabel)
        .anchorPreference(key: SleepMenuAnchorKey.self, value: .bounds) { $0 }
    }

    private func openSleepMenu() {
        guard !sleepMenuOpen else { return }
        sleepMenuUnmount?.cancel()
        highlightedSleepOption = selectedSleepOption
        sleepMenuShowsCancel = sleepIsActive
        // Reopened while still closing, it turns around; otherwise `onAppear` starts it.
        if sleepMenuShown { sleepMenuFormed = true }
        sleepMenuShown = true
        sleepMenuOpen = true
    }

    private func closeSleepMenu() {
        sleepMenuOpen = false
        sleepMenuFormed = false
        sleepMenuUnmount?.cancel()
        sleepMenuUnmount = Task {
            // The close keyframes run 0.2 s.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            sleepMenuShown = false
            sleepMenuFrames = [:]
        }
    }

    private func sleepMenuContents(_ prepared: PreparedSnapshot) -> some View {
        let chapterEnd = chapterEnd(for: prepared)
        let reduceTransparency = reduceTransparency
        let reduceMotion = reduceMotion
        let opening = sleepMenuFormed
        let opaqueFill = Color(uiColor: .systemBackground)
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
            if sleepMenuShowsCancel {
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
        // Cell frames and drag locations share this space inside the growth
        // transform, so a drag that starts while the menu grows hits the right cell.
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
        .keyframeAnimator(initialValue: SleepMenuMorph(formed: reduceMotion), trigger: sleepMenuFormed) { menu, morph in
            let shell = SleepMenuShape(width: morph.width, height: morph.height, corners: morph.corners)
            menu
                .modifier(SleepMenuContentFit(width: morph.width, height: morph.height, corners: morph.corners))
                .blur(radius: morph.blur)
                .opacity(morph.contentOpacity)
                .background {
                    if reduceTransparency {
                        shell.fill(opaqueFill)
                    } else {
                        // Frosted glass that clears into a lens as it collapses.
                        ZStack {
                            Color.clear.glassEffect(.clear, in: shell)
                                .opacity(1 - morph.frost)
                            Color.clear.glassEffect(.regular, in: shell)
                                .opacity(morph.frost)
                        }
                    }
                }
                .mask { shell }
                .shadow(color: .black.opacity(0.1), radius: 18, y: 10)
                .opacity(morph.opacity)
                .offset(y: morph.lift)
        } keyframes: { start in
            // Fitted to the iOS 27 system menu, recorded frame by frame.
            // Opening: height leads, width follows with a small overshoot, the platter grows as a
            // near-ellipse whose corners tighten once it's nearly full size, it rides up past its
            // place and settles, and the content comes into focus.
            // Closing: the platter lifts 10 pt and bulges, sheds its frost, and collapses into a
            // clear blob over the moon that fades by 200 ms; the content holds for 40 ms, then
            // blurs away by 120 ms.
            // With Reduce Motion it only fades. Every track has both directions, so a reversal
            // mid-way picks up from wherever the other left off.
            KeyframeTrack(\.width) {
                if opening {
                    SpringKeyframe(1, spring: Spring(response: 0.28, dampingRatio: 0.75))
                } else if reduceMotion {
                    LinearKeyframe(start.width, duration: 0.2)
                } else {
                    LinearKeyframe(0.92, duration: 0.05, timingCurve: .easeIn)
                    LinearKeyframe(0.65, duration: 0.033)
                    LinearKeyframe(0.39, duration: 0.05, timingCurve: .easeOut)
                }
            }
            KeyframeTrack(\.height) {
                if opening {
                    SpringKeyframe(1, spring: Spring(response: 0.2, dampingRatio: 0.85))
                } else if reduceMotion {
                    LinearKeyframe(start.height, duration: 0.2)
                } else {
                    LinearKeyframe(1.08, duration: 0.067, timingCurve: .easeOut)
                    LinearKeyframe(0.55, duration: 0.033)
                    LinearKeyframe(0.49, duration: 0.033)
                }
            }
            KeyframeTrack(\.corners) {
                if opening {
                    LinearKeyframe(start.corners, duration: 0.1)
                    SpringKeyframe(1, spring: Spring(response: 0.18, dampingRatio: 1))
                } else if reduceMotion {
                    LinearKeyframe(start.corners, duration: 0.2)
                } else {
                    // Held until the content is gone, so no highlight is clipped.
                    LinearKeyframe(start.corners, duration: 0.12)
                    LinearKeyframe(0, duration: 0.04)
                }
            }
            KeyframeTrack(\.lift) {
                if opening {
                    SpringKeyframe(reduceMotion ? 0 : -22, duration: 0.1, spring: Spring(response: 0.15, dampingRatio: 1))
                    SpringKeyframe(0, spring: Spring(response: 0.27, dampingRatio: 0.8))
                } else {
                    LinearKeyframe(reduceMotion ? 0 : -10, duration: 0.03, timingCurve: .easeOut)
                }
            }
            KeyframeTrack(\.blur) {
                if opening {
                    LinearKeyframe(0, duration: 0.14, timingCurve: .easeIn)
                } else {
                    LinearKeyframe(reduceMotion ? 0 : 8, duration: 0.1, timingCurve: .easeIn)
                }
            }
            KeyframeTrack(\.frost) {
                if opening {
                    LinearKeyframe(1, duration: 0.05)
                } else if reduceMotion {
                    LinearKeyframe(start.frost, duration: 0.2)
                } else {
                    LinearKeyframe(start.frost, duration: 0.05)
                    LinearKeyframe(0, duration: 0.05, timingCurve: .easeIn)
                }
            }
            KeyframeTrack(\.contentOpacity) {
                if opening || reduceMotion {
                    LinearKeyframe(1, duration: 0.1, timingCurve: .easeOut)
                } else {
                    LinearKeyframe(start.contentOpacity, duration: 0.04)
                    LinearKeyframe(0, duration: 0.08, timingCurve: .easeIn)
                }
            }
            KeyframeTrack(\.opacity) {
                if opening {
                    LinearKeyframe(1, duration: reduceMotion ? 0.2 : 0.1, timingCurve: .easeOut)
                } else if reduceMotion {
                    LinearKeyframe(0, duration: 0.2, timingCurve: .easeOut)
                } else {
                    LinearKeyframe(start.opacity, duration: 0.067)
                    LinearKeyframe(0, duration: 0.133, timingCurve: .easeOut)
                }
            }
        }
        .onAppear { sleepMenuFormed = sleepMenuOpen }
        // Every insertion plays, including one where the player rebuilds while the menu stays open.
        .onDisappear { sleepMenuFormed = false }
        .onChange(of: sleepIsActive) { _, active in
            if sleepMenuOpen { sleepMenuShowsCancel = active }
        }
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
                        // Concentric with the menu's 26 pt corners from the 3 pt inset, so tall
                        // cells aren't rounder than the menu; short ones cap at a capsule.
                        RoundedRectangle(cornerRadius: 23, style: .continuous)
                            .fill(AppTheme.softFill)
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

    /// The option under a touch that began on the moon, once it has left the moon: lifting on
    /// the moon itself leaves the menu open. The menu's bottom-trailing corner sits on the
    /// moon's, which maps the point across.
    /// ponytail: maps onto the formed menu, so a slide in the first ~0.25 s, while it still
    /// grows, hits where the cells are headed.
    private func sleepMenuOption(fromMoon location: CGPoint) -> SleepMenuOption? {
        let side = Self.sleepMoonSide
        guard !CGRect(x: 0, y: 0, width: side, height: side).contains(location) else { return nil }
        let menu = sleepMenuFrames.values.reduce(CGRect.null) { $0.union($1) }
        guard !menu.isNull else { return nil }
        return sleepMenuOption(at: CGPoint(x: location.x - side + menu.maxX, y: location.y - side + menu.maxY))
    }

    private func selectSleepMenuOption(_ option: SleepMenuOption) {
        switch option {
        case let .minutes(minutes): player.setSleepDuration(TimeInterval(minutes * 60))
        case .chapter: player.setSleepEndOfChapter()
        case .episode: player.setSleepEndOfEpisode()
        case .cancel: player.cancelSleepTimer()
        }
        closeSleepMenu()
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

/// The moon as a system menu's source: it rises into the opening glass and fades, and once
/// the glass has collapsed it fades back in, growing from 77% while it settles up into place.
/// With Reduce Motion it only fades.
private struct SleepMoonMotion: ViewModifier {
    let open: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let open = open
        let reduceMotion = reduceMotion
        content.keyframeAnimator(initialValue: Pose(), trigger: open) { moon, pose in
            moon
                .scaleEffect(pose.scale)
                .offset(x: pose.x, y: pose.y)
                .opacity(pose.opacity)
        } keyframes: { _ in
            KeyframeTrack(\.x) {
                if open {
                    LinearKeyframe(reduceMotion ? 0 : -2.5, duration: 0.05)
                } else {
                    MoveKeyframe(0)
                }
            }
            KeyframeTrack(\.y) {
                if open {
                    LinearKeyframe(reduceMotion ? 0 : -8, duration: 0.05)
                } else {
                    MoveKeyframe(reduceMotion ? 0 : 6)
                    LinearKeyframe(reduceMotion ? 0 : 6, duration: 0.09)
                    SpringKeyframe(0, spring: Spring(response: 0.45, dampingRatio: 1))
                }
            }
            KeyframeTrack(\.scale) {
                if open {
                    LinearKeyframe(1, duration: 0.05)
                } else {
                    MoveKeyframe(reduceMotion ? 1 : 0.77)
                    LinearKeyframe(reduceMotion ? 1 : 0.77, duration: 0.09)
                    SpringKeyframe(1, spring: Spring(response: 0.15, dampingRatio: 1))
                }
            }
            KeyframeTrack(\.opacity) {
                if open {
                    LinearKeyframe(0, duration: 0.05)
                } else {
                    MoveKeyframe(0)
                    LinearKeyframe(0, duration: reduceMotion ? 0.05 : 0.09)
                    LinearKeyframe(1, duration: 0.17, timingCurve: .easeOut)
                }
            }
        }
    }

    struct Pose {
        var x = 0.0
        var y = 0.0
        var scale = 1.0
        var opacity = 1.0
    }
}

/// The sleep menu's opening, from the 44 pt moon button (0) to the full menu (1).
private struct SleepMenuMorph {
    var width: Double
    var height: Double
    /// 0 grows as a near-ellipse, 1 is the resting corners.
    var corners: Double
    var lift = 0.0
    var blur: Double
    /// The glass's frosting; it clears into a lens only while closing.
    var frost = 1.0
    var contentOpacity = 1.0
    /// The whole menu: glass, shadow and content.
    var opacity = 0.0

    /// Reduce Motion starts the platter formed and in focus, so the menu only fades in.
    init(formed: Bool) {
        width = formed ? 1 : 0
        height = formed ? 1 : 0
        corners = formed ? 1 : 0
        blur = formed ? 0 : 6
    }
}

/// The menu's platter, grown out of the moon button at its bottom-trailing corner.
private struct SleepMenuShape: Shape {
    let width: Double
    let height: Double
    let corners: Double

    func path(in rect: CGRect) -> Path {
        let bounds = Self.platter(in: rect.size, width: width, height: height)
        // Elliptical corners spanning 85% of each half side, as the system menu
        // measures mid-growth, tightening to the resting 26 pt.
        let corner = CGSize(
            width: 26 + (0.85 * bounds.width / 2 - 26) * (1 - corners),
            height: 26 + (0.85 * bounds.height / 2 - 26) * (1 - corners)
        )
        return Path(roundedRect: bounds, cornerSize: corner)
    }

    static func platter(in size: CGSize, width: Double, height: Double) -> CGRect {
        let platter = CGSize(width: 44 + (size.width - 44) * width, height: 44 + (size.height - 44) * height)
        return CGRect(origin: CGPoint(x: size.width - platter.width, y: size.height - platter.height), size: platter)
    }
}

/// Keeps the menu's content centered inside the growing platter, inset while its
/// corners are near-elliptical, so no cell's highlight is ever clipped.
private struct SleepMenuContentFit: GeometryEffect {
    let width: Double
    let height: Double
    let corners: Double

    func effectValue(size: CGSize) -> ProjectionTransform {
        let platter = SleepMenuShape.platter(in: size, width: width, height: height)
        let scale = min(1, platter.width / size.width, platter.height / size.height) * (0.8 + 0.2 * corners)
        return ProjectionTransform(
            CGAffineTransform(
                translationX: platter.midX - scale * size.width / 2,
                y: platter.midY - scale * size.height / 2
            )
            .scaledBy(x: scale, y: scale)
        )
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

#if DEBUG
#Preview("Now Playing") {
    PreviewHost { context in
        NowPlayingView(
            player: context.player,
            onMinimize: {},
            onOpenEpisode: { _, _ in },
            onOpenPodcast: { _ in }
        )
    }
}
#endif

/// Panel content moves with the panel spring, but outgoing views fade out
/// quickly and incoming ones fade in late, so the two barely overlap mid-flight.
enum PlayerPanelFade {
    static let out = Animation.easeIn(duration: 0.1)
    static let `in` = Animation.easeOut(duration: 0.18).delay(0.22)
}

extension AnyTransition {
    static func playerPanelFade(offsetY: CGFloat = 0) -> AnyTransition {
        .asymmetric(
            insertion: AnyTransition.opacity.animation(PlayerPanelFade.in)
                .combined(with: .offset(y: offsetY)),
            removal: AnyTransition.opacity.animation(PlayerPanelFade.out)
                .combined(with: .offset(y: offsetY))
        )
    }
}
