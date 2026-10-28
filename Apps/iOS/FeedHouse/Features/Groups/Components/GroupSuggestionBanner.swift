import SwiftUI

/// "Add to <Group>?" card shown on a followed podcast that fits an existing group (Sketch "Group Suggestion Banner").
struct GroupSuggestionBanner: View, Equatable {
    let title: String
    let subtitle: String
    let groupName: String
    var accessibilityIdentifier = "podcast.groupSuggestion"
    let onAdd: () -> Void
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    nonisolated static func == (lhs: GroupSuggestionBanner, rhs: GroupSuggestionBanner) -> Bool {
        lhs.title == rhs.title && lhs.subtitle == rhs.subtitle && lhs.groupName == rhs.groupName
            && lhs.accessibilityIdentifier == rhs.accessibilityIdentifier
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            HStack(spacing: 12) {
                Button(action: onAdd) {
                    Text("Add")
                        .font(.body)
                        .foregroundStyle(AppTheme.labelAccent)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 34)
                        .background(AppTheme.softFill, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add to \(groupName)")
                .accessibilityIdentifier("\(accessibilityIdentifier).add")

                Button(action: onDismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss suggestion")
                .accessibilityIdentifier("\(accessibilityIdentifier).dismiss")
            }
        }
        .padding(.vertical, 12)
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

#if DEBUG
private struct GroupSuggestionBannerPreviewContent: View {
    var body: some View {
        VStack(spacing: 12) {
            GroupSuggestionBanner(
                title: "Add to Design & Architecture?",
                subtitle: "Matches its Design podcasts",
                groupName: "Design & Architecture",
                onAdd: {},
                onDismiss: {}
            )
            GroupSuggestionBanner(
                title: "Add to a group with an extraordinarily long name?",
                subtitle: "Matches its Technology podcasts",
                groupName: "a group with an extraordinarily long name",
                onAdd: {},
                onDismiss: {}
            )
        }
        .padding()
        .background(Color(uiColor: .systemGroupedBackground))
    }
}

#Preview("Group suggestion banner · light") {
    GroupSuggestionBannerPreviewContent()
}

#Preview("Group suggestion banner · dark") {
    GroupSuggestionBannerPreviewContent()
        .preferredColorScheme(.dark)
}

#Preview("Group suggestion banner · accessibility size") {
    GroupSuggestionBannerPreviewContent()
        .environment(\.dynamicTypeSize, .accessibility1)
}
#endif
