import Foundation

/// Owns ordered playback writes and their lifetime independently of transport state.
@MainActor
final class PlaybackPersistence {
    private var sequence: UInt64 = 0
    private var pending: [UInt64: Task<Void, Error>] = [:]
    private var periodicSave: UInt64?
    private var failure: Error?
    private(set) var lastPositionSave: Date?

    var isPeriodicSavePending: Bool { periodicSave != nil }

    func orderedTask<Value: Sendable>(
        _ operation: @escaping @MainActor () async throws -> Value
    ) -> Task<Value, Error> {
        let previous = pending[sequence]
        return Task {
            if let previous { _ = try? await previous.value }
            return try await operation()
        }
    }

    func register(
        _ task: Task<Void, Error>,
        periodic: Bool = false,
        checkpoint: Bool = false,
        now: @escaping () -> Date,
        onFailure: @escaping @MainActor () -> Void
    ) {
        sequence &+= 1
        let identifier = sequence
        pending[identifier] = task
        if periodic {
            periodicSave = identifier
            lastPositionSave = now()
        }
        Task { @MainActor [weak self] in
            do {
                try await task.value
                if checkpoint && !periodic { self?.lastPositionSave = now() }
            } catch {
                guard let self else { return }
                if self.pending[identifier] != nil, self.failure == nil { self.failure = error }
                onFailure()
            }
            self?.pending.removeValue(forKey: identifier)
            if self?.periodicSave == identifier { self?.periodicSave = nil }
        }
    }

    func flush() async throws {
        var firstFailure: Error?
        while let identifier = pending.keys.min() {
            guard let task = pending[identifier] else { continue }
            do {
                try await task.value
            } catch {
                if firstFailure == nil { firstFailure = error }
            }
            pending.removeValue(forKey: identifier)
            if periodicSave == identifier { periodicSave = nil }
        }
        if let failure {
            self.failure = nil
            throw failure
        }
        if let firstFailure { throw firstFailure }
    }
}
