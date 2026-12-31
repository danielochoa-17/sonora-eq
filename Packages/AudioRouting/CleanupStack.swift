/// A step that did not release its resource. The original audio may still be muted.
public struct ReleaseFailure: Error {
    public let step: String
    public let underlying: any Error
}

/// Releases acquired resources in reverse order.
struct CleanupStack {
    private var steps: [(name: String, release: () throws -> Void)] = []

    mutating func add(_ name: String, release: @escaping () throws -> Void) {
        steps.append((name, release))
    }

    /// Runs every step even if one fails. Calling it again does nothing.
    mutating func releaseAll() -> [ReleaseFailure] {
        var failures: [ReleaseFailure] = []
        while let step = steps.popLast() {
            do {
                try step.release()
            } catch {
                failures.append(ReleaseFailure(step: step.name, underlying: error))
            }
        }
        return failures
    }
}
