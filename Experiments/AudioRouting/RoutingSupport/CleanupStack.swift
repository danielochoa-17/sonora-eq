/// Releases acquired resources in reverse order.
public struct CleanupStack {
    public struct Failure: Error {
        public let step: String
        public let underlying: any Error
    }

    private var steps: [(name: String, release: () throws -> Void)] = []

    public init() {}

    public mutating func add(_ name: String, release: @escaping () throws -> Void) {
        steps.append((name, release))
    }

    /// Runs every step even if one fails. Calling it again does nothing.
    public mutating func releaseAll() -> [Failure] {
        var failures: [Failure] = []
        while let step = steps.popLast() {
            do {
                try step.release()
            } catch {
                failures.append(Failure(step: step.name, underlying: error))
            }
        }
        return failures
    }
}
