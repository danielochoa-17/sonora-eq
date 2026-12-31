import CoreAudio
import RealtimeAudio

/// A running tap, private aggregate device and callback.
final class TapReader {
    private static let streamPolls = 40
    private static let streamPollSeconds = 0.05

    /// The step that stops playback.
    static let deviceStep = "device"

    let processor: OpaquePointer
    /// Hertz.
    let sampleRate: Double
    private let hardware: any SessionHardware
    private let device: AudioObjectID
    private let layout: StreamLayout
    private var cleanup: CleanupStack

    /// Creates and starts everything. If a step fails, the earlier steps are released.
    ///
    /// - Parameters:
    ///   - program: Makes the first program for a sample rate in hertz.
    ///   - isCurrent: Whether the conditions for this session still hold. Checked immediately
    ///     before the device starts, and once after.
    /// - Throws: `SessionOpeningError`.
    init(
        _ mode: TapMode,
        output: AudioDevice,
        hardware: any SessionHardware,
        program: (Double) throws -> RAProgram,
        isCurrent: () throws -> Bool
    ) throws {
        var cleanup = CleanupStack()
        var created: OpaquePointer?
        do {
            try output.validateAsOutput()
            let tap = try hardware.createTap(mode)
            cleanup.add("tap") { try hardware.destroyTap(tap.id) }
            let device = try hardware.createAggregate(outputUID: output.uid, tapUID: tap.uid)
            cleanup.add("aggregate device") { try hardware.destroyAggregate(device) }
            let layout = try Self.waitForStreams(of: device, hardware: hardware)
            let route = try layout.route()
            try hardware.verifyClock(of: device, outputUID: output.uid, tapUID: tap.uid)
            let sampleRate = try hardware.sampleRate(of: device)
            var first = try program(sampleRate)
            guard let processor = RAProcessorCreate(
                sampleRate, route, layout.outputChannels.map(UInt32.init), &first
            ) else {
                throw SessionError.processorUnavailable(sampleRate: sampleRate)
            }
            created = processor

            let callback = try hardware.addCallback(to: device, processor: processor)
            cleanup.add("callback") { try hardware.removeCallback(callback, from: device) }
            try hardware.addOverloadListener(to: device, processor: processor)
            cleanup.add("overload listener") {
                try hardware.removeOverloadListener(from: device, processor: processor)
            }
            // The snapshot of the caller does not show the streams of the aggregate device.
            // The caller comes after the other slow readings, and the callback can fail during any.
            func isUnchanged() throws -> Bool {
                try hardware.layout(of: device) == layout
                    && hardware.sampleRate(of: device) == sampleRate
                    && isCurrent() && !RAProcessorStopRequested(processor)
            }
            guard try isUnchanged() else { throw Cancellation() }
            try hardware.start(device, callback: callback)
            cleanup.add(Self.deviceStep) { try hardware.stop(device, callback: callback) }
            guard try isUnchanged() else { throw Cancellation() }

            self.processor = processor
            self.sampleRate = sampleRate
            self.hardware = hardware
            self.device = device
            self.layout = layout
            self.cleanup = cleanup
        } catch {
            let failures = cleanup.releaseAll()
            guard failures.isEmpty else {
                // Core Audio could still use the processor, so it is never freed.
                throw SessionOpeningError.releaseFailed(failures, cause: error)
            }
            created.map(RAProcessorDestroy)
            switch error {
            case is Cancellation: throw SessionOpeningError.cancelled
            case let reason as UnsupportedOutput: throw SessionOpeningError.unsupported(reason)
            default: throw SessionOpeningError.failed(error)
            }
        }
    }

    /// Whether the streams still have the layout and formats that were approved.
    func hasApprovedLayout() throws -> Bool {
        try hardware.layout(of: device) == layout
    }

    /// Stops and removes everything, but keeps the memory of the processor.
    func release() -> [ReleaseFailure] {
        cleanup.releaseAll()
    }

    /// The streams of a new aggregate device can take a moment to appear.
    private static func waitForStreams(
        of device: AudioObjectID, hardware: any SessionHardware
    ) throws -> StreamLayout {
        for _ in 0..<streamPolls {
            let layout = try hardware.layout(of: device)
            if layout.isReady { return layout }
            hardware.wait(seconds: streamPollSeconds)
        }
        throw SessionError.streamsNotReady
    }

    private struct Cancellation: Error {}
}
