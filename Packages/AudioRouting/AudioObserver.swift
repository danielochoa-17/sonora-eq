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

    /// Core Audio can give the ID of an object that ended to a new one, so the ID is not enough.
    private struct ObservedObject: Hashable {
        let id: AudioObjectID
        /// The UID of a device or the PID of a process. A stream has none.
        let identity: String?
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
        (kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput),
    ]
    private static let streamProperties: [Property] = [
        (kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal),
    ]
    private static let processProperties: [Property] = [
        (kAudioProcessPropertyIsRunningInput, kAudioObjectPropertyScopeGlobal),
        (kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal),
        (kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput),
    ]
    /// A device that is being removed can fail while it is read.
    private static let retrySeconds = 0.25
    /// Its value on `queue` is the observer that the queue belongs to.
    private static let owner = DispatchSpecificKey<ObjectIdentifier>()

    private let queue = DispatchQueue(label: "sonora.audio-observer")
    private let report: @Sendable (Result<Update, any Error>) -> Void
    private var last: AudioSnapshot?
    private var systemListeners: [Listener] = []
    /// By object, so that only new outputs and processes get a listener.
    private var objectListeners: [ObservedObject: [Listener]] = [:]
    private var wakeListener: WakeListener?
    private var pendingReading: DispatchTime?

    /// - Parameter report: Receives each change, on a private queue. It may call `stop`, but must
    ///   not wait for a thread that could be calling this observer. After a failed reading it
    ///   receives the error, and the reading is repeated until it works.
    public init(report: @escaping @Sendable (Result<Update, any Error>) -> Void) {
        self.report = report
        queue.setSpecific(key: Self.owner, value: ObjectIdentifier(self))
    }

    /// Starts to observe.
    ///
    /// - Returns: The conditions at the start. Later changes are compared with them.
    /// - Throws: `CoreAudioError`.
    public func start() throws -> AudioSnapshot {
        try onQueue {
            do {
                // The listeners come first, so that no change falls between them and the reading.
                let isComplete = try updateListeners()
                wakeListener = try WakeListener(queue: queue) { [weak self] in self?.wake() }
                let (snapshot, isFullyRead) = try AudioSystem.read()
                last = snapshot
                if !isComplete || !isFullyRead { scheduleReading(after: Self.retrySeconds) }
                return snapshot
            } catch {
                clear()
                throw error
            }
        }
    }

    /// Reads the conditions now, without waiting for a notification.
    public static func snapshot() throws -> AudioSnapshot {
        try AudioSystem.read().snapshot
    }

    public func stop() {
        onQueue { clear() }
    }

    deinit {
        // On the queue, so that no wake callback is running while its listener goes away.
        stop()
    }

    private func clear() {
        last = nil
        pendingReading = nil
        wakeListener = nil
        objectListeners = [:]
        systemListeners = []
    }

    /// Runs at once if the caller is already on the queue, where waiting for it would never end.
    private func onQueue<Value>(_ body: () throws -> Value) rethrows -> Value {
        if DispatchQueue.getSpecific(key: Self.owner) == ObjectIdentifier(self) {
            return try body()
        }
        return try queue.sync(execute: body)
    }

    private func listen(to property: AudioProperty) throws -> Listener {
        try Listener(property, queue: queue) { [weak self] in self?.scheduleReading(after: 0) }
    }

    /// Several notifications usually arrive together, and one reading covers them.
    private func scheduleReading(after seconds: Double) {
        let time = DispatchTime.now() + seconds
        // An earlier reading replaces a later one, so that a retry never delays a notification.
        guard last != nil, pendingReading.map({ time < $0 }) ?? true else { return }
        pendingReading = time
        queue.asyncAfter(deadline: time) { [weak self] in
            guard let self, pendingReading == time else { return }
            pendingReading = nil
            readChanges()
        }
    }

    private func readChanges() {
        guard let earlier = last else { return }
        do {
            let isComplete = try updateListeners()
            let (snapshot, isFullyRead) = try AudioSystem.read()
            last = snapshot
            if !isComplete || !isFullyRead { scheduleReading(after: Self.retrySeconds) }
            let events = snapshot.events(since: earlier)
            if !events.isEmpty { report(.success(Update(snapshot: snapshot, events: events))) }
        } catch {
            report(.failure(error))
            scheduleReading(after: Self.retrySeconds)
        }
    }

    private func wake() {
        reportInterruption(.wake)
    }

    /// Core Audio forgets every listener when it starts again.
    private func serviceRestarted() {
        systemListeners = []
        objectListeners = [:]
        reportInterruption(.serviceRestarted)
    }

    /// The IDs of earlier streams are then invalid, even if a new stream has the same one.
    private func streamsReplaced() {
        objectListeners = objectListeners.filter { $0.key.identity != nil }
        scheduleReading(after: 0)
    }

    private func reportInterruption(_ event: AudioEvent) {
        guard let last else { return }
        report(.success(Update(snapshot: last, events: [event])))
        scheduleReading(after: 0)
    }

    /// - Returns: Whether everything is observed. An object that is ending cannot be, and neither
    ///   can one that is not ready yet, so another reading must follow.
    private func updateListeners() throws -> Bool {
        if systemListeners.isEmpty {
            let restart = AudioProperty(
                AudioSystem.object, kAudioHardwarePropertyServiceRestarted
            )
            // First, because a restart removes the listeners that were added before it.
            let restartListener = try Listener(restart, queue: queue) { [weak self] in
                self?.serviceRestarted()
            }
            systemListeners = try [restartListener] + Self.systemProperties.map {
                try listen(to: AudioProperty(AudioSystem.object, $0))
            }
        }
        var isComplete = true
        var current: Set<ObservedObject> = []
        for process in try AudioSystem.processObjects() {
            isComplete = try unlessGone {
                let pid = try AudioSystem.pid(of: process)
                let object = ObservedObject(id: process, identity: "\(pid)")
                current.insert(object)
                try observe(object, Self.processProperties)
            } && isComplete
        }
        if let output = try AudioSystem.defaultOutput() {
            isComplete = try unlessGone {
                let uid = try AudioSystem.uid(of: output)
                let object = ObservedObject(id: output, identity: uid)
                current.insert(object)
                // Before its streams are read, so that no new stream is missed.
                try observe(object, Self.outputProperties)
                for stream in try AudioSystem.streamObjects(
                    of: output, scope: kAudioObjectPropertyScopeOutput
                ) {
                    let object = ObservedObject(id: stream, identity: nil)
                    current.insert(object)
                    try observe(object, Self.streamProperties)
                }
            } && isComplete
        }
        objectListeners = objectListeners.filter { current.contains($0.key) }
        return isComplete
    }

    private func observe(_ object: ObservedObject, _ properties: [Property]) throws {
        guard objectListeners[object] == nil else { return }
        objectListeners[object] = try properties.map {
            let property = AudioProperty(object.id, $0.0, scope: $0.1)
            guard $0.0 == kAudioDevicePropertyStreams else { return try listen(to: property) }
            return try Listener(property, queue: queue) { [weak self] in self?.streamsReplaced() }
        }
    }

    /// - Returns: False if Core Audio does not know the object that `body` uses.
    private func unlessGone(_ body: () throws -> Void) throws -> Bool {
        do {
            try body()
            return true
        } catch let error as CoreAudioError where error.status == kAudioHardwareBadObjectError {
            return false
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
