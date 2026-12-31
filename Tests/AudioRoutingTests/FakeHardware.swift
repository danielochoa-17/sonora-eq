@testable import AudioRouting
import CoreAudio
import RealtimeAudio

/// Records what a session asks for, and fails where a test says so.
final class FakeHardware: SessionHardware {
    struct Failure: Error, Equatable {
        let step: String
    }

    static let stereo = StreamLayout(
        inputChannels: [2], outputChannels: [2], inputStreams: [.stereo(1)],
        outputStreams: [.stereo(2)]
    )

    /// Steps in order, such as "start 2". Taps and devices are numbered together from 1.
    private(set) var steps: [String] = []
    var failing: Set<String> = []
    /// Hertz.
    var rate = 48_000.0
    var layouts: [StreamLayout] = [stereo]
    private(set) var processors: [OpaquePointer] = []
    /// Called whenever the session waits, in place of real time.
    var onWait: () -> Void = {}
    var onStart: () -> Void = {}
    var onRateReading: () -> Void = {}
    private var count: AudioObjectID = 0

    private func perform(_ step: String) throws {
        steps.append(step)
        if failing.contains(step) { throw Failure(step: step) }
    }

    private func next(_ step: String) throws -> AudioObjectID {
        try perform("\(step) \(count + 1)")
        count += 1
        return count
    }

    func createTap(_ mode: TapMode) throws -> (id: AudioObjectID, uid: String) {
        let id = try next(mode == .unmuted ? "create tap" : "create muting tap")
        return (id, "tap-\(id)")
    }

    func destroyTap(_ tap: AudioObjectID) throws { try perform("destroy tap \(tap)") }

    func createAggregate(outputUID: String, tapUID: String) throws -> AudioObjectID {
        try next("create device")
    }

    func destroyAggregate(_ device: AudioObjectID) throws {
        try perform("destroy device \(device)")
    }

    func layout(of device: AudioObjectID) throws -> StreamLayout {
        layouts.count > 1 ? layouts.removeFirst() : layouts[0]
    }

    func verifyClock(of device: AudioObjectID, outputUID: String, tapUID: String) throws {
        try perform("verify clock \(device)")
    }

    func sampleRate(of device: AudioObjectID) throws -> Double {
        onRateReading()
        return rate
    }

    func addCallback(to device: AudioObjectID, processor: OpaquePointer) throws -> CallbackHandle {
        try perform("add callback \(device)")
        processors.append(processor)
        return CallbackHandle(id: nil)
    }

    func removeCallback(_ callback: CallbackHandle, from device: AudioObjectID) throws {
        try perform("remove callback \(device)")
    }

    func addOverloadListener(to device: AudioObjectID, processor: OpaquePointer) throws {
        try perform("add listener \(device)")
    }

    func removeOverloadListener(from device: AudioObjectID, processor: OpaquePointer) throws {
        try perform("remove listener \(device)")
    }

    func start(_ device: AudioObjectID, callback: CallbackHandle) throws {
        try perform("start \(device)")
        onStart()
    }

    func stop(_ device: AudioObjectID, callback: CallbackHandle) throws {
        try perform("stop \(device)")
    }

    func wait(seconds: Double) { onWait() }

    /// Runs one stereo callback of 512 frames, as the device would. Without an input buffer, the
    /// callback finds a layout that it does not support. Returns the last sample.
    @discardableResult
    func runCallback(_ index: Int, sample: Float, inputBuffers: UInt32 = 1) -> Float {
        var input = [Float](repeating: sample, count: 1024)
        var output = input
        let size = UInt32(1024 * MemoryLayout<Float>.size)
        input.withUnsafeMutableBytes { inputBytes in
            output.withUnsafeMutableBytes { outputBytes in
                var inputs = AudioBufferList(mNumberBuffers: inputBuffers, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: size, mData: inputBytes.baseAddress
                ))
                var outputs = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: size, mData: outputBytes.baseAddress
                ))
                var time = AudioTimeStamp()
                var inputTime = AudioTimeStamp()
                var outputTime = AudioTimeStamp()
                _ = RAProcessorIOProc(
                    0, &time, &inputs, &inputTime, &outputs, &outputTime,
                    UnsafeMutableRawPointer(processors[index])
                )
            }
        }
        return output[1023]
    }
}

extension AudioStream {
    static func stereo(_ id: AudioObjectID, isFloat32: Bool = true) -> AudioStream {
        AudioStream(
            id: id, sampleRate: 48_000, channels: 2, bytesPerFrame: 8,
            flags: kAudioFormatFlagsNativeFloatPacked, isFloat32: isFloat32
        )
    }
}
