import AppIntents
import Foundation

/// What widget and control buttons ask the iPhone app to do. `AudioPlaybackIntent`s run in the app's process, where
/// `AppRuntime` installs the handler; the widget extension compiles these types but never performs them.
@MainActor
protocol WidgetPlaybackActions: AnyObject {
    func widgetTogglePlayPause()
    /// Play Now for the group: false when it doesn't exist or has nothing to play.
    func widgetPlayGroup(_ id: UUID) -> Bool
}

@MainActor
enum WidgetActionRouter {
    static weak var actions: WidgetPlaybackActions?
}

enum WidgetIntentError: Error, CustomLocalizedStringResourceConvertible {
    case unavailable
    case nothingToPlay

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unavailable: "FeedHouse isn't ready yet."
        case .nothingToPlay: "Nothing to play in this group."
        }
    }
}

struct TogglePlaybackIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause"
    static let description = IntentDescription("Plays or pauses the current episode.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let actions = WidgetActionRouter.actions else { throw WidgetIntentError.unavailable }
        actions.widgetTogglePlayPause()
        return .result()
    }
}

struct PlayGroupIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Group"
    static let description = IntentDescription("Plays a group's lineup now.")

    @Parameter(title: "Group")
    var group: GroupEntity

    init() {}

    init(group: GroupEntity) {
        self.group = group
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let actions = WidgetActionRouter.actions else { throw WidgetIntentError.unavailable }
        guard actions.widgetPlayGroup(group.id) else { throw WidgetIntentError.nothingToPlay }
        return .result()
    }
}

/// A group as App Intents see it, resolved from the widget snapshot so both processes can list groups.
struct GroupEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Group"
    static let defaultQuery = GroupEntityQuery()

    let id: UUID
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct GroupEntityQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [UUID]) async throws -> [GroupEntity] {
        let groups = WidgetSnapshotStore.read().groups
        return identifiers.compactMap { id in
            groups.first { $0.id == id }.map { GroupEntity(id: $0.id, name: $0.name) }
        }
    }

    func suggestedEntities() async throws -> [GroupEntity] {
        WidgetSnapshotStore.read().groups.map { GroupEntity(id: $0.id, name: $0.name) }
    }

    func defaultResult() async -> GroupEntity? {
        try? await suggestedEntities().first
    }
}

/// Configuration for the Group widget and the Play Group control.
struct SelectGroupIntent: WidgetConfigurationIntent, ControlConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Group"
    static let description = IntentDescription("The group this widget shows.")

    @Parameter(title: "Group")
    var group: GroupEntity?

    init() {}

    func perform() async throws -> some IntentResult { .result() }
}
