/// What Core Audio reports about a device.
public struct AudioDevice: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case hardware, virtual, aggregate
    }

    /// Plug-ins whose devices look like hardware but are virtual.
    private static let virtualDeviceOwners: Set = ["com.bitgapp.eqmac.driver"]
    private static let trustedOwnerPrefix = "com.apple."

    public let uid: String
    public let name: String
    /// Derived from the transport type. A virtual device can claim to be hardware.
    public let kind: Kind
    /// Bundle ID of the plug-in that owns the device, when Core Audio reports one.
    public let owner: String?
    public let inputStreams: Int

    public init(uid: String, name: String, kind: Kind, owner: String?, inputStreams: Int) {
        self.uid = uid
        self.name = name
        self.kind = kind
        self.owner = owner
        self.inputStreams = inputStreams
    }

    /// An aggregate device is not virtual, because it can contain a microphone.
    var isVirtual: Bool {
        kind == .virtual || owner.map(Self.virtualDeviceOwners.contains) ?? false
    }

    /// Checks that Sonora may play on this device. No property proves that a device is physical,
    /// so an unknown owner is refused.
    public func validateAsOutput() throws(UnsupportedOutput) {
        guard kind == .hardware, !isVirtual else {
            throw UnsupportedOutput.notPhysical(name: name)
        }
        guard owner?.hasPrefix(Self.trustedOwnerPrefix) ?? false else {
            throw UnsupportedOutput.unknownOwner(name: name, owner: owner)
        }
        // Captured audio could not be told from a microphone.
        guard inputStreams == 0 else {
            throw UnsupportedOutput.hasInputs(name: name)
        }
    }
}

/// Why Sonora leaves the audio of an output unchanged.
public enum UnsupportedOutput: Error, Equatable, Sendable {
    case notPhysical(name: String)
    case unknownOwner(name: String, owner: String?)
    case hasInputs(name: String)
    /// The channels of each buffer do not contain an unambiguous stereo pair.
    case unexpectedStreams(inputChannels: [Int], outputChannels: [Int])
    case unexpectedFormat
}
