import Foundation
import FeedHouseCore
import Observation

/// The listener's groups, the Up Next plan, and the dismissed suggestions, persisted as JSON in user defaults so
/// iCloud settings sync carries them. Each slice is assigned only when its value really changes, so views reading
/// one slice don't redraw for another.
@MainActor @Observable
final class GroupLibrary {
    private(set) var groups: [PodcastGroup]
    private(set) var plan: UpNextPlan
    private(set) var dismissedSuggestionCategories: Set<String>
    private(set) var dismissedBannerPodcasts: Set<String>

    /// Called after any change to `groups` or `plan`, whether made here or pulled in from iCloud.
    @ObservationIgnored var onPlanOrGroupsChanged: (@MainActor () -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private nonisolated(unsafe) var observer: NSObjectProtocol?
    /// `UserDefaults.didChangeNotification` arrives synchronously while a write is in progress; a reload then would
    /// see the groups already written but the plan not yet, and notify the planner twice.
    @ObservationIgnored private var isWriting = false
    /// True while the stored groups exist but couldn't be read as a list. The in-memory list is then read-only: any
    /// write would replace what a newer build or iCloud holds, so group changes are refused until a reload reads
    /// the stored value again.
    private(set) var groupsAreReadOnly: Bool
    /// True when the stored plan came from a build that didn't record where Up Next entries came from.
    @ObservationIgnored private(set) var planPredatesOwners: Bool

    init(defaults: UserDefaults = .standard) {
        self.planPredatesOwners = GroupPreferences.migrateStoredPlan(in: defaults)
        self.defaults = defaults
        let stored = GroupPreferences.decodeStoredGroups(defaults.data(forKey: GroupPreferences.groupsKey))
        self.groups = stored.groups
        self.groupsAreReadOnly = !stored.isReadable
        self.plan = Self.sanitised(
            GroupPreferences.decodePlan(defaults.data(forKey: GroupPreferences.planKey)),
            knownGroups: stored.isReadable ? stored.groups : nil
        )
        self.dismissedSuggestionCategories = GroupPreferences.decodeStrings(
            defaults.data(forKey: GroupPreferences.dismissedSuggestionsKey)
        )
        self.dismissedBannerPodcasts = GroupPreferences.decodeStrings(
            defaults.data(forKey: GroupPreferences.dismissedBannersKey)
        )
        // iCloud pulls write defaults directly; our own writes also land here and reload to equal values.
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadFromDefaults() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Reads

    func group(id: UUID) -> PodcastGroup? {
        groups.first { $0.id == id }
    }

    func groups(containing podcastGUID: String) -> [PodcastGroup] {
        groups.filter { $0.podcastGUIDs.contains(podcastGUID) }
    }

    // MARK: Groups

    /// The new group, or nil while the stored groups can't be read: nothing is written then.
    @discardableResult
    func createGroup(id: UUID = UUID(), name: String, podcastGUIDs: [String]) -> PodcastGroup? {
        guard !groupsAreReadOnly else { return nil }
        var seen = Set<String>()
        let group = PodcastGroup(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            podcastGUIDs: podcastGUIDs.filter { seen.insert($0).inserted }
        )
        writeGroups(groups + [group])
        return group
    }

    func update(_ id: UUID, _ change: (inout PodcastGroup) -> Void) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        var edited = groups[index]
        change(&edited)
        guard edited != groups[index] else { return }
        var updated = groups
        updated[index] = edited
        writeGroups(updated)
    }

    func deleteGroup(_ id: UUID) {
        guard groups.contains(where: { $0.id == id }) else { return }
        let remaining = groups.filter { $0.id != id }
        var newPlan = plan
        newPlan.groupIDs.removeAll { $0 == id }
        // The last group leaving the plan takes its head with it.
        commit(groups: remaining, plan: Self.sanitised(newPlan, knownGroups: nil))
    }

    func moveGroups(fromOffsets: IndexSet, toOffset: Int) {
        var reordered = groups
        reordered.moveElements(fromOffsets: fromOffsets, toOffset: toOffset)
        writeGroups(reordered)
    }

    func setPinned(_ pinned: Bool, for id: UUID) {
        update(id) { $0.isPinned = pinned }
    }

    /// The Add to Group sheet: the podcast joins chosen groups at the end and leaves the others.
    func setGroups(_ ids: Set<UUID>, forPodcast guid: String) {
        var updated = groups
        var changed = false
        for index in updated.indices {
            let isMember = updated[index].podcastGUIDs.contains(guid)
            if ids.contains(updated[index].id) {
                if !isMember {
                    updated[index].podcastGUIDs.append(guid)
                    changed = true
                }
            } else if isMember {
                updated[index].podcastGUIDs.removeAll { $0 == guid }
                changed = true
            }
        }
        if changed { writeGroups(updated) }
    }

    func addPodcast(_ guid: String, to id: UUID) {
        update(id) { group in
            if !group.podcastGUIDs.contains(guid) { group.podcastGUIDs.append(guid) }
        }
    }

    // MARK: Plan

    func setPlan(_ plan: UpNextPlan) {
        writePlan(Self.sanitised(plan, knownGroups: groupsAreReadOnly ? nil : groups))
    }

    // MARK: Dismissals

    func dismissSuggestion(category: String) {
        guard !dismissedSuggestionCategories.contains(category) else { return }
        dismissedSuggestionCategories.insert(category)
        defaults.set(
            GroupPreferences.encode(dismissedSuggestionCategories), forKey: GroupPreferences.dismissedSuggestionsKey
        )
    }

    func dismissBanner(podcastGUID: String) {
        guard !dismissedBannerPodcasts.contains(podcastGUID) else { return }
        dismissedBannerPodcasts.insert(podcastGUID)
        defaults.set(GroupPreferences.encode(dismissedBannerPodcasts), forKey: GroupPreferences.dismissedBannersKey)
    }

    // MARK: Persistence

    /// `knownGroups` is nil while the stored groups can't be read: the plan then keeps its ids, because an empty
    /// list there means "unknown", not "no groups".
    private static func sanitised(_ plan: UpNextPlan, knownGroups: [PodcastGroup]?) -> UpNextPlan {
        var result = plan
        if let knownGroups {
            let known = Set(knownGroups.map(\.id))
            var seen = Set<UUID>()
            result.groupIDs = plan.groupIDs.filter { known.contains($0) && seen.insert($0).inserted }
        }
        var seenHead = Set<EpisodeID>()
        result.headEpisodeIDs = result.groupIDs.isEmpty
            ? [] : plan.headEpisodeIDs.filter { seenHead.insert($0).inserted }
        // Everything else leads with an interrupted episode of its own, so these outlive the plan's groups.
        var seenInterrupted = Set<EpisodeID>()
        result.interruptedEpisodeIDs = plan.interruptedEpisodeIDs.filter { seenInterrupted.insert($0).inserted }
        var seenAutomatic = Set<EpisodeID>()
        result.automaticEpisodeIDs = plan.automaticEpisodeIDs.filter { seenAutomatic.insert($0).inserted }
        var seenRemoved = Set<EpisodeID>()
        result.removedEpisodeIDs = plan.removedEpisodeIDs.filter { seenRemoved.insert($0).inserted }
        var seenFollowed = Set<EpisodeID>()
        result.followedEpisodeIDs = plan.followedEpisodeIDs.filter { seenFollowed.insert($0).inserted }
        var seenCatchUps = Set<FeedID>()
        result.catchUps = plan.catchUps.filter { seenCatchUps.insert($0.feedID).inserted }
        return result
    }

    private func writeGroups(_ updated: [PodcastGroup]) {
        commit(groups: updated, plan: plan)
    }

    private func writePlan(_ updated: UpNextPlan) {
        commit(groups: groups, plan: updated)
    }

    /// Persists and publishes whichever of the two changed, then tells the planner once.
    private func commit(groups newGroups: [PodcastGroup], plan newPlan: UpNextPlan) {
        let groupsChanged = newGroups != groups
        if groupsChanged, groupsAreReadOnly { return }
        let planChanged = newPlan != plan
        guard groupsChanged || planChanged else { return }
        isWriting = true
        defer { isWriting = false }
        if groupsChanged {
            groups = newGroups
            defaults.set(GroupPreferences.encode(newGroups), forKey: GroupPreferences.groupsKey)
        }
        if planChanged {
            plan = newPlan
            defaults.set(GroupPreferences.encode(newPlan), forKey: GroupPreferences.planKey)
        }
        onPlanOrGroupsChanged?()
    }

    private func reloadFromDefaults() {
        guard !isWriting else { return }
        let stored = GroupPreferences.decodeStoredGroups(defaults.data(forKey: GroupPreferences.groupsKey))
        let storedGroups = stored.isReadable ? stored.groups : groups
        let storedPlan = Self.sanitised(
            GroupPreferences.decodePlan(defaults.data(forKey: GroupPreferences.planKey)),
            knownGroups: stored.isReadable ? stored.groups : nil
        )
        let categories = GroupPreferences.decodeStrings(
            defaults.data(forKey: GroupPreferences.dismissedSuggestionsKey)
        )
        let banners = GroupPreferences.decodeStrings(defaults.data(forKey: GroupPreferences.dismissedBannersKey))
        if categories != dismissedSuggestionCategories { dismissedSuggestionCategories = categories }
        if banners != dismissedBannerPodcasts { dismissedBannerPodcasts = banners }
        if groupsAreReadOnly == stored.isReadable { groupsAreReadOnly = !stored.isReadable }
        let groupsChanged = storedGroups != groups
        let planChanged = storedPlan != plan
        if groupsChanged { groups = storedGroups }
        if planChanged { plan = storedPlan }
        if groupsChanged || planChanged { onPlanOrGroupsChanged?() }
    }
}

private extension Array {
    /// `MutableCollection.move(fromOffsets:toOffset:)` lives in SwiftUI; this keeps the model free of it.
    mutating func moveElements(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.compactMap { indices.contains($0) ? self[$0] : nil }
        let before = source.filter { $0 < destination }.count
        for index in source.reversed() where indices.contains(index) { remove(at: index) }
        insert(contentsOf: moving, at: Swift.max(0, Swift.min(count, destination - before)))
    }
}
