/// The audio conditions that decide whether Sonora may equalize.
public struct AudioSnapshot: Equatable, Sendable {
    public struct Output: Equatable, Sendable {
        public let device: AudioDevice
        /// Hertz.
        public let sampleRate: Double
        /// Channel count of each output buffer.
        public let channels: [Int]
        /// Two sets of streams can have the same channels.
        public let streams: [AudioStream]

        public init(
            device: AudioDevice, sampleRate: Double, channels: [Int], streams: [AudioStream]
        ) {
            self.device = device
            self.sampleRate = sampleRate
            self.channels = channels
            self.streams = streams
        }
    }

    /// The default output, or nil if there is none.
    public let output: Output?
    /// Whether another process may be using a microphone.
    public let isMicrophoneInUse: Bool
    /// Whether another process is running an output.
    public let isOtherOutputRunning: Bool

    public init(output: Output?, isMicrophoneInUse: Bool, isOtherOutputRunning: Bool) {
        self.output = output
        self.isMicrophoneInUse = isMicrophoneInUse
        self.isOtherOutputRunning = isOtherOutputRunning
    }

    /// - Parameter ownPID: The process ID of Sonora, whose own audio does not count.
    init(output: Output?, processes: [AudioProcess], ownPID: Int32) {
        let others = processes.filter { $0.pid != ownPID }
        self.init(
            output: output,
            isMicrophoneInUse: others.contains { $0.usesMicrophone },
            isOtherOutputRunning: others.contains { $0.isRunningOutput }
        )
    }

    /// What changed since an earlier snapshot.
    public func events(since earlier: AudioSnapshot) -> [AudioEvent] {
        var events: [AudioEvent] = []
        if output?.device.uid != earlier.output?.device.uid {
            events.append(.outputChanged)
        } else if output != earlier.output {
            events.append(.formatChanged)
        }
        if isMicrophoneInUse != earlier.isMicrophoneInUse {
            events.append(isMicrophoneInUse ? .microphoneStarted : .microphoneStopped)
        }
        if isOtherOutputRunning != earlier.isOtherOutputRunning {
            events.append(isOtherOutputRunning ? .playbackStarted : .playbackStopped)
        }
        return events
    }
}

public enum AudioEvent: Equatable, Sendable {
    /// Another device is the default output, or there is none.
    case outputChanged
    /// The same output has another sample rate, or other streams.
    case formatChanged
    case microphoneStarted
    case microphoneStopped
    /// Another process runs an output, or no longer does.
    case playbackStarted
    case playbackStopped
    case wake
    /// Core Audio started again, so no earlier tap or device works.
    case serviceRestarted
}
