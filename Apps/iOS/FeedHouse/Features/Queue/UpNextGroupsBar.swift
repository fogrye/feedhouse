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

    /// Groups in the plan; the badge on the Groups button.
    var planCount: Int
    /// Episodes in Up Next.
    var allCount: Int
    var isAllSelected: Bool
    /// Plan groups in plan order, then pinned groups that aren't in the plan.
    var chips: [Chip]
    /// Groups that are neither in the plan nor pinned.
    var moreCount: Int
}

/// The row under the Up Next title: the Groups button and a scroll of chips (Sketch "Up Next" bar).
struct UpNextGroupsBar: View, Equatable {
    let model: UpNextGroupsBarModel
    let onSelectAll: () -> Void
    let onToggle: (UUID) -> Void
    let onOpenSheet: () -> Void

    nonisolated static func == (lhs: UpNextGroupsBar, rhs: UpNextGroupsBar) -> Bool {
        lhs.model == rhs.model
    }

    var body: some View {
        HStack(spacing: 0) {
            GroupsButton(planCount: model.planCount, action: onOpenSheet)
                .padding(.leading, 8)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    FilterChip(
                        title: "All",
                        count: model.allCount,
                        isSelected: model.isAllSelected,
                        accessibilityIdentifier: "queue.chip.all",
                        onTap: onSelectAll
                    )
                    ForEach(model.chips) { chip in
                        FilterChip(
                            title: chip.title,
                            count: chip.count,
                            order: chip.order,
                            isSelected: chip.isSelected,
                            accessibilityIdentifier: "queue.chip.\(chip.title)",
                            onTap: { onToggle(chip.id) },
                            onLongPress: onOpenSheet
                        )
                    }
                    if model.moreCount > 0 {
                        FilterChip(
                            title: "More groups",
                            count: model.moreCount,
                            style: .more,
                            accessibilityIdentifier: "queue.chip.more",
                            onTap: onOpenSheet
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
    }
}
