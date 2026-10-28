import SwiftUI

/// Chooses which groups play, and in what order (Sketch "Up Next / Groups Sheet"). Tapping a group adds it to or
/// removes it from the plan; the bar behind the sheet updates as it happens.
struct GroupsSheet: View {
    @Environment(GroupLibrary.self) private var groups
    @Environment(UpNextPlanner.self) private var planner
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""

    /// Beyond this many groups the sheet offers a search field.
    private static let searchThreshold = 8

    private struct Entry: Identifiable {
        let group: PodcastGroup
        let meta: String
        let isCaughtUp: Bool
        let position: Int?
        var id: UUID { group.id }
    }

    var body: some View {
        let all = entries()
        let searchable = groups.groups.count > Self.searchThreshold
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = searchable && !trimmed.isEmpty
            ? all.filter { $0.group.name.localizedCaseInsensitiveContains(trimmed) }
            : all
        let playable = shown.filter { !$0.isCaughtUp }
        let caughtUp = shown.filter(\.isCaughtUp)

        VStack(spacing: 0) {
            titleRow
            Text("Tap groups in the order you want to hear them. Pin a group to keep it on the Up Next bar.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .accessibilityIdentifier("queue.groups.note")
            if searchable {
                searchField
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
            List {
                ForEach(playable) { row($0, leadingInset: 0) }
                if !caughtUp.isEmpty {
                    Text("Caught up · nothing to play")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                        .padding(.top, 24)
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .accessibilityAddTraits(.isHeader)
                    // Caught-up rows carry no circle; the inset keeps their names aligned with the rows above.
                    ForEach(caughtUp) { row($0, leadingInset: Self.circleInset) }
                }
                if shown.isEmpty, searchable {
                    ContentUnavailableView.search(text: trimmed)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Opaque at every detent, not the glass sheet material.
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("queue.groups.sheet")
    }

    /// Leading edge of a row's name: 20 pt margin, 26 pt circle, 12 pt gap.
    private static let circleInset: CGFloat = 38
    private static let nameLeading: CGFloat = 58

    private var titleRow: some View {
        ZStack {
            Text("Groups")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            HStack {
                // The bar's ✕ may have scrolled away; the sheet clears the plan too.
                if !groups.plan.groupIDs.isEmpty {
                    Button("Clear") { withAnimation(.snappy) { planner.clearPlan() } }
                        .font(.body)
                        .foregroundStyle(AppTheme.labelAccent)
                        // No taller than Done, so the rows below don't shift when Clear comes and goes.
                        .padding(.vertical, 5)
                        .padding(.trailing, 12)
                        .contentShape(Rectangle())
                        .accessibilityLabel("Clear Play Order")
                        .accessibilityIdentifier("queue.groups.clear")
                        .transition(.opacity)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .font(.body.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .tint(AppTheme.primary)
                    .accessibilityIdentifier("queue.groups.done")
            }
            .padding(.leading, 20)
            .padding(.trailing, 16)
        }
        .padding(.top, 24)
        .padding(.bottom, 12)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search \(groups.groups.count) groups", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear text")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func row(_ entry: Entry, leadingInset: CGFloat) -> some View {
        let group = entry.group
        return GroupPlayOrderRow(
            title: group.name,
            meta: entry.meta,
            position: entry.position,
            isCaughtUp: entry.isCaughtUp,
            isPinned: group.isPinned,
            accessibilityIdentifier: "queue.groups.row.\(group.name)",
            pinAccessibilityIdentifier: "queue.groups.pin.\(group.name)",
            // Animated so the circles, the Clear button and the bar behind the sheet move rather than jump.
            onToggle: { [planner, id = group.id] in withAnimation(.snappy) { planner.togglePlan(id) } },
            onTogglePin: { [groups, id = group.id, pinned = group.isPinned] in
                withAnimation(.snappy) { groups.setPinned(!pinned, for: id) }
            }
        )
        .equatable()
        .padding(.leading, leadingInset)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color(uiColor: .secondarySystemGroupedBackground))
        .alignmentGuide(.listRowSeparatorLeading) { _ in Self.nameLeading }
    }

    /// Every group in library order with its cached summary.
    private func entries() -> [Entry] {
        groups.groups.map { group in
            let summary = planner.summaries[group.id]
            let position = planner.planPosition(of: group.id).map { $0 + 1 }
            guard let summary, summary.count > 0 else {
                return Entry(group: group, meta: "Played everything", isCaughtUp: true, position: position)
            }
            let meta = GroupFormat.summary(count: summary.count, duration: summary.remaining)
            return Entry(group: group, meta: meta, isCaughtUp: false, position: position)
        }
    }
}

#if DEBUG
#Preview("Groups sheet") {
    PreviewHost { _ in
        Color.clear.sheet(isPresented: .constant(true)) { GroupsSheet() }
    }
}
#endif
