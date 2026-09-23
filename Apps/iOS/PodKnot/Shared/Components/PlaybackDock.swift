import PodKnotCore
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
}

enum PlaybackDockScrollDirection: Sendable, Equatable {
    case downward
    case top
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
    let onDirection: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    @State private var lastReportedDragTranslation: CGFloat = 0
    @State private var isAtTop = true
    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top <= 0
            } action: { _, atTop in
                isAtTop = atTop
                if atTop {
                    onDirection(.top)
                }
            }
            .onScrollPhaseChange { _, phase, context in
                guard !isAtTop, phase != .idle,
                      let velocity = context.velocity, velocity.dy <= -12
                else { return }
                onDirection(.downward)
            }
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        let delta = value.translation.height - lastReportedDragTranslation
                        guard abs(delta) >= 12 else { return }
                        lastReportedDragTranslation = value.translation.height
                        if delta < 0, !isAtTop {
                            onDirection(.downward)
                        }
                    }
                    .onEnded { _ in
                        lastReportedDragTranslation = 0
                    }
            )
    }
}

struct PlaybackDock: View {
    let player: PlayerProxy
    let theme: AppTheme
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

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var draggedTabX: CGFloat?
    private static let tabSelectionAnimation = Animation.interactiveSpring(
        response: 0.32,
        dampingFraction: 0.82,
        blendDuration: 0.1
    )
    var body: some View {
        GlassEffectContainer(spacing: 12) {
            if reduceTransparency {
                dockContent
                    .background {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(colorScheme == .dark ? Color.black : Color.white)
                    }
            } else {
                dockContent
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
            }
        }
        .padding(.horizontal, 16)
    }

    private var dockContent: some View {
        Group {
            if isCompact, player.prepared != nil {
                compactLayout
            } else {
                expandedLayout
            }
        }
        .transition(.identity)
        .padding(.top, isCompact ? 0 : 4)
        .padding(.bottom, isCompact ? 0 : 4)
        .animation(.snappy, value: isCompact)
    }

    private var expandedLayout: some View {
        VStack(spacing: 0) {
            if player.prepared != nil {
                MiniPlayer(
                    player: player,
                    primary: theme.primary,
                    placement: .expanded,
                    showsBackground: false,
                    onOpen: onOpen
                )
                .padding(.horizontal, 12)

            }

            navigationTabs
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.dock.expanded")
    }

    private var navigationTabs: some View {
        GeometryReader { geometry in
            let tabs = PlaybackDockTab.allCases
            let tabWidth = geometry.size.width / CGFloat(tabs.count)
            let selectedIndex = tabs.firstIndex(of: selection) ?? 0
            let selectedCenter = (CGFloat(selectedIndex) + 0.5) * tabWidth
            let highlightCenter = min(
                max(draggedTabX ?? selectedCenter, tabWidth / 2),
                geometry.size.width - tabWidth / 2
            )
            let highlightWidth = tabWidth - 16
            let highlightOffset = highlightCenter - highlightWidth / 2

            ZStack(alignment: .leading) {
                selectionSurface(
                    RoundedRectangle(cornerRadius: 23, style: .continuous)
                )
                .frame(width: highlightWidth, height: 50)
                .padding(.leading, highlightOffset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(Self.tabSelectionAnimation, value: selection)

                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { tab in
                        tabButton(tab)
                    }
                }

                HStack(spacing: 0) {
                    ForEach(tabs, id: \.self) { tab in
                        tabLabel(tab)
                    }
                }
                .foregroundStyle(theme.primary)
                .mask(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 23, style: .continuous)
                        .frame(width: highlightWidth, height: 50)
                        .padding(.leading, highlightOffset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .animation(Self.tabSelectionAnimation, value: selection)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .frame(
                maxHeight: .infinity,
                alignment: player.prepared == nil ? .center : .top
            )
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        draggedTabX = value.location.x
                    }
                    .onEnded { value in
                        selection = tab(at: value.location.x, width: geometry.size.width)
                        draggedTabX = nil
                    }
            )
        }
        .frame(height: 60)
        .padding(.horizontal, 4)
    }

    private var compactLayout: some View {
        HStack(spacing: 0) {
            Button(action: onExpand) {
                Image(systemName: selection.systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(theme.primary)
                    .frame(width: 24, height: 24)
                    .frame(width: 55, height: 44)
                    .background {
                        selectionSurface(
                            RoundedRectangle(cornerRadius: 22, style: .continuous)
                        )
                    }
                    .frame(width: 76, height: 56)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("playback.dock.selectedTab")
            .accessibilityLabel("\(selection.label) tab selected")
            .accessibilityAddTraits(.isSelected)
            MiniPlayer(
                player: player,
                primary: theme.primary,
                placement: .inline,
                showsBackground: false,
                onOpen: onOpen
            )
        }
        .frame(width: 370, height: 56)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("playback.dock.compact")
    }

    private func tabButton(_ tab: PlaybackDockTab) -> some View {
        Button(
            action: {
                selection = tab
            },
            label: {
                tabLabel(tab)
                    .foregroundStyle(Color.secondary)
                    .contentShape(Rectangle())
            }
        )
        .buttonStyle(.plain)
        .accessibilityLabel(tab.label)
        .accessibilityValue(selection == tab ? "Selected" : "")
        .accessibilityAddTraits(selection == tab ? .isSelected : [])
    }

    private func tabLabel(_ tab: PlaybackDockTab) -> some View {
        VStack(spacing: 3) {
            Image(systemName: tab.systemImage)
                .font(.body.weight(.semibold))
            Text(tab.label)
                .font(.caption2)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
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
                shape.fill(theme.surface)
            } else {
                Color.clear
                    .glassEffect(.regular.tint(theme.surface).interactive(), in: shape)
            }
        }
    }
}
