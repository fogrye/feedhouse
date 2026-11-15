import Observation
import FeedHouseCore
import SwiftUI

@MainActor @Observable
final class QueueViewModel {
    var editMode: EditMode = .inactive
    var confirmingClear = false
    var markingPlayedFailed = false
    var showsGroups = false
    /// The Then row's "Everything Else Settings" sheet.
    var showsEverythingElseSettings = false
    /// "Play order cleared" while its Undo toast shows.
    var undoMessage: String?
    /// The plan ✕ cleared, put back by Undo.
    @ObservationIgnored private var clearedPlan: UpNextPlan?

    /// Leaving Up Next drops its transient state, as when the tab rebuilt its own view model.
    func leave() {
        editMode = .inactive
        undoMessage = nil
        clearedPlan = nil
        confirmingClear = false
        showsGroups = false
        showsEverythingElseSettings = false
    }

    /// "Yesterday · 58 min": the episode's publication date and duration; a catch-up's row adds "12 more".
    func queueSubtitle(for row: QueueRowProjection, libraryStore: LibraryStore, plan: UpNextPlan) -> String? {
        guard let episode = libraryStore.episode(id: row.episodeID) else { return nil }
        let base: String? = EpisodeRowPresentation.dateAndDuration(episode, episode.duration)
        guard let more = plan.catchUps.first(where: { $0.episodeID == row.episodeID })?.remaining, more > 0 else {
            return base
        }
        return [base, "\(more) more"].compactMap { $0 }.joined(separator: " · ")
    }

    func isPlayed(_ episodeID: EpisodeID, libraryStore: LibraryStore) -> Bool {
        libraryStore.episode(id: episodeID)?.isPlayed ?? false
    }

    func setPlayed(_ episodeID: EpisodeID, isPlayed: Bool, actions: EpisodeActions) {
        actions.setPlayed(episodeID, isPlayed: isPlayed) { self.markingPlayedFailed = true }
    }

    func queueIdentifier(for episodeID: EpisodeID) -> String {
        "queue.row.\(episodeID.feedID.rawValue):\(episodeID.guid)"
    }

    /// Moves a row of the everything-else section; `source` and `destination` are offsets within that section.
    /// The queue index is what the player moves, so plan sections above are never touched.
    func moveRest(from source: IndexSet, to destination: Int, rest: [QueueRowEntry], player: PlayerProxy) {
        guard let from = source.first, rest.indices.contains(from), let last = rest.last else { return }
        let target: Int
        if destination >= rest.count {
            target = last.index
        } else if destination > from {
            target = rest[destination - 1].index
        } else {
            target = rest[destination].index
        }
        guard target != rest[from].index else { return }
        player.moveQueue(from: rest[from].index, to: target)
    }

