import SwiftUI

/// Numbered plan badge shared by the headers (Sketch "Order Badge").
private struct PlanOrderBadge: View {
    let order: Int
    let diameter: CGFloat

    var body: some View {
        Text("\(order)")
            .font(.system(size: diameter * 0.6, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .background(AppTheme.primary, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Header of one Up Next section (Sketch "Plan Section Header"): number badge, group name and
/// "3 episodes · 2 h 8 m". Without an `order` it is the unnumbered header of a list with no play order
/// ("Added by you", "New episodes").
struct PlanSectionHeader: View, Equatable {
    let title: String
    let meta: String
    /// 1-based place in the plan; `nil` is the unnumbered variant used without a play order.
    var order: Int?
    var accessibilityIdentifier = "queue.plan.section"
    /// An unnumbered header whose title stays primary, like "Playing Next".
    var isPrimary = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: PlanSectionHeader, rhs: PlanSectionHeader) -> Bool {
        lhs.title == rhs.title && lhs.meta == rhs.meta && lhs.order == rhs.order && lhs.isPrimary == rhs.isPrimary
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        layout {
            HStack(spacing: 8) {
                if let order {
                    PlanOrderBadge(order: order, diameter: 22)
                }
                Text(title)
                    .font(.headline)
                    .foregroundStyle(order == nil && !isPrimary ? .secondary : .primary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            Text(meta)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.top, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(order.map { "\(title), number \($0) in plan, \(meta)" } ?? "\(title), \(meta)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// The Then row: "After <last group>" with the tinted pull-down that decides what plays once the plan ends, or with
/// no play order "New episodes" with the pull-down that decides where they go
/// (Sketch "Plan End Row", "/Stop", and the compact "Player/Plan End Row").
struct PlanEndRow: View, Equatable {
    enum Mode: Equatable {
        /// The plan has groups: what plays once the last one has played.
        case afterPlan(lastGroupName: String)
        /// No play order: whether new episodes join Up Next or wait in New Releases.
        case newEpisodes
        /// The listener has rows of their own after the groups: what the app adds once they have played.
        case afterOwn
    }

    let mode: Mode
    /// `true` is the stopping choice: "Stop playing" after the plan, "Wait in New Releases" for new episodes.
    let stopsAfterPlan: Bool
    /// The player's queue panel uses the tighter 44 pt row.
    var isCompact = false
    var accessibilityIdentifier = "queue.plan.after"
    /// Adds "Everything Else Settings" to the menu; `nil` leaves it out.
    var onOpenSettings: (() -> Void)?
    /// Receives `true` for the stopping choice, `false` for the other.
    let onChange: (Bool) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: PlanEndRow, rhs: PlanEndRow) -> Bool {
        lhs.mode == rhs.mode && lhs.stopsAfterPlan == rhs.stopsAfterPlan
            && lhs.isCompact == rhs.isCompact && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
            && (lhs.onOpenSettings == nil) == (rhs.onOpenSettings == nil)
    }

    private var title: String {
        switch mode {
        case .afterPlan(let name): "After \(name)"
        case .newEpisodes: "New episodes"
        case .afterOwn: "Then"
        }
    }

    private var pickerTitle: String {
        switch mode {
        case .afterPlan: "After the plan"
        case .afterOwn: "After your episodes"
        case .newEpisodes: "New episodes"
        }
    }

    /// The two menu choices: the one that keeps going (`false`) and the one that stops (`true`).
    private var options: (continues: String, stops: String) {
        switch mode {
        case .afterPlan(let name): ("Play everything else", "Stop after \(name)")
        case .afterOwn: ("Play everything else", "Stop")
        case .newEpisodes: ("Add to Up Next", "Wait in New Releases")
        }
    }

    /// The choice shown in the capsule and read out as the row's value.
    private var chosen: String {
        switch mode {
        case .afterPlan, .afterOwn: stopsAfterPlan ? "Stop playing" : "Play everything else"
        case .newEpisodes: stopsAfterPlan ? options.stops : options.continues
        }
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 8)
            }
            pullDown
        }
        .padding(.leading, 20)
        .padding(.trailing, isCompact ? 20 : 12)
        .padding(.vertical, isCompact ? 7 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pullDown: some View {
        Menu {
            Picker(pickerTitle, selection: Binding(get: { stopsAfterPlan }, set: onChange)) {
                Text(options.continues).tag(false)
                Text(options.stops).tag(true)
            }
            .pickerStyle(.inline)
            if let onOpenSettings {
                Divider()
                Button("Everything Else Settings", systemImage: "slider.horizontal.3", action: onOpenSettings)
                    .accessibilityIdentifier("queue.plan.everythingElseSettings")
            }
        } label: {
            HStack(spacing: 4) {
                Text(chosen)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(AppTheme.labelAccent)
            .padding(.horizontal, 14)
            .frame(minHeight: isCompact ? 30 : 36)
            .background(AppTheme.softFill, in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel(title)
        .accessibilityValue(chosen)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Compact "Up Next" header of the player's queue panel (Sketch "Player/Section Header/Up Next Plan").
/// The plan's groups follow as their own headers, so it carries no plan summary.
struct PlayerPlanHeader: View, Equatable {
    let count: Int
    var accessibilityIdentifier = "player.queue.header"
    var clearAccessibilityIdentifier = "player.queue.clear"
    let onClear: () -> Void

    nonisolated static func == (lhs: PlayerPlanHeader, rhs: PlayerPlanHeader) -> Bool {
        lhs.count == rhs.count
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
            && lhs.clearAccessibilityIdentifier == rhs.clearAccessibilityIdentifier
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("Up Next")
                    .font(.title3.weight(.semibold))
                Text("\(count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Up Next, \(count) episodes")
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier(accessibilityIdentifier)
            Spacer(minLength: 8)
            Button(role: .destructive, action: onClear) {
                Label("Clear", systemImage: "trash")
                    .font(.body)
                    .foregroundStyle(.red)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Clear Up Next")
            .accessibilityIdentifier(clearAccessibilityIdentifier)
        }
        .playerPanelTitleBar()
    }
}

/// Compact group header inside the player's queue panel (Sketch "Player/Section Header/Group").
struct PlayerGroupHeader: View, Equatable {
    let title: String
    let meta: String
    /// 1-based place in the plan; `nil` is the unnumbered variant used without a play order.
    let order: Int?
    var accessibilityIdentifier = "player.queue.section"
    /// An unnumbered header whose title stays primary, like "Playing Next".
    var isPrimary = false

    nonisolated static func == (lhs: PlayerGroupHeader, rhs: PlayerGroupHeader) -> Bool {
        lhs.title == rhs.title && lhs.meta == rhs.meta && lhs.order == rhs.order && lhs.isPrimary == rhs.isPrimary
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
    }

    var body: some View {
        HStack(spacing: 8) {
            if let order {
                PlanOrderBadge(order: order, diameter: 20)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(order == nil && !isPrimary ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text(meta)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(order.map { "\(title), number \($0) in plan, \(meta)" } ?? "\(title), \(meta)")
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

#if DEBUG
private struct PlanHeaderPreviewContent: View {
    var body: some View {
        VStack(spacing: 0) {
            PlanSectionHeader(title: "Tech News", meta: "3 episodes · 2 h 8 m", order: 1)
            PlanSectionHeader(title: "Interviews", meta: "2 episodes · 48 m", order: 2)
            PlanEndRow(mode: .afterPlan(lastGroupName: "Interviews"), stopsAfterPlan: false, onChange: { _ in })
            PlanSectionHeader(title: "Everything else", meta: "4 episodes · 2 h 41 m", order: 3)
            PlanEndRow(mode: .afterPlan(lastGroupName: "Interviews"), stopsAfterPlan: true, onChange: { _ in })
            PlanSectionHeader(title: "Added by you", meta: "4 episodes · 2 h 41 m")
            Divider().padding(.vertical, 12)
            PlayerPlanHeader(count: 9, onClear: {})
            PlayerGroupHeader(title: "Tech News", meta: "3 ep · 2 h 8 m", order: 1)
            PlanEndRow(
                mode: .afterPlan(lastGroupName: "Interviews"), stopsAfterPlan: false, isCompact: true, onChange: { _ in }
            )
            PlanEndRow(mode: .newEpisodes, stopsAfterPlan: true, onOpenSettings: {}, onChange: { _ in })
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

#Preview("Plan headers · light") {
    PlanHeaderPreviewContent()
}

#Preview("Plan headers · dark") {
    PlanHeaderPreviewContent()
        .preferredColorScheme(.dark)
}

#Preview("Plan headers · accessibility size") {
    PlanHeaderPreviewContent()
        .environment(\.dynamicTypeSize, .accessibility1)
}
#endif
