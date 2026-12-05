import FeedHouseCore
import SwiftUI

enum PlaybackDockTab: Hashable, CaseIterable {
    case home
    case library
    case upNext
    case settings

    var label: String {
        switch self {
        case .home: "Home"
        case .library: "Library"
        case .upNext: "Up Next"
        case .settings: "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .home: "house.fill"
        case .library: "books.vertical.fill"
        case .upNext: "text.line.first.and.arrowtriangle.forward"
        case .settings: "gearshape.fill"
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .home: "dock.tab.home"
        case .library: "dock.tab.library"
        case .upNext: "dock.tab.upNext"
        case .settings: "dock.tab.settings"
        }
    }
}

enum PlaybackDockScrollDirection: Sendable, Equatable {
    case downward
    case top
    /// The listener put a finger on the scroll view, as opposed to it coasting on its own.
    case dragBegan
}

extension EnvironmentValues {
    /// Bottom margin the scroll viewport gives back when the expanded dock collapses (0 while compact).
    @Entry var playbackDockCollapseReduction: CGFloat = 0
    /// Height the dock covers at the bottom of the screen, for overlays that sit just above it.
    @Entry var playbackDockHeight: CGFloat = 0
    /// Hides the dock while a screen shows its own bottom bar, such as Downloads' selection mode.
    @Entry var setPlaybackDockHidden = SetPlaybackDockHiddenAction(viewModel: nil)
    @Entry var selectPlaybackDockTab = SelectPlaybackDockTabAction(viewModel: nil)
}

extension View {
    func playbackDockScrollBehavior(
        onDirection: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void
    ) -> some View {
        modifier(PlaybackDockScrollBehavior(onDirection: onDirection))
    }
}

@MainActor
private struct PlaybackDockScrollBehavior: ViewModifier {
    private static let collapseDistance: CGFloat = 50
    private static let minimumCollapsedScrollRange: CGFloat = 1
    let onDirection: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @Environment(\.playbackDockCollapseReduction) private var collapseReduction
    @State private var downwardDistance: CGFloat = 0
    @State private var isAtTop = true
    @State private var scrollRange: CGFloat = 0

    private struct Metrics: Equatable {
        var offset: CGFloat
        var range: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Metrics.self) { geometry in
                Metrics(
                    offset: geometry.contentOffset.y + geometry.contentInsets.top,
                    range: geometry.contentSize.height + geometry.contentInsets.top
                        + geometry.contentInsets.bottom - geometry.containerSize.height
                )
            } action: { old, new in
                scrollRange = new.range
                let offset = new.offset
                if offset <= 0 {
                    downwardDistance = 0
                    if !isAtTop {
                        onDirection(.top)
                    }
                    isAtTop = true
                    return
                }

                isAtTop = false
                let delta = offset - max(old.offset, 0)
                if delta > 0 {
                    downwardDistance += delta
                    if downwardDistance >= Self.collapseDistance {
                        downwardDistance = 0
                        requestCollapse()
                    }
                } else if delta < 0 {
                    downwardDistance = 0
                }
            }
            .onScrollPhaseChange { old, phase, context in
                if phase == .interacting, old != .interacting {
                    onDirection(.dragBegan)
                }
                if phase == .idle {
                    downwardDistance = 0
                    return
                }
                guard !isAtTop,
                      let velocity = context.velocity, velocity.dy <= -500
                else { return }
                downwardDistance = 0
                requestCollapse()
            }
            .simultaneousGesture(
                DragGesture().onChanged { value in
                    guard !isAtTop, value.velocity.height <= -500 else { return }
                    downwardDistance = 0
                    requestCollapse()
                }
            )
    }

    /// Collapsing shrinks the bottom margin. If the shorter content could no longer scroll, the offset
    /// would clamp to the top, re-expand the dock, regrow the margin and loop, so keep it expanded.
    private func requestCollapse() {
        guard scrollRange - collapseReduction >= Self.minimumCollapsedScrollRange else { return }
        onDirection(.downward)
    }
}

private struct SelectedDockMotion: ViewModifier, Animatable {
    var progress: CGFloat
    let horizontalDistance: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let fraction = min(max(progress, 0), 1)
        let upwardFraction = min(max((fraction - 0.25) / 0.75, 0), 1)
        content.offset(x: horizontalDistance * fraction, y: 2 * (fraction - upwardFraction))
    }
}

private struct SelectedIconAlignment: ViewModifier, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let fraction = min(max(progress, 0), 1)
        let alignment = min(fraction / 0.25, 1)
        content
            .offset(y: -8 * (1 - alignment))
            .scaleEffect(1 + fraction / 17)
    }
}