    /// Divides the queue over the plan once; the screen and the player's panel read everything from the result.
    func planLayout(queue: [QueueRowProjection], groups: GroupLibrary, planner: UpNextPlanner) -> QueuePlanLayout {
        var entries: [EpisodeID: QueueRowEntry] = [:]
        entries.reserveCapacity(queue.count)
        for (index, row) in queue.enumerated() where entries[row.episodeID] == nil {
            entries[row.episodeID] = QueueRowEntry(row: row, index: index)
        }
        let allEntries = queue.indices.compactMap { entries[queue[$0].episodeID] }
        guard !groups.plan.groupIDs.isEmpty else {
            return Self.unplanned(queue: queue, entries: allEntries, planner: planner, groups: groups)
        }
        let layout = planner.layout(upcoming: queue.map(\.episodeID))
        var sections: [QueuePlanSection] = []
        var names: [String] = []
        var remaining: TimeInterval = 0
        let head = layout.head.compactMap { entries[$0] }
        let headDuration = planner.remainingDuration(of: layout.head)
        remaining += headDuration
        for (offset, section) in layout.sections.enumerated() {
            let name = groups.group(id: section.groupID)?.name ?? ""
            names.append(name)
            let duration = planner.remainingDuration(of: section.items)
            remaining += duration
            sections.append(
                QueuePlanSection(
                    groupID: section.groupID,
                    name: name,
                    order: offset + 1,
                    entries: section.items.compactMap { entries[$0] },
                    meta: GroupFormat.summary(count: section.items.count, duration: duration, long: true),
                    shortMeta: GroupFormat.summary(count: section.items.count, duration: duration)
                )
            )
        }
        guard !sections.isEmpty else {
            return Self.unplanned(queue: queue, entries: allEntries, planner: planner, groups: groups)
        }
        let stops = groups.plan.afterPlan == .stop
        let restDuration = planner.remainingDuration(of: layout.rest)
        if !stops { remaining += restDuration }
        let rest = layout.rest.compactMap { entries[$0] }
        return QueuePlanLayout(
            head: head,
            headMeta: GroupFormat.summary(count: head.count, duration: headDuration, long: true),
            headShortMeta: GroupFormat.summary(count: head.count, duration: headDuration),
            sections: sections,
            rest: rest,
            restMeta: GroupFormat.summary(count: rest.count, duration: restDuration, long: true),
            restShortMeta: GroupFormat.summary(count: rest.count, duration: restDuration),
            restOrder: stops ? nil : sections.count + 1,
            planNames: names,
            stopsAfterPlan: stops,
            playsEverythingElse: !stops,
            movableRestCount: Self.movableRestCount(rest, plan: groups.plan),
            remaining: remaining,
            total: queue.count
        )
    }

    /// No plan (or one whose groups are gone): the whole queue is "everything", with no head.
    private static func unplanned(
        queue: [QueueRowProjection], entries: [QueueRowEntry], planner: UpNextPlanner, groups: GroupLibrary
    ) -> QueuePlanLayout {
        QueuePlanLayout(
            head: [], headMeta: "", headShortMeta: "",
            sections: [], rest: entries, restMeta: "", restShortMeta: "", restOrder: nil, planNames: [],
            stopsAfterPlan: false,
            playsEverythingElse: groups.plan.afterPlan == .playEverythingElse,
            movableRestCount: movableRestCount(entries, plan: groups.plan),
            remaining: planner.remainingDuration(of: queue.map(\.episodeID)), total: queue.count
        )
    }

    /// The leading rows of `rest` the listener can drag: Up Next keeps the listener's entries ahead of Everything
    /// else's automatic ones, whose order its rules decide.
    private static func movableRestCount(_ rest: [QueueRowEntry], plan: UpNextPlan) -> Int {
        guard !plan.automaticEpisodeIDs.isEmpty else { return rest.count }
        let automatic = Set(plan.automaticEpisodeIDs)
        return rest.firstIndex { automatic.contains($0.id) } ?? rest.count
    }

    /// What the Then row says: "After <last group>" while the plan has groups, "New episodes" without a play order.
    func thenRowMode(layout: QueuePlanLayout, groups: GroupLibrary) -> PlanEndRow.Mode {
        let lastName = layout.lastGroupName
            ?? groups.plan.groupIDs.reversed().lazy.compactMap { groups.group(id: $0)?.name }.first
        return lastName.map { .afterPlan(lastGroupName: $0) } ?? .newEpisodes
    }

    /// The line under the large title: what will play, "9 episodes · 6 h 26 m". Stopping after the plan
    /// counts only the plan. The plan's order and the groups are on screen, so the line doesn't repeat them.
    func subtitle(layout: QueuePlanLayout) -> String {
        if editMode.isEditing { return "Drag items to reorder" }
        if layout.isFinished { return GroupFormat.caughtUpSentence(groupNames: layout.planNames) }
        return GroupFormat.summary(count: layout.upcomingCount, duration: layout.remaining, long: true)
    }

    /// "A has nothing left to play." / "A and B have nothing left to play."
    func caughtUpDescription(names: [String]) -> String {
        guard let last = names.last else { return "" }
        let list = names.count > 1 ? "\(names.dropLast().joined(separator: ", ")) and \(last)" : last
        return "\(list) \(names.count > 1 ? "have" : "has") nothing left to play. Show all episodes to keep listening."
    }

