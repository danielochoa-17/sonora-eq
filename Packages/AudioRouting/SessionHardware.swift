import CoreAudio

/// What happens to the original sound while Sonora reads a tap.
enum TapMode: Equatable, Sendable {
    case unmuted
    /// The original is silent until Sonora stops reading or its process ends.
    case mutedWhenTapped
}

/// A registered callback. Core Audio identifies it with a function pointer.
struct CallbackHandle {
    let id: AudioDeviceIOProcID?
}

/// The Core Audio operations that a session needs. Tests replace it, because they must not use
/// real devices.
protocol SessionHardware {
    /// Creates a private stereo tap of every process except Sonora.
    func createTap(_ mode: TapMode) throws -> (id: AudioObjectID, uid: String)
    func destroyTap(_ tap: AudioObjectID) throws
    /// Creates a private aggregate device with the output as clock.
    func createAggregate(outputUID: String, tapUID: String) throws -> AudioObjectID
    func destroyAggregate(_ device: AudioObjectID) throws
    func layout(of device: AudioObjectID) throws -> StreamLayout
    /// - Throws: `SessionError` unless the device accepted the output as clock and drift
    ///   compensation for the tap.
    func verifyClock(of device: AudioObjectID, outputUID: String, tapUID: String) throws
    /// Hertz.
    func sampleRate(of device: AudioObjectID) throws -> Double
    func addCallback(to device: AudioObjectID, processor: OpaquePointer) throws -> CallbackHandle
    func removeCallback(_ callback: CallbackHandle, from device: AudioObjectID) throws
    func addOverloadListener(to device: AudioObjectID, processor: OpaquePointer) throws
    func removeOverloadListener(from device: AudioObjectID, processor: OpaquePointer) throws
    func start(_ device: AudioObjectID, callback: CallbackHandle) throws
    func stop(_ device: AudioObjectID, callback: CallbackHandle) throws
    func wait(seconds: Double)
}

enum SessionError: Error, Equatable {
    case streamsNotReady
    case clockNotApplied
    case driftCompensationNotApplied
    case processorUnavailable(sampleRate: Double)
    case alreadyMuting
    case notOpen
}
