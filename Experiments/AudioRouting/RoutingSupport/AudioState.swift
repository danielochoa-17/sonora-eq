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

    /// Reads the state until it matches an earlier one or `retry` returns false.
    ///
    /// A device that is being removed can fail while it is read, so errors are retried too.
    /// - Parameters:
    ///   - reportError: Receives each error that is followed by a retry.
    ///   - retry: Waits before the next attempt. Returns whether time is left for it.
    /// - Throws: The last error, if the last attempt could not read the state.
    public static func settledChanges(
        since earlier: AudioState,
        read: () throws -> AudioState,
        reportError: (any Error) -> Void,
        retry: () -> Bool
    ) throws -> [String] {
        while true {
            let comparison = Result { try read().changes(since: earlier) }
            if case .success(let changes) = comparison, changes.isEmpty { return [] }
            guard retry() else { return try comparison.get() }
            if case .failure(let error) = comparison { reportError(error) }
        }
    }
}
