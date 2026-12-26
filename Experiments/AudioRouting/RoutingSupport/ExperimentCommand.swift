public enum ExperimentCommandError: Error, Equatable, Sendable {
    case missingCommand
    case unknownArgument(String)
    case missingValue(option: String)
    case missingOutput
    case invalidDuration(String)
}

/// What the operator asked the experiment to do.
public enum ExperimentCommand: Equatable, Sendable {
    /// Print the output devices.
    case list
    /// Print the audio settings that a run must not change.
    case snapshot
    case run(RunOptions)

    /// - Throws: `ExperimentCommandError`.
    public init(arguments: [String]) throws {
        guard let name = arguments.first else { throw ExperimentCommandError.missingCommand }
        let options = arguments.dropFirst()
        switch name {
        case "run":
            self = .run(try RunOptions(arguments: options))
        case "list" where options.isEmpty:
            self = .list
        case "snapshot" where options.isEmpty:
            self = .snapshot
        default:
            throw ExperimentCommandError.unknownArgument(
                name == "list" || name == "snapshot" ? options.first ?? name : name
            )
        }
    }
}

public struct RunOptions: Equatable, Sendable {
    public enum Program: Equatable, Sendable {
        /// Capture, and output silence.
        case silent
        /// Check whether Sonora captures its own marker tone.
        case selfCapture
        /// Pass the self-capture check, then play captured audio at several levels.
        case playback
    }

    public static let defaultSeconds = 10.0
    public static let maximumSeconds = 600.0

    public let output: OutputPolicy
    public let program: Program
    public let seconds: Double
    /// Blocks the main thread after starting, to test that the deadline ends the process.
    public let simulatesHang: Bool

    init(arguments: ArraySlice<String>) throws {
        var remaining = arguments
        var targetUID: String?
        var confirmedUID: String?
        var allowsCoexistence = false
        var program = Program.silent
        var seconds = Self.defaultSeconds
        var simulatesHang = false

        while let option = remaining.popFirst() {
            switch option {
            case "--output":
                targetUID = try Self.value(of: option, from: &remaining)
            case "--confirm-physical":
                confirmedUID = try Self.value(of: option, from: &remaining)
            case "--seconds":
                seconds = try Self.duration(Self.value(of: option, from: &remaining))
            case "--self-capture":
                // Playback already includes this check.
                if program == .silent { program = .selfCapture }
            case "--playback":
                program = .playback
            case "--coexistence":
                allowsCoexistence = true
            case "--simulate-hang":
                simulatesHang = true
            default:
                throw ExperimentCommandError.unknownArgument(option)
            }
        }
        guard let targetUID else { throw ExperimentCommandError.missingOutput }
        self.output = OutputPolicy(
            targetUID: targetUID,
            confirmedPhysicalUID: confirmedUID,
            allowsCoexistence: allowsCoexistence
        )
        self.program = program
        self.seconds = seconds
        self.simulatesHang = simulatesHang
    }

    private static func value(
        of option: String,
        from arguments: inout ArraySlice<String>
    ) throws -> String {
        guard let value = arguments.popFirst(), !value.hasPrefix("--") else {
            throw ExperimentCommandError.missingValue(option: option)
        }
        return value
    }

    private static func duration(_ text: String) throws -> Double {
        guard let seconds = Double(text), seconds > 0, seconds <= maximumSeconds else {
            throw ExperimentCommandError.invalidDuration(text)
        }
        return seconds
    }
}
