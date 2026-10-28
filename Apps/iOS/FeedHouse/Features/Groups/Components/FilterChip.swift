import SwiftUI

/// A chip on the Up Next bar (Sketch "Filter Chip/Selected", "/Default", "/All/Selected", "/More Groups").
/// A selected group chip carries its plan number in a white badge; All has none.
struct FilterChip: View, Equatable {
    enum Style: Equatable {
        /// Group chips and All.
        case standard
        /// The "More groups" chip: accent label, never selected.
        case more
    }

    let title: String
    var count: Int?
    /// 1-based place in the plan, shown in a badge while selected.
    var order: Int?
    var isSelected = false
    var style: Style = .standard
    var accessibilityIdentifier = "queue.chip"
    let onTap: () -> Void
    /// Long-press opens the Groups sheet; `nil` disables the gesture.
    var onLongPress: (() -> Void)?

    nonisolated static func == (lhs: FilterChip, rhs: FilterChip) -> Bool {
        lhs.title == rhs.title && lhs.count == rhs.count && lhs.order == rhs.order
            && lhs.isSelected == rhs.isSelected && lhs.style == rhs.style
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
            && (lhs.onLongPress == nil) == (rhs.onLongPress == nil)
    }

    var body: some View {
        HStack(spacing: 6) {
            if isSelected, let order {
                Text("\(order)")
                    .font(.system(size: 12, weight: .bold).monospacedDigit())
                    .foregroundStyle(AppTheme.primary)
                    .frame(width: 20, height: 20)
                    .background(.white, in: Circle())
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.subheadline.weight(isSelected || style == .more ? .semibold : .medium))
                .foregroundStyle(labelStyle)
                .lineLimit(1)
            if let count {
                Text("\(count)")
                    .font(.subheadline)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.7) : Color.secondary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, isSelected && order != nil ? 8 : 14)
        .padding(.trailing, 14)
        .frame(minHeight: 36)
        .background(
            Capsule().fill(isSelected ? AppTheme.primary : Color(uiColor: .secondarySystemGroupedBackground))
        )
        .contentShape(Capsule())
        .onTapGesture(perform: onTap)
        .onLongPressGesture {
            onLongPress?()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction(.default, onTap)
        .accessibilityAction(named: "Open Groups") { onLongPress?() }
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var labelStyle: AnyShapeStyle {
        if isSelected { return AnyShapeStyle(Color.white) }
        return style == .more ? AnyShapeStyle(AppTheme.labelAccent) : AnyShapeStyle(Color.primary)
    }

    private var accessibilityLabel: String {
        var parts = [title]
        if let order, isSelected { parts.append("number \(order) in plan") }
        if let count { parts.append("\(count)") }
        return parts.joined(separator: ", ")
    }
}

/// Fixed leading button on the Up Next bar that opens the Groups sheet (Sketch "Groups Button", "/Badge").
/// The badge counts the groups in the plan and disappears at zero.
struct GroupsButton: View, Equatable {
    var planCount = 0
    var accessibilityIdentifier = "queue.groups.button"
    let action: () -> Void

    nonisolated static func == (lhs: GroupsButton, rhs: GroupsButton) -> Bool {
        lhs.planCount == rhs.planCount && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 36, height: 36)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                .overlay(alignment: .topTrailing) {
                    if planCount > 0 {
                        Text("\(min(planCount, 99))")
                            .font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(AppTheme.primary, in: Capsule())
                            .overlay(Capsule().strokeBorder(Color(uiColor: .systemGroupedBackground), lineWidth: 1.5))
                            .offset(x: 4, y: -4)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Groups")
        .accessibilityValue(planCount > 0 ? "\(planCount) in plan" : "")
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

#if DEBUG
private struct FilterChipPreviewContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    GroupsButton(planCount: 2, action: {})
                    FilterChip(title: "All", isSelected: true, onTap: {})
                    FilterChip(title: "Tech News", count: 3, order: 1, isSelected: true, onTap: {})
                    FilterChip(title: "Comedy", count: 1, onTap: {})
                    FilterChip(title: "More groups", count: 3, style: .more, onTap: {})
                }
                .padding(.horizontal)
            }
            HStack(spacing: 8) {
                GroupsButton(action: {})
                FilterChip(title: "All", count: 9, onTap: {})
            }
            .padding(.horizontal)
        }
        .padding(.vertical)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

#Preview("Filter chips · light") {
    FilterChipPreviewContent()
}

#Preview("Filter chips · dark") {
    FilterChipPreviewContent()
        .preferredColorScheme(.dark)
}

#Preview("Filter chips · accessibility size") {
    FilterChipPreviewContent()
        .environment(\.dynamicTypeSize, .accessibility1)
}
#endif
