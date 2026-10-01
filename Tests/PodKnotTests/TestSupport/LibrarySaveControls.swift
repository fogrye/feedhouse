import Dispatch
import Foundation
import Synchronization

enum TestSaveFailure: Error { case requested, gateTimedOut }

/// A library `saveHook` that fails saves on request.
final class SaveFailureSwitch: Sendable {
    private let state = Mutex((failing: false, once: false, failures: 0))

    /// How many saves this switch has failed.
    var failureCount: Int { state.withLock { $0.failures } }

    /// Fails every save until turned off.
    func setFailing(_ failing: Bool) { state.withLock { $0 = (failing, false, $0.failures) } }

    /// Fails only the next save.
    func failNextSave() { state.withLock { $0 = (true, true, $0.failures) } }

    /// Pass as `LibraryStore.open(saveHook:)`.
    func check() throws {
        let fail = state.withLock { value in
            guard value.failing else { return false }
            if value.once { value.failing = false }
            value.failures += 1
            return true
        }
        if fail { throw TestSaveFailure.requested }
    }
}

/// A library `saveHook` that, once armed, holds the next save until released (for up to five seconds).
final class BoundedSaveGate: Sendable {
    private let state = Mutex((armed: false, blocked: false))
    private let entered = DispatchSemaphore(value: 0)
    private let unblocked = DispatchSemaphore(value: 0)

    var isBlocked: Bool { state.withLock { $0.blocked } }
    func arm() { state.withLock { $0.armed = true } }
    func intercept() throws {
        let wait = state.withLock { value in
            guard value.armed else { return false }
            value.armed = false
            value.blocked = true
            return true
        }
        guard wait else { return }
        entered.signal()
        defer { state.withLock { $0.blocked = false } }
        guard unblocked.wait(timeout: .now() + .seconds(5)) == .success else {
            throw TestSaveFailure.gateTimedOut
        }
    }
    func waitUntilEntered() -> Bool { entered.wait(timeout: .now() + .seconds(5)) == .success }
    func release() { unblocked.signal() }
}
