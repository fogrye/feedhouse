import FeedHouseCore
import SwiftUI
import UIKit

/// The screens Group Settings opens. They are pushed by value so reselecting the tab pops them.
enum GroupSettingsPage: Hashable {
    case name(UUID)
    case podcastOrder(UUID)
    case queueRotation(UUID)
    case episodeFilters(UUID)
    case downloads(UUID)
}

/// A group's name, podcasts, playback rules, downloads, alerts and deletion (`GroupSettingsRoute`).
struct GroupSettingsView: View {
    let groupID: UUID
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        groupID: UUID,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.groupID = groupID
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(\.pushNavigationRoute) private var push
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @State private var viewModel = GroupSettingsViewModel()
    @State private var isScrolled = false

    var body: some View {
        let group = groupLibrary.group(id: groupID)
        Group {
            if let group {
                form(for: group)
            } else {
                ContentUnavailableView {
                    Label("Group Not Found", systemImage: "rectangle.stack")
                } description: {
                    Text("This group was deleted.")
                }
                .accessibilityIdentifier("group.settings.missing")
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(group?.name ?? "Group Settings")
        .toolbarTitleDisplayMode(.large)
        .toolbar {
            // "Group Settings" sits in the bar over the large title; once the title collapses the bar names the group.
            ToolbarItem(placement: .principal) {
                Text(isScrolled ? (group?.name ?? "Group Settings") : "Group Settings")
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .sheet(isPresented: $viewModel.showsManagePodcasts) {
            ManageGroupPodcastsView(groupID: groupID)
        }
        .alert("Delete This Group?", isPresented: $viewModel.showsDeleteConfirmation) {
            Button("Delete Group", role: .destructive) {
                groupLibrary.deleteGroup(groupID)
                push.popToRoot()
            }
            .accessibilityIdentifier("group.settings.delete.confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("group.settings.delete.cancel")
        } message: {
            Text("Deleting this group keeps its podcasts, downloads and listening history.")
        }
        .alert("Couldn’t Change Notifications", isPresented: $viewModel.alertsChangeFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Please try again.")
        }
        .alert("Notifications blocked in iOS Settings", isPresented: $viewModel.alertsPermissionDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .accessibilityIdentifier("group.settings.alerts.openSettings")
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("Allow notifications for FeedHouse to get new episode alerts.")
                .accessibilityIdentifier("group.settings.alerts.denied")
        }
    }

    // MARK: Form

    private func form(for group: PodcastGroup) -> some View {
        let members = GroupMembers.followed(in: group, podcasts: libraryStore.podcasts)
        return Form {
            groupSection(group, memberCount: members.count)
            rulesSection(group)
            episodesSection(group)
            GroupAlertsSection(
                groupID: group.id,
                memberGUIDs: members.map(\.podcastGUID),
                memberFeedIDs: members.map(\.feedID),
                keepsOnWatch: group.keepsOnWatch,
                viewModel: viewModel
            )
            deleteSection
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 24
        } action: { _, scrolled in
            isScrolled = scrolled
        }
        .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
        .accessibilityIdentifier("group.settings.form")
    }

    private func groupSection(_ group: PodcastGroup, memberCount: Int) -> some View {
        Section("Group") {
            NavigationLink(value: GroupSettingsPage.name(group.id)) {
                LabeledContent("Group name", value: group.name)
            }
            .accessibilityIdentifier("group.settings.name")
            Button {
                viewModel.showsManagePodcasts = true
            } label: {
                HStack {
                    Text("Podcasts")
                        .foregroundStyle(Color(uiColor: .label))
                    Spacer(minLength: 12)
                    Text(GroupSettingsFormat.podcastCount(memberCount))
                        .foregroundStyle(Color(uiColor: .secondaryLabel))
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Podcasts")
            .accessibilityValue(GroupSettingsFormat.podcastCount(memberCount))
            .accessibilityIdentifier("group.settings.podcasts")
            NavigationLink(value: GroupSettingsPage.podcastOrder(group.id)) {
                LabeledContent("Podcast order", value: GroupSettingsFormat.podcastOrder(group))
            }
            .accessibilityIdentifier("group.settings.podcastOrder")
        }
    }

    private func rulesSection(_ group: PodcastGroup) -> some View {
        Section("Playback Rules") {
            Picker("Episode order", selection: rulesBinding(group, \.episodeOrder)) {
                ForEach(GroupEpisodeOrder.allCases, id: \.self) { order in
                    Text(GroupFormat.label(order)).tag(order)
                }
            }
            .tint(AppTheme.labelAccent)
            .pickerStyle(.menu)
            .accessibilityIdentifier("group.settings.episodeOrder")
            NavigationLink(value: GroupSettingsPage.queueRotation(group.id)) {
                LabeledContent("Queue rotation", value: GroupFormat.label(group.rules.rotation))
            }
            .accessibilityIdentifier("group.settings.rotation")
            Picker("Played episodes", selection: rulesBinding(group, \.playedEpisodes)) {
                ForEach(GroupPlayedEpisodes.allCases, id: \.self) { played in
                    Text(GroupFormat.label(played)).tag(played)
                }
            }
            .tint(AppTheme.labelAccent)
            .pickerStyle(.menu)
            .accessibilityIdentifier("group.settings.played")
            Toggle(
                isOn: Binding(
                    get: { group.liveUpdates },
                    set: { value in groupLibrary.update(groupID) { $0.liveUpdates = value } }
                )
            ) {
                SettingsToggleLabel(title: "Live updates", subtitle: "Queue new episodes as they come out")
            }
            .accessibilityIdentifier("group.settings.liveUpdates")
        }
    }

    private func episodesSection(_ group: PodcastGroup) -> some View {
        Section("Episodes & Downloads") {
            NavigationLink(value: GroupSettingsPage.episodeFilters(group.id)) {
                LabeledContent("Episode filters", value: GroupSettingsFormat.filterSummary(group.rules.filters))
            }
            .accessibilityIdentifier("group.settings.filters")
            NavigationLink(value: GroupSettingsPage.downloads(group.id)) {
                LabeledContent("Downloads", value: GroupSettingsFormat.downloadsSummary(group.downloads))
            }
            .accessibilityIdentifier("group.settings.downloads")
        }
    }

    private var deleteSection: some View {
        Section {
            Button("Delete Group", role: .destructive) {
                viewModel.showsDeleteConfirmation = true
            }
            .accessibilityIdentifier("group.settings.delete")
        } footer: {
            Text("Deleting this group keeps its podcasts, downloads and listening history.")
        }
    }

    private func rulesBinding<Value: Hashable>(
        _ group: PodcastGroup, _ keyPath: WritableKeyPath<GroupPlaybackRules, Value>
    ) -> Binding<Value> {
        Binding(
            get: { group.rules[keyPath: keyPath] },
            set: { value in groupLibrary.update(groupID) { $0.rules[keyPath: keyPath] = value } }
        )
    }
}

/// A toggle's title with a secondary line under it (Sketch "Live updates", "Keep on Apple Watch").
struct SettingsToggleLabel: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// Alerts & Devices. Its own view because the alerts toggle reads the stored alert choices with `@AppStorage`, so a
/// change redraws only these rows.
private struct GroupAlertsSection: View {
    let groupID: UUID
    let memberGUIDs: [String]
    let memberFeedIDs: [FeedID]
    let keepsOnWatch: Bool
    let viewModel: GroupSettingsViewModel

    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(EpisodeNotificationService.self) private var notifications
    @Environment(FeedRefreshService.self) private var feedRefresh
    @AppStorage(NotificationPreferences.enabledPodcastsKey) private var notificationPodcastsData = Data()

    var body: some View {
        let enabled = NotificationPreferences.decode(notificationPodcastsData) ?? []
        let alertsOn = !memberGUIDs.isEmpty && memberGUIDs.allSatisfy { enabled.contains($0) }
        Section("Alerts & Devices") {
            Toggle(
                "New episode alerts",
                isOn: Binding(
                    get: { alertsOn },
                    set: { value in
                        viewModel.setAlerts(value, for: memberFeedIDs, notifications: notifications, refresh: feedRefresh)
                    }
                )
            )
            .disabled(memberGUIDs.isEmpty || viewModel.isChangingAlerts)
            .accessibilityIdentifier("group.settings.alerts")
            Toggle(
                isOn: Binding(
                    get: { keepsOnWatch },
                    set: { value in groupLibrary.update(groupID) { $0.keepsOnWatch = value } }
                )
            ) {
                SettingsToggleLabel(title: "Keep on Apple Watch", subtitle: "Latest episodes download to Watch")
            }
            .accessibilityIdentifier("group.settings.watch")
        }
    }
}

#if DEBUG
#Preview("Group settings") {
    GroupPreviewScreen { groupID in
        GroupSettingsView(groupID: groupID)
    }
}

#Preview("Group settings · dark") {
    GroupPreviewScreen { groupID in
        GroupSettingsView(groupID: groupID)
    }
    .preferredColorScheme(.dark)
}
#endif
