import CoreAudio
import Foundation
import IOKit.pwr_mgt

/// Reports when the audio conditions of the Mac may have changed.
///
/// A notification only causes a new reading. The events come from comparing two readings, so a
/// repeated or missing detail in a notification does not matter. It works without a session.
public final class AudioObserver: @unchecked Sendable {
    // Unchecked because every mutable property is used only on `queue`.

    public struct Update: Sendable {
        public let snapshot: AudioSnapshot
        /// Never empty.
        public let events: [AudioEvent]
    }

    private typealias Property = (AudioObjectPropertySelector, AudioObjectPropertyScope)

    private static let systemProperties = [
        kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyProcessObjectList,
    ]
    private static let outputProperties: [Property] = [
        (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
        (kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
        (kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput),
        (kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput),
    ]
    private static let processProperties: [Property] = [
        (kAudioProcessPropertyIsRunningInput, kAudioObjectPropertyScopeGlobal),
        (kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal),
        (kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput),
    ]
    /// A device that is being removed can fail while it is read.
    private static let retrySeconds = 0.25

    private let queue = DispatchQueue(label: "sonora.audio-observer")
    private let report: @Sendable (Result<Update, any Error>) -> Void
    private var last: AudioSnapshot?
    private var systemListeners: [Listener] = []
    /// By object, so that only new outputs and processes get a listener.
    private var objectListeners: [AudioObjectID: [Listener]] = [:]
    private var wakeListener: WakeListener?
    private var isReadPending = false

    /// - Parameter report: Receives each change, on a private queue. After a failed reading it
    ///   receives the error, and the reading is repeated until it works.
    public init(report: @escaping @Sendable (Result<Update, any Error>) -> Void) {
        self.report = report
    }

    /// Starts to observe.
    ///
    /// - Returns: The conditions at the start. Later changes are compared with them.
    /// - Throws: `CoreAudioError`.
    public func start() throws -> AudioSnapshot {
        try queue.sync {
            // The listeners come first, so that no change falls between them and the reading.
            systemListeners = try Self.systemProperties.map {
                try listen(to: AudioProperty(AudioSystem.object, $0))
            }
            try updateObjectListeners()
            wakeListener = try WakeListener(queue: queue) { [weak self] in self?.wake() }
            let snapshot = try AudioSystem.snapshot()
            last = snapshot
            return snapshot
        }
    }

    /// Reads the conditions now, without waiting for a notification.
    public static func snapshot() throws -> AudioSnapshot {
        try AudioSystem.snapshot()
    }

    public func stop() {
        queue.sync {
            last = nil
            wakeListener = nil
            objectListeners = [:]
            systemListeners = []
        }
    }

    private func listen(to property: AudioProperty) throws -> Listener {
        try Listener(property, queue: queue) { [weak self] in self?.scheduleReading(after: 0) }
    }

    /// Several notifications usually arrive together, and one reading covers them.
    private func scheduleReading(after seconds: Double) {
        guard last != nil, !isReadPending else { return }
        isReadPending = true
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self else { return }
            isReadPending = false
            readChanges()
        }
    }

    private func readChanges() {
        guard let earlier = last else { return }
        do {
            try updateObjectListeners()
            let snapshot = try AudioSystem.snapshot()
            last = snapshot
            let events = snapshot.events(since: earlier)
            if !events.isEmpty { report(.success(Update(snapshot: snapshot, events: events))) }
        } catch {
            report(.failure(error))
            scheduleReading(after: Self.retrySeconds)
        }
    }

    private func wake() {
        guard let last else { return }
        report(.success(Update(snapshot: last, events: [.wake])))
        scheduleReading(after: 0)
    }

    private func updateObjectListeners() throws {
        var needed: [AudioObjectID: [(AudioObjectPropertySelector, AudioObjectPropertyScope)]] = [:]
        for process in try AudioSystem.processObjects() {
            needed[process] = Self.processProperties
        }
        if let output = try AudioSystem.defaultOutput() { needed[output] = Self.outputProperties }
        objectListeners = objectListeners.filter { needed[$0.key] != nil }
        for (object, properties) in needed where objectListeners[object] == nil {
            do {
                objectListeners[object] = try properties.map {
                    try listen(to: AudioProperty(object, $0.0, scope: $0.1))
                }
            } catch let error as CoreAudioError where error.status == kAudioHardwareBadObjectError {
                // It ended meanwhile, and the change of the list causes another reading.
                continue
            }
        }
    }
}

/// Observes one Core Audio property for as long as it exists.
private final class Listener {
    private let property: AudioProperty
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    init(
        _ property: AudioProperty, queue: DispatchQueue, onChange: @escaping @Sendable () -> Void
    ) throws {
        self.property = property
        self.queue = queue
        block = { _, _ in onChange() }
        var address = property.address
        try CoreAudioError.check(
            AudioObjectAddPropertyListenerBlock(property.object, &address, queue, block),
            "Observing object \(property.object)"
        )
    }

    deinit {
        var address = property.address
        // The object may be gone. A block that still arrives holds no strong reference.
        _ = AudioObjectRemovePropertyListenerBlock(property.object, &address, queue, block)
    }
}

/// Reports each wake of the Mac for as long as it exists.
private final class WakeListener {
    struct RegistrationFailed: Error {}

    private final class Context {
        let onWake: () -> Void
        var connection: io_connect_t = 0

        init(onWake: @escaping () -> Void) {
            self.onWake = onWake
        }
    }

    private let context: Context
    private let port: IONotificationPortRef
    private var notifier: io_object_t

    init(queue: DispatchQueue, onWake: @escaping () -> Void) throws {
        let context = Context(onWake: onWake)
        var port: IONotificationPortRef?
        var notifier: io_object_t = 0
        let connection = IORegisterForSystemPower(
            Unmanaged.passUnretained(context).toOpaque(), &port,
            { client, _, message, argument in
                guard let client else { return }
                let context = Unmanaged<Context>.fromOpaque(client).takeUnretainedValue()
                switch message {
                case WakeListener.canSleep, WakeListener.willSleep:
                    // Without an answer, the Mac waits 30 seconds before it sleeps.
                    IOAllowPowerChange(context.connection, Int(bitPattern: argument))
                case WakeListener.hasPoweredOn:
                    context.onWake()
                default:
                    break
                }
            },
            &notifier
        )
        guard connection != 0, let port else { throw RegistrationFailed() }
        context.connection = connection
        self.context = context
        self.port = port
        self.notifier = notifier
        IONotificationPortSetDispatchQueue(port, queue)
    }

    deinit {
        IODeregisterForSystemPower(&notifier)
        IOServiceClose(context.connection)
        IONotificationPortDestroy(port)
    }

    // Swift does not import these macros from IOMessage.h: iokit_common_msg(code).
    private static let base: UInt32 = 0xE000_0000
    private static let canSleep = base | 0x270
    private static let willSleep = base | 0x280
    private static let hasPoweredOn = base | 0x300
}
