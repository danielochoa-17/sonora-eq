/// A process that Core Audio knows.
struct AudioProcess: Equatable, Sendable {
    enum Input: Equatable, Sendable {
        case idle
        /// A nil device could not be identified.
        case running([AudioDevice?])
        case unreadable
    }

    let pid: Int32
    let input: Input
    let isRunningOutput: Bool

    /// Whether nothing had to be assumed.
    var isFullyRead: Bool {
        switch input {
        case .idle: true
        case .unreadable: false
        case .running(let devices): !devices.contains(nil)
        }
    }

    /// Whether the process may be recording from a microphone.
    ///
    /// Anything unknown counts as a microphone, because the opposite error could disturb a call.
    var usesMicrophone: Bool {
        switch input {
        case .idle: false
        case .unreadable: true
        case .running(let devices):
            devices.isEmpty || devices.contains { $0.map { !$0.isVirtual } ?? true }
        }
    }
}
