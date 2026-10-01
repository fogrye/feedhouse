import Observation

/// Suspends until `condition` holds, checking again whenever an observable value it reads changes.
/// Every value `condition` depends on must be observable; the test's time allowance bounds the wait.
@MainActor
func waitUntil(_ condition: @escaping @MainActor () -> Bool) async {
    while !condition() {
        await withCheckedContinuation { continuation in
            withObservationTracking { _ = condition() } onChange: { continuation.resume() }
        }
    }
}
