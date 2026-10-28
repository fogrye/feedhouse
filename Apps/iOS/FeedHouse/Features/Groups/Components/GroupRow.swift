import SwiftUI

/// Round pin toggle shared by the group rows (Sketch "Pin Button": 44 pt target, 20 pt glyph).
struct GroupPinButton: View {
    let groupName: String
    let isPinned: Bool
    var accessibilityIdentifier = "group.pin"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(isPinned ? Color.primary : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPinned ? "Unpin \(groupName) from Up Next" : "Pin \(groupName) to Up Next")
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// A group in a list: stacked artwork, name and a caller-supplied subtitle (Sketch "Group Row" family).
/// The row draws its own accessory; selecting it is the caller's action, so a list can push a route or toggle a check.
struct GroupRow: View, Equatable {
    enum Mode: Equatable {
        /// Chevron: tapping opens the group.
        case disclosure
        /// No accessory: the list's edit mode draws the one system drag handle after the pin.
        case reorder
        /// Check circle for pickers such as Add to Group and Manage Podcasts.
        case selectable(isOn: Bool)
    }

    let title: String
    let subtitle: String
    let artworkURLs: [URL?]
    var mode: Mode = .disclosure
    /// `nil` hides the pin button; otherwise it shows the group's "Show on Up Next bar" state.
    var isPinned: Bool?
    var accessibilityIdentifier = "group.row"
    var pinAccessibilityIdentifier = "group.row.pin"
    var onSelect: () -> Void = {}
    var onTogglePin: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: GroupRow, rhs: GroupRow) -> Bool {
        lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.artworkURLs == rhs.artworkURLs
            && lhs.mode == rhs.mode && lhs.isPinned == rhs.isPinned
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
            && lhs.pinAccessibilityIdentifier == rhs.pinAccessibilityIdentifier
    }

    var body: some View {
        HStack(spacing: 0) {
            mainControl
            if let isPinned {
                GroupPinButton(
                    groupName: title,
                    isPinned: isPinned,
                    accessibilityIdentifier: pinAccessibilityIdentifier,
                    action: onTogglePin
                )
            }
            if mode == .disclosure {
                Button(action: onSelect) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 24, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
    }

    @ViewBuilder
    private var mainControl: some View {
        let label = HStack(spacing: 12) {
            GroupArtworkStack(artworkURLs: artworkURLs)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory
        }
        .contentShape(Rectangle())

        if mode == .reorder {
            label
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(accessibilityIdentifier)
        } else {
            Button(action: onSelect) { label }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title), \(subtitle)")
                .accessibilityValue(selectionValue)
                .accessibilityAddTraits(isOn ? [.isSelected] : [])
                .accessibilityIdentifier(accessibilityIdentifier)
        }
    }

    @ViewBuilder
    private var accessory: some View {
        switch mode {
        case .disclosure, .reorder:
            EmptyView()
        case .selectable(let isOn):
            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 24))
                .foregroundStyle(isOn ? AnyShapeStyle(AppTheme.primary) : AnyShapeStyle(.tertiary))
                .accessibilityHidden(true)
        }
    }

    private var isOn: Bool {
        if case .selectable(let isOn) = mode { isOn } else { false }
    }

    private var selectionValue: String {
        if case .selectable(let isOn) = mode { isOn ? "Selected" : "Not selected" } else { "" }
    }
}

/// A group in the Groups sheet (Sketch "Group Row/Play Order/On|Off"): tapping it adds it to or removes it from the plan.
struct GroupPlayOrderRow: View, Equatable {
    let title: String
    /// "3 ep · 2 h 8 m", or "Played everything" for a caught-up group.
    let meta: String
    /// 1-based place in the plan; `nil` is an empty ring.
    let position: Int?
    /// Caught-up rows carry no circle: there is nothing to play, so nothing to order.
    var isCaughtUp = false
    let isPinned: Bool
    var accessibilityIdentifier = "group.playOrder.row"
    var pinAccessibilityIdentifier = "group.playOrder.pin"
    let onToggle: () -> Void
    let onTogglePin: () -> Void