struct PlaybackDock: View {
    let player: PlayerProxy
    @Binding var selection: PlaybackDockTab
    let isCompact: Bool
    let onExpand: () -> Void
    let onOpen: (PlayerRenderSnapshot) -> Void

    static func contentHeight(isCompact: Bool, hasPlayer: Bool) -> CGFloat {
        if isCompact, hasPlayer {
            return 56
        }
        return 68 + (hasPlayer ? MiniPlayerChromeMetrics.height : 0)
    }

    static let cornerRadius: CGFloat = 26
    /// Vertical centre of the tab row in the expanded dock below the mini player.
    static let expandedTabsCenterY: CGFloat = 92
    static let tabsHeight: CGFloat = 60

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(PlayerMorphCoordinator.self) private var morph
    /// Finger position while dragging across the tabs. A `@GestureState` so it clears when the system cancels
    /// the drag (scene deactivation, another app taking the touch) and `onEnded` never runs. The reset animates
    /// with the selection spring so the capsule glides from the finger to the selected tab.
    @GestureState(resetTransaction: Transaction(animation: PlaybackDock.tabSelectionAnimation))
    private var draggedTabX: CGFloat?
    private static let tabSelectionAnimation = Animation.interactiveSpring(
        response: 0.32,
        dampingFraction: 0.82,
        blendDuration: 0.1
    )
    var body: some View {
        GeometryReader { geometry in
            let width = horizontalSizeClass == .regular
                ? min(370, geometry.size.width - 32)
                : geometry.size.width - 32
            GlassEffectContainer(spacing: 12) {
                if reduceTransparency {
                    dockContent(width: width)
                        .background {
                            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                                .fill(colorScheme == .dark ? Color.black : Color.white)
                        }
                } else {
                    dockContent(width: width)
                        .glassEffect(.regular, in: .rect(cornerRadius: Self.cornerRadius))
                }
            }
            .frame(maxWidth: .infinity)
        }
        .frame(height: Self.contentHeight(isCompact: isCompact, hasPlayer: player.prepared != nil))
    }

    private func dockContent(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            if player.prepared != nil {
                MiniPlayer(
                    player: player,
                    primary: AppTheme.primary,
                    placement: isCompact ? .inline : .expanded,
                    showsBackground: false,
                    onOpen: { snapshot in
                        morph.cacheDockSelection(selection)
                        onOpen(snapshot)
                    }
                )
                .frame(width: isCompact ? width - 76 : width - 24, height: isCompact ? 56 : 58)
                .position(x: isCompact ? (width + 76) / 2 : width / 2, y: isCompact ? 28 : 33)
            }

            navigationTabs
                .frame(width: width, height: isCompact ? 56 : Self.tabsHeight)
                .position(
                    x: width / 2,
                    y: player.prepared == nil ? 34 : isCompact ? 28 : Self.expandedTabsCenterY
                )
                .allowsHitTesting(!isCompact)
                .accessibilityHidden(isCompact)

            if isCompact {
                Button(action: onExpand) {
                    Color.clear
                        .frame(width: 76, height: 56)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("playback.dock.selectedTab")
                .accessibilityLabel("\(selection.label) tab selected")
                .accessibilityAddTraits(.isSelected)
                .position(x: 38, y: 28)
            }
        }
        .frame(
            width: width,
            height: Self.contentHeight(isCompact: isCompact, hasPlayer: player.prepared != nil),
            alignment: .topLeading
        )
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .background { PlayerMorphEndpointProbe(endpoint: .dockSurface) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isCompact ? "playback.dock.compact" : "playback.dock.expanded")
    }

