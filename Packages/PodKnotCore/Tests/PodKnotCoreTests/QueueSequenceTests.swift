import Foundation
import XCTest
@testable import PodKnotCore

final class QueueSequenceTests: XCTestCase {
    func testSeededQueueTransitionsMatchReferenceModel() {
        guard let seeds = positiveOverride("PODKNOT_SEQUENCE_SEEDS", defaultValue: 32),
              let steps = positiveOverride("PODKNOT_SEQUENCE_STEPS", defaultValue: 200) else { return }

        for seed in 0 ..< seeds {
            var generator = Generator(state: UInt64(seed))
            var actual = QueueState<Int>()
            var expected = ReferenceQueue()
            var trace: [String] = []
            for _ in 0 ..< steps {
                let action = nextAction(from: &generator, queue: expected.upcoming)
                trace.append(action.description)
                actual = apply(action, to: actual)
                expected.apply(action)
                let valid = Set(actual.upcoming).count == actual.upcoming.count &&
                    !actual.upcoming.contains(where: { $0 == actual.current })
                if actual.current != expected.current || actual.upcoming != expected.upcoming || !valid {
                    XCTFail("Seed \(seed), actions: \(trace.joined(separator: " -> "))\n" +
                        "Expected current=\(String(describing: expected.current)) queue=\(expected.upcoming); " +
                        "actual current=\(String(describing: actual.current)) queue=\(actual.upcoming); " +
                        "unique/excludes-current=\(valid)")
                    break
                }
            }
        }
    }

    private func positiveOverride(_ name: String, defaultValue: Int) -> Int? {
        guard let raw = ProcessInfo.processInfo.environment[name] else { return defaultValue }
        guard let value = Int(raw), value > 0 else {
            XCTFail("\(name) must be a positive integer, got \(raw)")
            return nil
        }
        return value
    }

    private func nextAction(from generator: inout Generator, queue: [Int]) -> Action {
        let tag = generator.draw(8)
        let item = generator.draw(5)
        switch tag {
        case 0: return .append(item)
        case 1: return .playNext(item)
        case 2: return .selectCurrent(item)
        case 3: return queue.isEmpty ? .append(item) : .selectQueued(queue[generator.draw(queue.count)])
        case 4: return .remove(item)
        case 5: return .move(generator.draw(7) - 1, generator.draw(7) - 1)
        case 6: return .clear
        default: return .complete(item, [0, 94, 95, 100][generator.draw(4)])
        }
    }

    private func apply(_ action: Action, to state: QueueState<Int>) -> QueueState<Int> {
        switch action {
        case let .append(item): QueueRules.append(item, in: state)
        case let .playNext(item): QueueRules.playNext(item, in: state)
        case let .selectCurrent(item): QueueRules.selectCurrent(item, in: state)
        case let .selectQueued(item): QueueRules.selectQueued(item, in: state)
        case let .remove(item): QueueRules.remove(item, from: state)
        case let .move(source, destination): QueueRules.move(from: source, to: destination, in: state)
        case .clear: QueueRules.clear(in: state)
        case let .complete(item, position):
            QueueRules.complete(item, position: Double(position), duration: 100, in: state)
        }
    }
}

private struct Generator {
    var state: UInt64

    mutating func draw(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 32) % UInt64(bound))
    }
}

private enum Action: CustomStringConvertible {
    case append(Int)
    case playNext(Int)
    case selectCurrent(Int)
    case selectQueued(Int)
    case remove(Int)
    case move(Int, Int)
    case clear
    case complete(Int, Int)

    var description: String {
        switch self {
        case let .append(item): "append(\(item))"
        case let .playNext(item): "playNext(\(item))"
        case let .selectCurrent(item): "selectCurrent(\(item))"
        case let .selectQueued(item): "selectQueued(\(item))"
        case let .remove(item): "remove(\(item))"
        case let .move(source, destination): "move(\(source),\(destination))"
        case .clear: "clear"
        case let .complete(item, position): "complete(\(item),\(position))"
        }
    }
}

private struct ReferenceQueue {
    var current: Int?
    var upcoming: [Int] = []

    // Each branch is one independent reference transition; keep the oracle explicit.
    // swiftlint:disable:next cyclomatic_complexity
    mutating func apply(_ action: Action) {
        switch action {
        case let .append(item):
            if item != current && !upcoming.contains(item) { upcoming.append(item) }
        case let .playNext(item):
            if item != current {
                upcoming.removeAll { $0 == item }
                upcoming.insert(item, at: 0)
            }
        case let .selectCurrent(item):
            current = item
            upcoming.removeAll { $0 == item }
        case let .selectQueued(item):
            let interrupted = current
            current = item
            upcoming.removeAll { $0 == item }
            if let interrupted, interrupted != item {
                upcoming.removeAll { $0 == interrupted }
                upcoming.insert(interrupted, at: 0)
            }
        case let .remove(item):
            upcoming.removeAll { $0 == item }
        case let .move(source, destination):
            if upcoming.indices.contains(source), upcoming.indices.contains(destination), source != destination {
                let item = upcoming.remove(at: source)
                upcoming.insert(item, at: destination)
            }
        case .clear:
            upcoming.removeAll()
        case let .complete(item, position):
            if current == item && position >= 95 {
                current = upcoming.isEmpty ? nil : upcoming.removeFirst()
            }
        }
    }
}
