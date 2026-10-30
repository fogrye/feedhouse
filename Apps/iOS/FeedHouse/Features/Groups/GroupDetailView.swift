import FeedHouseCore
import SwiftUI
import UIKit

/// A group: what it plays next, its rules at a glance, and its podcasts (`GroupRoute`).
struct GroupDetailView: View {
    let groupID: UUID
    let onPlaybackDockScroll: @MainActor @Sendable (PlaybackDockScrollDirection) -> Void

    init(
        groupID: UUID,
        onPlaybackDockScroll: @escaping @MainActor @Sendable (PlaybackDockScrollDirection) -> Void = { _ in }
    ) {
        self.groupID = groupID
        self.onPlaybackDockScroll = onPlaybackDockScroll
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.pushNavigationRoute) private var push
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(GroupLibrary.self) private var groupLibrary
    @Environment(UpNextPlanner.self) private var planner
    @Environment(PlayerProxy.self) private var player
    @Environment(EpisodeActions.self) private var episodeActions
    @State private var viewModel = GroupDetailViewModel()

    var body: some View {
        let group = groupLibrary.group(id: groupID)
        Group {
            if let group {
                content(for: group)
            } else {
                ContentUnavailableView {
                    Label("Group Not Found", systemImage: "rectangle.stack")
                } description: {
                    Text("This group was deleted.")
                }
                .accessibilityIdentifier("group.detail.missing")
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(group?.name ?? "Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let group {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu(for: group)
                }
            }
        }
        // A group deleted here, or by another device's sync, takes its screen with it.
        .onChange(of: group == nil) { _, isMissing in
            if isMissing { dismiss() }
        }
        .sheet(isPresented: $viewModel.showsManagePodcasts) {
            ManageGroupPodcastsView(groupID: groupID)
        }
        .alert("Delete This Group?", isPresented: $viewModel.showsDeleteConfirmation) {
            Button("Delete Group", role: .destructive) {
                groupLibrary.deleteGroup(groupID)
            }
            .accessibilityIdentifier("group.detail.delete.confirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("group.detail.delete.cancel")
        } message: {
            Text("Deleting this group keeps its podcasts, downloads and listening history.")
        }
        .alert("Couldn’t Mark as Played", isPresented: $viewModel.markingPlayedFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Please try again.")
        }
        .undoToast($viewModel.undoMessage, accessibilityIdentifier: "group.detail.undoToast") {
            viewModel.undoMarkedPlayed(actions: episodeActions, player: player)
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(for group: PodcastGroup) -> some View {
        let members = GroupMembers.followed(in: group, podcasts: libraryStore.podcasts)
        let lineup = planner.lineup(for: group.id)
        let position = planner.planPosition(of: group.id)
        let subtitle = GroupDetailViewModel.subtitle(
            group: group,
            memberCount: members.count,
            hasLineup: !lineup.isEmpty,
            planPosition: position,
            previousPlanGroupName: previousPlanGroupName(before: position)
        )
        if members.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                subtitleRow(subtitle)
                    .padding(.horizontal, 20)
                emptyState
            }
        } else {
            List {
                subtitleRow(subtitle)
                    .listRowInsets(.init(top: 4, leading: 20, bottom: 12, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                playRow(for: group, hasLineup: !lineup.isEmpty, isInPlan: position != nil)
                    .listRowInsets(.init(top: 0, leading: 20, bottom: 16, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                rulesCard(for: group)
                    .listRowInsets(.init(top: 0, leading: 16, bottom: 24, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                Text("Podcasts")
                    .font(.body)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("group.detail.podcasts.header")
                    .listRowInsets(.init(top: 0, leading: 20, bottom: 8, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                ForEach(members, id: \.feedID) { podcast in
                    memberRow(podcast, isLast: podcast.feedID == members.last?.feedID)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0)
            .playbackDockScrollBehavior(onDirection: onPlaybackDockScroll)
            .accessibilityIdentifier("group.detail.list")
        }
    }

    /// The group ahead of this one in the plan, for "In plan · 2nd · after Tech News".
    private func previousPlanGroupName(before position: Int?) -> String? {
        guard let position, position > 0 else { return nil }
        return groupLibrary.group(id: groupLibrary.plan.groupIDs[position - 1])?.name
    }

    private func subtitleRow(_ subtitle: GroupDetailViewModel.Subtitle) -> some View {
        Text(subtitle.text)
            .font(.subheadline)
            .foregroundStyle(subtitle.isAccent ? AnyShapeStyle(AppTheme.labelAccent) : AnyShapeStyle(.secondary))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("group.detail.subtitle")
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Podcasts in This Group", systemImage: "books.vertical.fill")
        } description: {
            Text("Add podcasts to play them together.")
        } actions: {
            Button {
                viewModel.showsManagePodcasts = true
            } label: {
                Text("Add Podcasts")
                    .font(.body)
                    .foregroundStyle(AppTheme.labelAccent)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                    .background(AppTheme.softFill, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("group.detail.addPodcasts")
        }
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("group.detail.empty")
    }

    // MARK: Play

    @ViewBuilder
    private func playRow(for group: PodcastGroup, hasLineup: Bool, isInPlan: Bool) -> some View {
        if hasLineup {
            HStack(spacing: 12) {
                Button {
                    if isInPlan { planner.playNow(group.id) } else { planner.playFirst(group.id) }
                } label: {
                    Text(isInPlan ? "Play Now" : "Play First")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(AppTheme.primary, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("group.detail.play")
                Menu {
                    Section("Play \(group.name)") {
                        Button("Play Now", systemImage: "play.fill") { planner.playNow(group.id) }
                            .accessibilityIdentifier("group.detail.playNow")
                        Button("Play First", systemImage: "text.line.first.and.arrowtriangle.forward") {
                            planner.playFirst(group.id)
                        }
                        .accessibilityIdentifier("group.detail.playFirst")
                        if !isInPlan {
                            Button("Add to Plan", systemImage: "text.badge.plus") { planner.addToPlan(group.id) }
                                .accessibilityIdentifier("group.detail.addToPlan")
                        }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(AppTheme.glyphAccent)
                        .frame(width: 50, height: 50)
                        .background(AppTheme.softFill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play \(group.name)")
                .accessibilityIdentifier("group.detail.playMenu")
            }
        } else {
            Button {} label: {
                Text("Nothing to Play")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(AppTheme.primary.opacity(0.4), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(true)
            .accessibilityIdentifier("group.detail.play")
        }
    }

    // MARK: Rules

    private func rulesCard(for group: PodcastGroup) -> some View {
        VStack(spacing: 0) {
            ruleRow("Episode order", value: GroupFormat.label(group.rules.episodeOrder), id: "group.detail.episodeOrder")
            Divider()
            ruleRow("Queue rotation", value: GroupFormat.label(group.rules.rotation), id: "group.detail.rotation")
            Divider()
            ruleRow("Played episodes", value: GroupFormat.label(group.rules.playedEpisodes), id: "group.detail.played")
            Divider()
            Toggle(
                "Show on Up Next bar",
                isOn: Binding(
                    get: { group.isPinned },
                    set: { groupLibrary.setPinned($0, for: group.id) }
                )
            )
            .padding(.horizontal, 16)
            .frame(minHeight: 52)
            .accessibilityIdentifier("group.detail.pinToggle")
        }
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }

    private func ruleRow(_ title: String, value: String, id: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }

    // MARK: Podcasts

    private func memberRow(_ podcast: StoredPodcast, isLast: Bool) -> some View {
        NavigationLink(value: AppShellViewModel.PodcastRoute(feedID: podcast.feedID)) {
            PodcastRow(
                title: podcast.title,
                subtitle: podcast.author,
                artworkURL: podcast.artworkURL,
                newEpisodeCount: libraryStore.libraryList.recentUnplayedCountByFeed[podcast.feedID] ?? 0
            )
        }
        .overlay(alignment: .bottom) {
            if !isLast {
                Divider()
                    .padding(.leading, 68)
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 20))
        .accessibilityLabel([podcast.title, podcast.author].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(
            libraryStore.libraryList.recentUnplayedCountByFeed[podcast.feedID]
                .map { PodcastRow.badgeLabel(for: $0) } ?? ""
        )
        .accessibilityIdentifier("group.detail.podcast.\(podcast.title)")
    }

    // MARK: More menu

    private func moreMenu(for group: PodcastGroup) -> some View {
        Menu {
            Button("Group Settings", systemImage: "gearshape.fill") {
                push(GroupSettingsRoute(id: group.id))
            }
            .accessibilityIdentifier("group.detail.settings")
            Button(
                group.isPinned ? "Unpin from Up Next" : "Pin to Up Next",
                systemImage: group.isPinned ? "pin.slash" : "pin"
            ) {
                groupLibrary.setPinned(!group.isPinned, for: group.id)
            }
            .accessibilityIdentifier("group.detail.pin")
            Button("Mark All as Played", systemImage: "checkmark.circle") {
                viewModel.markAllAsPlayed(
                    planner.lineup(for: group.id),
                    queued: player.queue.map(\.episodeID),
                    actions: episodeActions,
                    library: libraryStore
                )
            }
            .accessibilityIdentifier("group.detail.markPlayed")
            Divider()
            Button(role: .destructive) {
                viewModel.showsDeleteConfirmation = true
            } label: {
                // Menus draw template glyphs in the label colour; an original-rendered image keeps the trash red.
                Label {
                    Text("Delete Group")
                } icon: {
                    Image(uiImage: Self.deleteGlyph)
                }
            }
            .accessibilityIdentifier("group.detail.delete")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("group.detail.more")
    }

    private static let deleteGlyph = UIImage(systemName: "trash")!
        .withTintColor(.systemRed, renderingMode: .alwaysOriginal)
}

#if DEBUG
#Preview("Group detail") {
    GroupPreviewScreen { groupID in
        GroupDetailView(groupID: groupID)
    }
}

#Preview("Group detail · empty") {
    GroupPreviewScreen(memberCount: 0) { groupID in
        GroupDetailView(groupID: groupID)
    }
}

#Preview("Group detail · dark") {
    GroupPreviewScreen { groupID in
        GroupDetailView(groupID: groupID)
    }
    .preferredColorScheme(.dark)
}
#endif
