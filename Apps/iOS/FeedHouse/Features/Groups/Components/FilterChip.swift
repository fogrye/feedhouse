import SwiftUI

/// A group chip on the Up Next bar (Sketch "Filter Chip/Selected", "/Default").
/// A selected chip carries its plan number in a white badge.
struct FilterChip: View, Equatable {
    let title: String
    var count: Int?
    /// 1-based place in the plan, shown in a badge while selected.
    var order: Int?
    var isSelected = false
    var accessibilityIdentifier = "queue.chip"
    let onTap: () -> Void
    /// Long-press opens the Groups sheet; `nil` disables the gesture.
    var onLongPress: (() -> Void)?

    nonisolated static func == (lhs: FilterChip, rhs: FilterChip) -> Bool {
        lhs.title == rhs.title && lhs.count == rhs.count && lhs.order == rhs.order
            && lhs.isSelected == rhs.isSelected
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
            && (lhs.onLongPress == nil) == (rhs.onLongPress == nil)
    }

    var body: some View {
        let badge = isSelected ? order : nil
        HStack(spacing: 6) {
            // Always in the hierarchy and collapsed when unused: the chip keeps one structure, so when it moves to
            // its place in the plan the badge and label travel with the capsule instead of fading in apart from it.
            Text(badge.map(String.init) ?? "")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(AppTheme.primary)
                .frame(width: badge == nil ? 0 : 20, height: 20)
                .background(.white, in: Circle())
                .scaleEffect(badge == nil ? 0.5 : 1)
                .opacity(badge == nil ? 0 : 1)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .lineLimit(1)
            if let count {
                Text("\(count)")
                    .font(.subheadline)
                    .foregroundStyle(isSelected ? Color.white.opacity(0.7) : Color.secondary)
                    .accessibilityHidden(true)
            }
        }
        // 8 + the collapsed badge + 6 puts an unbadged title 14 pt in, as in the design.
        .padding(.leading, 8)
        .padding(.trailing, 14)
        .frame(minHeight: 36)
        .background(
            Capsule().fill(isSelected ? AppTheme.primary : Color(uiColor: .secondarySystemGroupedBackground))
        )
        .contentShape(Capsule())
        // Moving to its place in the plan, the chip changes position, width and badge at once; without a geometry
        // group its label and badge interpolate on their own and slide out of the capsule.
        .geometryGroup()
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

    private var accessibilityLabel: String {
        var parts = [title]
        if let order, isSelected { parts.append("number \(order) in plan") }
        if let count { parts.append("\(count)") }
        return parts.joined(separator: ", ")
    }
}

/// Leads the Up Next bar while a plan is chosen (Sketch "Clear Button"); it clears the plan.
struct ClearPlanButton: View, Equatable {
    var accessibilityIdentifier = "queue.plan.clear"
    let action: () -> Void

    nonisolated static func == (lhs: ClearPlanButton, rhs: ClearPlanButton) -> Bool {
        lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 36, height: 36)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear Play Order")
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Ends the Up Next bar and opens the Groups sheet (Sketch "Shortcut Chip/All Groups"). It navigates rather than
/// filters, so it looks like Library's shortcut pills: accent glyph, no count, never selected.
struct AllGroupsChip: View, Equatable {
    var accessibilityIdentifier = "queue.chip.allGroups"
    let action: () -> Void

    nonisolated static func == (lhs: AllGroupsChip, rhs: AllGroupsChip) -> Bool {
        lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(AppTheme.labelAccent)
                    .frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Text("All groups")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
            .frame(minHeight: 36)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

#if DEBUG
private struct FilterChipPreviewContent: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ClearPlanButton(action: {})
                    FilterChip(title: "Tech News", count: 3, order: 1, isSelected: true, onTap: {})
                    FilterChip(title: "Interviews", count: 2, order: 2, isSelected: true, onTap: {})
                    FilterChip(title: "Comedy", count: 1, onTap: {})
                    AllGroupsChip(action: {})
                }
                .padding(.horizontal)
            }
            HStack(spacing: 8) {
                FilterChip(title: "Tech News", count: 3, onTap: {})
                AllGroupsChip(action: {})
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
