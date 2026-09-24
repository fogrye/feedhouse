import Foundation

public struct QueueState<Item: Hashable & Sendable>: Equatable, Sendable {
    public let current: Item?
    public let upcoming: [Item]

    public init(current: Item? = nil, upcoming: [Item] = []) {
        self.current = current
        var seen = Set<Item>()
        self.upcoming = upcoming.filter { item in
            item != current && seen.insert(item).inserted
        }
    }
}

public enum QueueRules {
    public static func selectCurrent<Item: Hashable & Sendable>(
        _ item: Item,
        in state: QueueState<Item>
    ) -> QueueState<Item> {
        QueueState(current: item, upcoming: state.upcoming)
    }

    public static func selectQueued<Item: Hashable & Sendable>(
        _ item: Item,
        in state: QueueState<Item>
    ) -> QueueState<Item> {
        guard let interrupted = state.current, interrupted != item else {
            return selectCurrent(item, in: state)
        }
        return QueueState(current: item, upcoming: [interrupted] + state.upcoming)
    }

    public static func playNext<Item: Hashable & Sendable>(
        _ item: Item,
        in state: QueueState<Item>
    ) -> QueueState<Item> {
        guard state.current != item else {
            return QueueState(current: state.current, upcoming: state.upcoming)
        }
        return QueueState(current: state.current, upcoming: [item] + state.upcoming)
    }

    public static func append<Item: Hashable & Sendable>(
        _ item: Item,
        in state: QueueState<Item>
    ) -> QueueState<Item> {
        guard state.current != item, !state.upcoming.contains(item) else {
            return QueueState(current: state.current, upcoming: state.upcoming)
        }
        return QueueState(current: state.current, upcoming: state.upcoming + [item])
    }

    public static func remove<Item: Hashable & Sendable>(
        _ item: Item,
        from state: QueueState<Item>
    ) -> QueueState<Item> {
        QueueState(current: state.current, upcoming: state.upcoming.filter { $0 != item })
    }

    public static func move<Item: Hashable & Sendable>(
        from source: Int,
        to destination: Int,
        in state: QueueState<Item>
    ) -> QueueState<Item> {
        guard state.upcoming.indices.contains(source), state.upcoming.indices.contains(destination), source != destination else {
            return state
        }

        var upcoming = state.upcoming
        let item = upcoming.remove(at: source)
        upcoming.insert(item, at: destination)
        return QueueState(current: state.current, upcoming: upcoming)
    }

    public static func clear<Item: Hashable & Sendable>(in state: QueueState<Item>) -> QueueState<Item> {
        QueueState(current: state.current)
    }

    public static func complete<Item: Hashable & Sendable>(
        _ item: Item,
        position: TimeInterval,
        duration: TimeInterval?,
        in state: QueueState<Item>
    ) -> QueueState<Item> {
        guard state.current == item, ProgressRules.isComplete(position: position, duration: duration) else {
            return state
        }
        guard let next = state.upcoming.first else {
            return QueueState()
        }
        return QueueState(current: next, upcoming: Array(state.upcoming.dropFirst()))
    }
}
