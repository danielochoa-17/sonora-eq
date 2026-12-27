/// Audio settings that a run must leave unchanged.
public struct AudioState: Equatable, Sendable {
    public let settings: [String: String]

    public init(settings: [String: String]) {
        self.settings = settings
    }

    /// One line for each setting that differs from an earlier state, sorted by name.
    public func changes(since earlier: AudioState) -> [String] {
        Set(settings.keys).union(earlier.settings.keys).sorted().compactMap { name in
            let before = earlier.settings[name] ?? "absent"
            let after = settings[name] ?? "absent"
            return before == after ? nil : "\(name): \(before) -> \(after)"
        }
    }

    /// Reads the state until it matches an earlier one or the attempts run out.
    ///
    /// A device that is being removed can fail while it is read, so errors are retried too.
    /// - Parameter reportError: Receives every error, including those that a retry resolves.
    /// - Throws: The last error, if the last attempt could not read the state.
    public static func settledChanges(
        since earlier: AudioState,
        attempts: Int,
        read: () throws -> AudioState,
        reportError: (any Error) -> Void,
        pause: () -> Void
    ) throws -> [String] {
        for _ in 1..<max(attempts, 1) {
            do {
                if try read().changes(since: earlier).isEmpty { return [] }
            } catch {
                reportError(error)
            }
            pause()
        }
        return try read().changes(since: earlier)
    }
}
