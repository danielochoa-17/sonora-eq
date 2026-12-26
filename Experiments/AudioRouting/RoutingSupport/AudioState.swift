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
}