    private var navigationTabs: some View {
        GeometryReader { geometry in
            let tabs = PlaybackDockTab.allCases
            let tabWidth = geometry.size.width / CGFloat(tabs.count)
            let selectedIndex = tabs.firstIndex(of: selection) ?? 0
            let selectedCenter = (CGFloat(selectedIndex) + 0.5) * tabWidth
            let selectedMotion = SelectedDockMotion(
                progress: isCompact ? 1 : 0,
                horizontalDistance: 34 - selectedCenter
            )
            let highlightCenter = min(
                max(draggedTabX ?? selectedCenter, tabWidth / 2),
                geometry.size.width - tabWidth / 2
            )
            let highlightWidth = tabWidth - 16
            let highlightOffset = highlightCenter - highlightWidth / 2
            let compactHighlightOffset = selectedCenter - 55 / 2
            ZStack(alignment: .leading) {
                selectionSurface(
                    Capsule(style: .continuous)
                )
                .frame(width: highlightWidth, height: 50)
                .padding(.leading, highlightOffset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(selectedMotion)
                .opacity(isCompact ? 0 : 1)
                .animation(Self.tabSelectionAnimation, value: selection)

                selectionSurface(
                    Capsule(style: .continuous)
                )
                .frame(width: 55, height: 44)
                .padding(.leading, compactHighlightOffset)
                .modifier(selectedMotion)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(isCompact ? 1 : 0)

                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { tab in
                        tabButton(tab)
                            .opacity(isCompact && tab != selection ? 0 : 1)
                    }
                }
                .modifier(selectedMotion)

            }
            .frame(
                maxHeight: .infinity,
                alignment: player.prepared == nil ? .center : .top
            )
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .updating($draggedTabX) { value, state, _ in
                        if !isCompact {
                            state = value.location.x
                        }
                    }
                    .onEnded { value in
                        if !isCompact {
                            selection = tab(at: value.location.x, width: geometry.size.width)
                        }
                    }
            )
        }
        .frame(height: isCompact ? 56 : 60)
        .padding(.horizontal, 4)
    }

    private func tabButton(_ tab: PlaybackDockTab) -> some View {
        Button(
            action: { selection = tab },
            label: {
                tabLabel(tab)
                    .foregroundStyle(tab == selection ? AppTheme.primary : Color.secondary)
                    .contentShape(Rectangle())
            }
        )
        .buttonStyle(.plain)
        .accessibilityIdentifier(tab.accessibilityIdentifier)
        .accessibilityLabel(tab.label)
        .accessibilityValue(selection == tab ? "Selected" : "")
        .accessibilityAddTraits(selection == tab ? .isSelected : [])
    }

    private func tabLabel(_ tab: PlaybackDockTab) -> some View {
        PlaybackDockTabLabel(tab: tab, isCompact: isCompact)
    }

    private func tab(at xPosition: CGFloat, width: CGFloat) -> PlaybackDockTab {
        let tabs = PlaybackDockTab.allCases
        let tabWidth = width / CGFloat(tabs.count)
        let index = min(max(Int(xPosition / tabWidth), 0), tabs.count - 1)
        return tabs[index]
    }

    private func selectionSurface<S: Shape>(_ shape: S) -> some View {
        Group {
            if reduceTransparency {
                shape.fill(AppTheme.surface)
            } else {
                Color.clear
                    .glassEffect(.regular.tint(AppTheme.surface).interactive(), in: shape)
            }
        }
    }
}

struct PlaybackDockTabLabel: View {
    let tab: PlaybackDockTab
    let isCompact: Bool

    var body: some View {
        ZStack {
            Image(systemName: tab.systemImage)
                .font(.system(size: 17, weight: .semibold))
                .modifier(SelectedIconAlignment(progress: isCompact ? 1 : 0))
            Text(tab.label)
                .font(.caption2)
                .lineLimit(1)
                .offset(y: 12)
                .opacity(isCompact ? 0 : 1)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
    }
}

/// Static stand-ins for the dock's tabs, drawn by the player collapse proxy.
/// They match the resting dock geometry and use a plain fill in place of the
/// live glass selection surface.
struct PlaybackDockCompactSelection: View {
    let tab: PlaybackDockTab

    var body: some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(AppTheme.surface)
                .frame(width: 55, height: 44)
            PlaybackDockTabLabel(tab: tab, isCompact: true)
                .foregroundStyle(AppTheme.primary)
                .frame(width: 55)
        }
        .position(x: 38, y: 28)
    }
}

struct PlaybackDockExpandedTabs: View {
    let selection: PlaybackDockTab

    var body: some View {
        GeometryReader { geometry in
            let tabs = PlaybackDockTab.allCases
            let tabWidth = geometry.size.width / CGFloat(tabs.count)
            let selectedIndex = tabs.firstIndex(of: selection) ?? 0
            let selectedCenter = (CGFloat(selectedIndex) + 0.5) * tabWidth
            let highlightWidth = tabWidth - 16
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(AppTheme.surface)
                    .frame(width: highlightWidth, height: 50)
                    .offset(x: selectedCenter - highlightWidth / 2)
                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { tab in
                        PlaybackDockTabLabel(tab: tab, isCompact: false)
                            .foregroundStyle(tab == selection ? AppTheme.primary : Color.secondary)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(height: PlaybackDock.tabsHeight)
        .padding(.horizontal, 4)
    }
}

#if DEBUG
#Preview("Playback dock · buffering") {
    @Previewable @State var selection = PlaybackDockTab.home
    @Previewable @State var compact = false
    @Previewable @State var opened = false
    PreviewHost(.buffering) { context in
        VStack {
            Toggle("Compact dock", isOn: $compact)
                .padding()
            Spacer()
            PlaybackDock(
                player: context.player,
                selection: $selection,
                isCompact: compact,
                onExpand: { compact = false },
                onOpen: { _ in opened = true }
            )
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .alert("Now Playing", isPresented: $opened) {
            Button("Close", role: .cancel) {}
        }
    }
}
#endif
