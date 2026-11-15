import AppIntents
import SwiftUI
import WidgetKit

struct GroupEntry: TimelineEntry {
    let date: Date
    /// The configured group as the snapshot has it now; nil when none is chosen or it no longer exists.
    let group: WidgetSnapshot.Group?
}

struct GroupProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> GroupEntry {
        GroupEntry(date: .now, group: WidgetPreviewData.groups.first)
    }

    func snapshot(for configuration: SelectGroupIntent, in context: Context) async -> GroupEntry {
        if context.isPreview { return placeholder(in: context) }
        return GroupEntry(date: .now, group: Self.group(for: configuration, in: WidgetSnapshotStore.read()))
    }

    func timeline(for configuration: SelectGroupIntent, in context: Context) async -> Timeline<GroupEntry> {
        let entry = GroupEntry(date: .now, group: Self.group(for: configuration, in: WidgetSnapshotStore.read()))
        // Nothing here shows playback; the app reloads this widget when groups change.
        return Timeline(entries: [entry], policy: .never)
    }

    private static func group(for configuration: SelectGroupIntent, in snapshot: WidgetSnapshot) -> WidgetSnapshot.Group? {
        guard let id = configuration.group?.id else { return nil }
        return snapshot.groups.first { $0.id == id }
    }
}

/// One chosen group's lineup with a Play button (Small, Medium).
struct GroupWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetKind.group, intent: SelectGroupIntent.self, provider: GroupProvider()) { entry in
            GroupWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color(.systemBackground) }
        }
        .configurationDisplayName("Group")
        .description("Play one of your groups with a tap.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct GroupWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: GroupEntry

    var body: some View {
        if let group = entry.group {
            if family == .systemMedium { medium(group) } else { small(group) }
        } else {
            VStack(spacing: 6) {
                Image(systemName: "rectangle.stack")
                    .font(.title2)
                    .foregroundStyle(renderingMode.glyphStyle)
                Text("Choose a group")
                    .font(.footnote.weight(.semibold))
                Text("Touch and hold to edit this widget.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func small(_ group: WidgetSnapshot.Group) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top) {
                Image(systemName: "rectangle.stack.fill")
                    .font(.title3)
                    .foregroundStyle(renderingMode.glyphStyle)
                Spacer(minLength: 0)
                PlayGroupButton(group: group, size: 34)
            }
            Spacer(minLength: 0)
            Text(group.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
            Text(WidgetFormat.lineup(count: group.count, remaining: group.remaining))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            if let next = group.nextPodcastTitle {
                Text(next)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func medium(_ group: WidgetSnapshot.Group) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "rectangle.stack.fill")
                    .font(.title3)
                    .foregroundStyle(renderingMode.glyphStyle)
                Spacer(minLength: 0)
                Text(group.name)
                    .font(.headline)
                    .lineLimit(2)
                Text(WidgetFormat.lineup(count: group.count, remaining: group.remaining))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let next = group.nextPodcastTitle {
                    Text("Next: \(next)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            PlayGroupButton(group: group, size: 52)
        }
    }
}

struct PlayGroupButton: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let group: WidgetSnapshot.Group
    var size: CGFloat = 34

    var body: some View {
        Button(intent: PlayGroupIntent(group: GroupEntity(id: group.id, name: group.name))) {
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(renderingMode.discStyle, in: Circle())
        }
        .buttonStyle(.plain)
        .widgetAccentable()
        .accessibilityLabel("Play \(group.name)")
    }
}

#Preview("Small", as: .systemSmall) {
    GroupWidget()
} timeline: {
    GroupEntry(date: .now, group: WidgetPreviewData.groups[0])
    GroupEntry(date: .now, group: nil)
}

#Preview("Medium", as: .systemMedium) {
    GroupWidget()
} timeline: {
    GroupEntry(date: .now, group: WidgetPreviewData.groups[0])
    GroupEntry(date: .now, group: nil)
}
