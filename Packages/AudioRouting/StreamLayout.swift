import CoreAudio
import RealtimeAudio

/// Identity and format of one stream, to detect a replacement with the same channels.
public struct AudioStream: Equatable, Sendable {
    let id: AudioObjectID
    /// Hertz.
    let sampleRate: Double
    let channels: UInt32
    let bytesPerFrame: UInt32
    /// The flags of Core Audio, such as whether the channels are interleaved.
    let flags: AudioFormatFlags
    let isFloat32: Bool
}

/// Streams that an aggregate device passes to the callback.
struct StreamLayout: Equatable, Sendable {
    /// Channel count of each buffer.
    let inputChannels: [Int]
    let outputChannels: [Int]
    let inputStreams: [AudioStream]
    let outputStreams: [AudioStream]

    /// The channels and streams of a new device can appear one after the other.
    var isReady: Bool {
        !inputChannels.isEmpty && !outputChannels.isEmpty
            && !inputStreams.isEmpty && !outputStreams.isEmpty
    }

    /// - Throws: `UnsupportedOutput` unless the input is only a stereo tap, and the output starts
    ///   with a stereo pair.
    func route() throws -> RARoute {
        guard inputChannels == [2] || inputChannels == [1, 1],
              let input = Self.firstPair(in: inputChannels),
              let output = Self.firstPair(in: outputChannels) else {
            throw UnsupportedOutput.unexpectedStreams(
                inputChannels: inputChannels, outputChannels: outputChannels
            )
        }
        guard (inputStreams + outputStreams).allSatisfy(\.isFloat32) else {
            throw UnsupportedOutput.unexpectedFormat
        }
        return RARoute(
            inputBufferCount: UInt32(inputChannels.count),
            outputBufferCount: UInt32(outputChannels.count),
            outputChannelCount: UInt32(outputChannels.reduce(0, +)),
            inputLeft: input.left, inputRight: input.right,
            outputLeft: output.left, outputRight: output.right
        )
    }

    private static func firstPair(in channels: [Int]) -> (left: RAChannel, right: RAChannel)? {
        guard let first = channels.first else { return nil }
        if first >= 2 {
            let count = UInt32(first)
            return (
                RAChannel(buffer: 0, channel: 0, channelCount: count),
                RAChannel(buffer: 0, channel: 1, channelCount: count)
            )
        }
        guard first == 1, channels.count >= 2, channels[1] >= 1 else { return nil }
        return (
            RAChannel(buffer: 0, channel: 0, channelCount: 1),
            RAChannel(buffer: 1, channel: 0, channelCount: UInt32(channels[1]))
        )
    }
}
