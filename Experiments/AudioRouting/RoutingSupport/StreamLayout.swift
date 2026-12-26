import RealtimeCore

public enum StreamLayoutError: Error, Equatable, Sendable {
    /// The device has its own inputs, so a buffer could hold a microphone instead of the tap.
    case ambiguousInput(deviceInputStreams: Int)
    case unsupportedInput(channelsPerBuffer: [Int])
    case unsupportedOutput(channelsPerBuffer: [Int])
}

/// Channel counts of the buffers that an aggregate device passes to the callback.
public struct StreamLayout: Equatable, Sendable {
    /// Input streams that belong to the physical device, not to the tap.
    public let deviceInputStreams: Int
    public let inputChannels: [Int]
    public let outputChannels: [Int]

    public init(deviceInputStreams: Int, inputChannels: [Int], outputChannels: [Int]) {
        self.deviceInputStreams = deviceInputStreams
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
    }

    /// - Throws: `StreamLayoutError` unless the stereo tap and output are unambiguous.
    public func route() throws -> SRRoute {
        guard deviceInputStreams == 0 else {
            throw StreamLayoutError.ambiguousInput(deviceInputStreams: deviceInputStreams)
        }
        guard inputChannels == [2] || inputChannels == [1, 1],
              let input = Self.firstPair(in: inputChannels) else {
            throw StreamLayoutError.unsupportedInput(channelsPerBuffer: inputChannels)
        }
        guard let output = Self.firstPair(in: outputChannels) else {
            throw StreamLayoutError.unsupportedOutput(channelsPerBuffer: outputChannels)
        }
        return SRRoute(
            inputLeft: input.left, inputRight: input.right,
            outputLeft: output.left, outputRight: output.right
        )
    }

    private static func firstPair(in channels: [Int]) -> (left: SRChannel, right: SRChannel)? {
        guard let first = channels.first else { return nil }
        if first >= 2 {
            return (SRChannel(buffer: 0, channel: 0), SRChannel(buffer: 0, channel: 1))
        }
        guard first == 1, channels.count >= 2, channels[1] >= 1 else { return nil }
        return (SRChannel(buffer: 0, channel: 0), SRChannel(buffer: 1, channel: 0))
    }
}
