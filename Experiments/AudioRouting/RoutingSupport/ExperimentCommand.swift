public enum ExperimentCommandError: Error, Equatable, Sendable {
    case missingCommand
    case unknownArgument(String)
    case missingValue(option: String)
    case missingOutput
    case invalidDuration(String)
    case invalidCount(String)
    case conflictingOption(String)
    case missingRequirement(option: String, needs: String)
    /// - Parameter seconds: Longest duration that the options allow.
    case runTooLong(seconds: Double)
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
        /// Capture without muting the original, and output silence.
        case unmuted(checksPermission: Bool)
        /// Confirm capture without muting, then rebuild with a muting tap and play.
        case confirmThenMute
        /// Confirm capture without muting, then make the same tap mute and play.
        case liveMute
        /// Confirm capture, then mute with a second tap while the first session keeps running.
        /// Without evidence to wait for, nothing plays.
        case secondTap(playingAfter: MuteEvidence?)
        /// Confirm capture, then open several muting sessions that follow the default output.
        case rebuild(count: Int)

        /// How the first session treats the original sound.
        public var firstTapMode: TapMode {
            switch self {
            case .silent, .selfCapture, .playback: .mutedWhenTapped
            case .unmuted, .confirmThenMute, .liveMute, .secondTap, .rebuild: .unmuted
            }
        }

        /// Whether the program mutes the original only after confirming capture.
        var confirmsBeforeMuting: Bool {
            switch self {
            case .silent, .selfCapture, .playback, .unmuted: false
            case .confirmThenMute, .liveMute, .secondTap, .rebuild: true
            }
        }
    }

    public static let defaultSeconds = 10.0
    public static let maximumSeconds = 600.0
    static let maximumRebuilds = 20

    public let output: OutputPolicy
    public let program: Program
    public let seconds: Double
    /// Blocks the main thread after starting, to test that the deadline ends the process.
    public let simulatesHang: Bool
    /// Asks the aggregate device for zero input channels from the physical output.
    public let disablesDeviceInputs: Bool

    init(arguments: ArraySlice<String>) throws {
        var remaining = arguments
        var targetUID: String?
        var confirmedUID: String?
        var allowsCoexistence = false
        var program = Program.silent
        var seconds = Self.defaultSeconds
        var simulatesHang = false
        var disablesDeviceInputs = false
        var checksPermission = false
        var playOption: (name: String, evidence: MuteEvidence)?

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
                if program != .playback {
                    program = try Self.replace(program, with: .selfCapture, option: option)
                }
            case "--playback":
                program = try Self.replace(
                    program == .selfCapture ? .silent : program, with: .playback, option: option
                )
            case "--unmuted":
                program = try Self.replace(
                    program, with: .unmuted(checksPermission: false), option: option
                )
            case "--confirm-then-mute":
                program = try Self.replace(program, with: .confirmThenMute, option: option)
            case "--live-mute":
                program = try Self.replace(program, with: .liveMute, option: option)
            case "--second-tap":
                program = try Self.replace(
                    program, with: .secondTap(playingAfter: nil), option: option
                )
            case "--play", "--play-early":
                guard playOption == nil || playOption?.name == option else {
                    throw ExperimentCommandError.conflictingOption(option)
                }
                playOption = (option, option == "--play" ? .firstSignal : .firstCallback)
            case "--rebuild":
                let count = try Self.count(Self.value(of: option, from: &remaining))
                program = try Self.replace(
                    program, with: .rebuild(count: count), option: option
                )
            case "--check-permission":
                checksPermission = true
            case "--zero-input":
                disablesDeviceInputs = true
            case "--coexistence":
                allowsCoexistence = true
            case "--simulate-hang":
                simulatesHang = true
            default:
                throw ExperimentCommandError.unknownArgument(option)
            }
        }
        guard let targetUID else { throw ExperimentCommandError.missingOutput }
        if checksPermission {
            guard case .unmuted = program else {
                throw ExperimentCommandError.missingRequirement(
                    option: "--check-permission", needs: "--unmuted"
                )
            }
            program = .unmuted(checksPermission: true)
        }
        if let playOption {
            guard case .secondTap = program else {
                throw ExperimentCommandError.missingRequirement(
                    option: playOption.name, needs: "--second-tap"
                )
            }
            program = .secondTap(playingAfter: playOption.evidence)
        }
        if program.confirmsBeforeMuting {
            // Another equalizer could play its own copy, and the hang test covers one session.
            if allowsCoexistence {
                throw ExperimentCommandError.conflictingOption("--coexistence")
            }
            if simulatesHang { throw ExperimentCommandError.conflictingOption("--simulate-hang") }
        }
        if case .rebuild = program {
            let longest = SessionDirector.longestDuration(program: program, seconds: seconds)
            guard longest <= Self.maximumSeconds else {
                throw ExperimentCommandError.runTooLong(seconds: longest)
            }
        }
        self.output = OutputPolicy(
            targetUID: targetUID,
            confirmedPhysicalUID: confirmedUID,
            allowsCoexistence: allowsCoexistence
        )
        self.program = program
        self.seconds = seconds
        self.simulatesHang = simulatesHang
        self.disablesDeviceInputs = disablesDeviceInputs
    }

    /// Only one program can be chosen. Silent is the default, so anything can replace it.
    private static func replace(
        _ current: Program,
        with next: Program,
        option: String
    ) throws -> Program {
        guard current == .silent || current == next else {
            throw ExperimentCommandError.conflictingOption(option)
        }
        return next
    }

    private static func count(_ text: String) throws -> Int {
        guard let count = Int(text), (1...maximumRebuilds).contains(count) else {
            throw ExperimentCommandError.invalidCount(text)
        }
        return count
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
