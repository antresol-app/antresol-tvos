import Foundation

/// Polls `condition` every `step` until it holds or `timeout` has passed (or the task is cancelled); whether it held.
/// For what has no signal to wait on, such as a full-screen cover finishing its dismissal.
@MainActor
public func waitUntil(timeout: Duration, step: Duration = .milliseconds(50), _ condition: () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !condition() {
        guard clock.now < deadline else { return false }
        try? await Task.sleep(for: step)
        if Task.isCancelled { return condition() }
    }
    return true
}
