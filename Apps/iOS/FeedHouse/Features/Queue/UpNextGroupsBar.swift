import SwiftUI

/// What the Up Next bar shows; small and `Equatable`, so the bar redraws only when a chip changes.
struct UpNextGroupsBarModel: Equatable {
    struct Chip: Equatable, Identifiable {
        let id: UUID
        let title: String
        let count: Int
        /// 1-based place in the plan; `nil` for a group that isn't in it.
        let order: Int?
        let isSelected: Bool
    }

    /// A plan is chosen: ✕ leads the row and clears it.
    var hasPlan: Bool
    /// Plan groups in plan order, then pinned groups that aren't in the plan. The rest are behind All groups.
    var chips: [Chip]
}

/// The row under the Up Next title (Sketch "Filter Bar"): one scroll with nothing pinned. ✕ leads it while a plan is
/// chosen, then the group chips, then All groups, which opens the Groups sheet.
struct UpNextGroupsBar: View, Equatable {
    let model: UpNextGroupsBarModel
    let onClear: () -> Void
    let onToggle: (UUID) -> Void
    let onOpenSheet: () -> Void

    nonisolated static func == (lhs: UpNextGroupsBar, rhs: UpNextGroupsBar) -> Bool {
        lhs.model == rhs.model
    }

    /// The chip just tapped: the bar keeps it in view as it moves to its place in the plan.
    @State private var followedChip: UUID?
    /// The chip last tapped draws above the others, so it doesn't slide under the chips it passes.
    @State private var raisedChip: UUID?

    /// Scroll target at the very start of the row; it and the spacing after it make the 16 pt leading margin.
    private static let leadingEdge = "queue.bar.leadingEdge"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    Color.clear.frame(width: 8, height: 0).id(Self.leadingEdge)
                    if model.hasPlan {
                        ClearPlanButton(action: onClear)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                    ForEach(model.chips) { chip in
                        FilterChip(
                            title: chip.title,
                            count: chip.count,
                            order: chip.order,
                            isSelected: chip.isSelected,
                            accessibilityIdentifier: "queue.chip.\(chip.title)",
                            onTap: {
                                followedChip = chip.id
                                raisedChip = chip.id
                                onToggle(chip.id)
                            },
                            onLongPress: onOpenSheet
                        )
                        .id(chip.id)
                        .zIndex(chip.id == raisedChip ? 1 : 0)
                    }
                    AllGroupsChip(action: onOpenSheet)
                }
                .padding(.trailing, 16)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            // The plan changes inside the callers' `withAnimation`, so chips glide to their places, ✕ grows in or out
            // and the List's rows move with them. A plan starting or ending brings the row back to its start, where
            // ✕ comes and goes; otherwise the tapped chip is kept in view.
            .onChange(of: model) { old, new in
                let followed = followedChip
                followedChip = nil
                if old.hasPlan != new.hasPlan {
                    withAnimation(.snappy) { proxy.scrollTo(Self.leadingEdge, anchor: .leading) }
                } else if let followed {
                    withAnimation(.snappy) { proxy.scrollTo(followed) }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}
