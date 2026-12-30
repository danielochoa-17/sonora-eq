/// A process that Core Audio knows, and the devices it uses.
public struct AudioProcess: Equatable, Sendable {
    public let pid: Int32
    public let bundleID: String
    public let isRunningInput: Bool
    public let isRunningOutput: Bool
    /// Nil for a device that could not be read.
    public let inputDevices: [AudioDevice?]
    public let outputDevices: [AudioDevice?]

    public init(
        pid: Int32,
        bundleID: String,
        isRunningInput: Bool,
        isRunningOutput: Bool,
        inputDevices: [AudioDevice?],
        outputDevices: [AudioDevice?]
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningInput = isRunningInput
        self.isRunningOutput = isRunningOutput
        self.inputDevices = inputDevices
        self.outputDevices = outputDevices
    }

    /// Whether another process may be recording from a microphone.
    ///
    /// An unknown device counts as a microphone, because the opposite error could play over a call.
    public func usesMicrophone(ownBundleID: String) -> Bool {
        guard isRunningInput, bundleID != ownBundleID else { return false }
        return inputDevices.isEmpty || inputDevices.contains { device in
            device.map { !$0.isVirtual && !$0.isFromExperiment } ?? true
        }
    }
}
