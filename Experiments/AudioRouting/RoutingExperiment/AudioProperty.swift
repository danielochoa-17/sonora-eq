import CoreAudio
import Foundation

struct CoreAudioError: Error, CustomStringConvertible {
    let operation: String
    let status: OSStatus

    var description: String {
        "\(operation) failed with Core Audio status \(status)"
    }

    static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else {
            throw CoreAudioError(operation: operation, status: status)
        }
    }
}

/// Reads or replaces one Core Audio property.
struct AudioProperty {
    let object: AudioObjectID
    var address: AudioObjectPropertyAddress

    init(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) {
        self.object = object
        address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain
        )
    }

    private var operation: String {
        let code = address.mSelector
        let text = [24, 16, 8, 0].map { String(UnicodeScalar(UInt8((code >> $0) & 0xFF))) }
        return "Reading property '\(text.joined())' of object \(object)"
    }

    var exists: Bool {
        withUnsafePointer(to: address) { AudioObjectHasProperty(object, $0) }
    }

    /// Reads a fixed-size value. `initial` sets the type and size.
    func value<Value: BitwiseCopyable>(_ initial: Value) throws -> Value {
        var address = address
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        try CoreAudioError.check(
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), operation
        )
        return value
    }

    func string() throws -> String {
        try object(as: CFString.self) as String
    }

    func dictionary() throws -> [String: Any] {
        try object(as: CFDictionary.self) as? [String: Any] ?? [:]
    }

    func tapDescription() throws -> CATapDescription {
        try object(as: CATapDescription.self)
    }

    /// Returns the status instead of throwing, because the status itself is evidence.
    func write(_ description: CATapDescription) -> OSStatus {
        var address = address
        return withExtendedLifetime(description) {
            var value = Unmanaged.passUnretained(description)
            return AudioObjectSetPropertyData(
                object, &address, 0, nil,
                UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), &value
            )
        }
    }

    /// Reads a Core Foundation object, which the caller owns.
    private func object<Object: AnyObject>(as type: Object.Type) throws -> Object {
        var address = address
        var value: Unmanaged<Object>?
        var size = UInt32(MemoryLayout<Unmanaged<Object>?>.size)
        try CoreAudioError.check(
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value), operation
        )
        guard let value else {
            throw CoreAudioError(operation: operation, status: kAudioHardwareUnspecifiedError)
        }
        return value.takeRetainedValue()
    }

    func objects() throws -> [AudioObjectID] {
        var address = address
        var size = try dataSize()
        var objects = [AudioObjectID](
            repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioObjectID>.size
        )
        guard !objects.isEmpty else { return [] }
        try CoreAudioError.check(
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, &objects), operation
        )
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    /// Channel count of each buffer in a stream configuration.
    func channelsPerBuffer() throws -> [Int] {
        var address = address
        var size = try dataSize()
        guard size > 0 else { return [] }
        let data = UnsafeMutableRawPointer.allocate(
            byteCount: max(Int(size), MemoryLayout<AudioBufferList>.size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { data.deallocate() }
        try CoreAudioError.check(
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, data), operation
        )
        let list = UnsafeMutableAudioBufferListPointer(
            data.assumingMemoryBound(to: AudioBufferList.self)
        )
        return list.map { Int($0.mNumberChannels) }
    }

    private func dataSize() throws -> UInt32 {
        var address = address
        var size: UInt32 = 0
        try CoreAudioError.check(
            AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size), operation
        )
        return size
    }
}