    nonisolated static func == (lhs: GroupPlayOrderRow, rhs: GroupPlayOrderRow) -> Bool {
        lhs.title == rhs.title && lhs.meta == rhs.meta && lhs.position == rhs.position
            && lhs.isCaughtUp == rhs.isCaughtUp && lhs.isPinned == rhs.isPinned
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
            && lhs.pinAccessibilityIdentifier == rhs.pinAccessibilityIdentifier
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 12) {
                    if !isCaughtUp {
                        orderCircle
                    }
                    Text(title)
                        .font(.body)
                        .foregroundStyle(isCaughtUp ? .secondary : .primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(meta)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(position == nil ? [] : [.isSelected])
            .accessibilityIdentifier(accessibilityIdentifier)

            GroupPinButton(
                groupName: title,
                isPinned: isPinned,
                accessibilityIdentifier: pinAccessibilityIdentifier,
                action: onTogglePin
            )
        }
        .padding(.leading, 20)
        .padding(.trailing, 6)
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
    }

    @ViewBuilder
    private var orderCircle: some View {
        if let position {
            Text("\(position)")
                .font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(AppTheme.primary, in: Circle())
        } else {
            Circle()
                .strokeBorder(Color(uiColor: .tertiaryLabel), lineWidth: 1.5)
                .frame(width: 26, height: 26)
        }
    }

    private var accessibilityLabel: String {
        if isCaughtUp { return "\(title), \(meta)" }
        guard let position else { return "\(title), \(meta), not in plan" }
        return "\(title), \(meta), number \(position) in plan"
    }
}

#if DEBUG
private struct GroupRowPreviewContent: View {
    let artwork: URL?

    var body: some View {
        let urls: [URL?] = [artwork, nil, artwork]
        List {
            Section("Group Row") {
                GroupRow(title: "Design & Architecture", subtitle: "3 podcasts · Newest first", artworkURLs: urls)
                GroupRow(
                    title: "Design & Architecture",
                    subtitle: "3 podcasts · Newest first",
                    artworkURLs: urls,
                    isPinned: true
                )
                GroupRow(
                    title: "Design & Architecture",
                    subtitle: "3 podcasts · Newest first",
                    artworkURLs: urls,
                    mode: .reorder,
                    isPinned: false
                )
                GroupRow(
                    title: "Design & Architecture",
                    subtitle: "3 podcasts · Newest first",
                    artworkURLs: urls,
                    mode: .selectable(isOn: true)
                )
                GroupRow(
                    title: "Science",
                    subtitle: "2 podcasts · Oldest first",
                    artworkURLs: urls,
                    mode: .selectable(isOn: false)
                )
            }
            Section("Play order") {
                GroupPlayOrderRow(
                    title: "Tech News", meta: "3 ep · 2 h 8 m", position: 1, isPinned: true,
                    onToggle: {}, onTogglePin: {}
                )
                GroupPlayOrderRow(
                    title: "Science", meta: "5 ep · 3 h 40 m", position: nil, isPinned: false,
                    onToggle: {}, onTogglePin: {}
                )
                GroupPlayOrderRow(
                    title: "Interviews", meta: "Played everything", position: nil, isCaughtUp: true, isPinned: false,
                    onToggle: {}, onTogglePin: {}
                )
            }
        }
    }
}

#Preview("Group rows · light") {
    PreviewHost { context in
        GroupRowPreviewContent(artwork: context.podcast.artworkURL)
    }
}

#Preview("Group rows · dark") {
    PreviewHost { context in
        GroupRowPreviewContent(artwork: context.podcast.artworkURL)
    }
    .preferredColorScheme(.dark)
}

#Preview("Group rows · accessibility size") {
    PreviewHost { context in
        GroupRowPreviewContent(artwork: context.podcast.artworkURL)
            .environment(\.dynamicTypeSize, .accessibility1)
    }
}
#endif
