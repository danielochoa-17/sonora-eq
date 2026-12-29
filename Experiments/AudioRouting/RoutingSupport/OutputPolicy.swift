/// What Core Audio reports about an output device.
public struct OutputDevice: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case hardware, virtual, aggregate
    }

    public let uid: String
    public let name: String
    /// Derived from the transport type. A virtual device can claim to be hardware.
    public let kind: Kind
    /// Bundle ID of the plug-in that owns the device, when Core Audio reports one.
    public let owner: String?

    public init(uid: String, name: String, kind: Kind, owner: String?) {
        self.uid = uid
        self.name = name
        self.kind = kind
        self.owner = owner
    }
}

public enum OutputPolicyError: Error, Equatable, Sendable {
    case targetNotFound(uid: String)
    case notPhysical(name: String)
    case unknownOwner(name: String, owner: String?)
    case notDefault(target: String, defaultOutput: String)
}

extension OutputPolicyError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .targetNotFound(let uid):
            "No output device has the UID \(uid). Use the list command to see the devices."
        case .notPhysical(let name):
            "\(name) is a virtual or aggregate device. Choose a physical output."
        case .unknownOwner(let name, let owner):
            "\(name) belongs to \(owner ?? "an unknown plug-in"). It may be virtual. "
                + "If it is physical hardware, repeat its UID with --confirm-physical."
        case .notDefault(let target, let defaultOutput):
            "The default output is \(defaultOutput), not \(target). "
                + "Close other equalizers and select \(target) in Sound settings."
        }
    }
}

/// Decides whether a run may send audio to a device.
public struct OutputPolicy: Equatable, Sendable {
    private static let trustedOwnerPrefix = "com.apple."
    /// Plug-ins whose devices look like hardware but are virtual. Confirmation cannot allow them.
    private static let virtualDeviceOwners: Set = ["com.bitgapp.eqmac.driver"]

    public let targetUID: String
    public let confirmedPhysicalUID: String?
    /// Lets the default output differ from the target. It never relaxes the target checks.
    public let allowsCoexistence: Bool

    public init(targetUID: String, confirmedPhysicalUID: String?, allowsCoexistence: Bool) {
        self.targetUID = targetUID
        self.confirmedPhysicalUID = confirmedPhysicalUID
        self.allowsCoexistence = allowsCoexistence
    }

    /// - Throws: `OutputPolicyError`.
    public func approvedTarget(
        among devices: [OutputDevice],
        defaultUID: String
    ) throws -> OutputDevice {
        guard let target = devices.first(where: { $0.uid == targetUID }) else {
            throw OutputPolicyError.targetNotFound(uid: targetUID)
        }
        let isKnownVirtual = target.owner.map(Self.virtualDeviceOwners.contains) ?? false
        guard target.kind == .hardware, !isKnownVirtual else {
            throw OutputPolicyError.notPhysical(name: target.name)
        }
        let hasTrustedOwner = target.owner?.hasPrefix(Self.trustedOwnerPrefix) ?? false
        guard hasTrustedOwner || confirmedPhysicalUID == target.uid else {
            throw OutputPolicyError.unknownOwner(name: target.name, owner: target.owner)
        }
        guard allowsCoexistence || target.uid == defaultUID else {
            let defaultName = devices.first { $0.uid == defaultUID }?.name ?? defaultUID
            throw OutputPolicyError.notDefault(target: target.name, defaultOutput: defaultName)
        }
        return target
    }
}