    /// What the bar under the title shows.
    func groupsBar(groups: GroupLibrary, planner: UpNextPlanner, layout: QueuePlanLayout) -> UpNextGroupsBarModel {
        let planIDs = Set(layout.sections.map(\.groupID))
        var chips = layout.sections.map {
            UpNextGroupsBarModel.Chip(id: $0.groupID, title: $0.name, count: $0.entries.count, order: $0.order, isSelected: true)
        }
        for group in groups.groups where group.isPinned && !planIDs.contains(group.id) {
            chips.append(
                .init(
                    id: group.id, title: group.name, count: planner.summaries[group.id]?.count ?? 0,
                    order: nil, isSelected: false
                )
            )
        }
        return UpNextGroupsBarModel(hasPlan: layout.hasPlan, chips: chips)
    }

    /// Clears the plan (✕ on the bar, or the ⋯ menu) and offers Undo.
    func clearPlan(planner: UpNextPlanner) {
        guard let cleared = planner.clearPlan() else { return }
        clearedPlan = cleared
        undoMessage = "Play order cleared"
    }

    func undoClearPlan(planner: UpNextPlanner) {
        guard let clearedPlan else { return }
        self.clearedPlan = nil
        planner.restorePlan(clearedPlan)
    }
}

/// A queued episode with its place in the whole queue; moves and accessibility positions use that place.
struct QueueRowEntry: Equatable, Identifiable {
    let row: QueueRowProjection
    let index: Int
    var id: EpisodeID { row.episodeID }
}

struct QueuePlanSection: Equatable, Identifiable {
    let groupID: UUID
    let name: String
    /// 1-based place in the plan.
    let order: Int
    let entries: [QueueRowEntry]
    /// "3 episodes · 2 h 8 m"
    let meta: String
    /// "3 ep · 2 h 8 m", for the player's compact headers.
    let shortMeta: String
    var id: UUID { groupID }
}

/// The queue divided over the plan: the "Playing Next" head, sections in plan order, then everything the plan
/// doesn't claim.
struct QueuePlanLayout: Equatable {
    /// Episodes the listener placed next; empty without a plan. Unnumbered and not movable.
    let head: [QueueRowEntry]
    let headMeta: String
    /// "3 ep · 2 h 8 m", for the player's compact headers.
    let headShortMeta: String
    let sections: [QueuePlanSection]
    let rest: [QueueRowEntry]
    let restMeta: String
    /// "3 ep · 2 h 8 m", for the player's compact headers.
    let restShortMeta: String
    /// `nil` for the unnumbered "Not in your plan" section and while there is no plan.
    let restOrder: Int?
    let planNames: [String]
    let stopsAfterPlan: Bool
    /// Up Next plays everything else once the plan is done, and Everything else brings new episodes.
    let playsEverythingElse: Bool
    /// How many leading `rest` rows are the listener's and can move; the rows after are Everything else's, in the
    /// order its rules give.
    let movableRestCount: Int
    /// Time left in what will play: everything, or only the plan when it stops after the plan.
    let remaining: TimeInterval
    let total: Int

    /// Episodes that will play: everything, or only the plan when it stops after the plan.
    var upcomingCount: Int {
        stopsAfterPlan ? head.count + sections.reduce(0) { $0 + $1.entries.count } : total
    }

    var hasPlan: Bool { !sections.isEmpty }
    /// A plan whose groups have nothing queued.
    var isFinished: Bool { hasPlan && head.isEmpty && sections.allSatisfy { $0.entries.isEmpty } }
    var visibleSections: [QueuePlanSection] { sections.filter { !$0.entries.isEmpty } }
    var lastGroupName: String? { visibleSections.last?.name }
    /// Queue index of the first everything-else row; moves never go above it.
    var restFloor: Int { rest.first?.index ?? total }
    /// Queue index of the last row the listener can drag; nothing moves below it.
    var restCeiling: Int? { movableRestCount > 0 ? rest[movableRestCount - 1].index : nil }
    var restTitle: String { stopsAfterPlan ? "Not in your plan" : "Everything else" }
 }
