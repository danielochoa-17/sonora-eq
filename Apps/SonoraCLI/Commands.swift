import Foundation
import PresetManager
import SharedModels
import SonoraDSP

enum InputError: Error, Equatable, CustomStringConvertible {
    case arguments(String)
    case command
    case missingLauncher

    var description: String {
        switch self {
        case .arguments(let reason): "\(reason)\n\(Arguments.usage)"
        case .command: "Unknown or incomplete command. \(Command.guide)"
        case .missingLauncher: "Start the signed bundle with Apps/SonoraCLI/run.py."
        }
    }
}

enum Arguments: Equatable {
    case help
    case start(preset: String, keepsDuringCalls: Bool, simulatesHang: Bool)

    static let usage = """
    Apps/SonoraCLI/run.py --preset FILE [--keep-during-calls] [--simulate-hang]
    Apps/SonoraCLI/run.py --help
    By default Sonora steps aside while a microphone is in use.
    --simulate-hang tests watchdog termination and can interrupt sound.
    \(Command.guide)
    """

    init(_ arguments: [String]) throws(InputError) {
        if arguments == ["--help"] {
            self = .help
            return
        }
        var preset: String?
        var keeps = false
        var hangs = false
        var options = arguments.makeIterator()
        while let option = options.next() {
            switch option {
            case "--preset" where preset == nil:
                guard let path = options.next(), !path.hasPrefix("-"),
                      !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw .arguments("Expected a file after --preset.")
                }
                preset = path
            case "--keep-during-calls" where !keeps: keeps = true
            case "--simulate-hang" where !hangs: hangs = true
            default: throw .arguments("Unknown or repeated argument \(option.debugDescription).")
            }
        }
        guard let preset else { throw .arguments("Choose a preset with --preset FILE.") }
        self = .start(preset: preset, keepsDuringCalls: keeps, simulatesHang: hangs)
    }
}

enum Command: Equatable {
    case preset(String)
    case on, off
    case keepDuringCalls(Bool)
    case status, retry, stop

    static let guide = "Commands are preset FILE, on, off, calls keep, calls pause, status, "
        + "retry and stop."

    init(_ line: String?) throws(InputError) {
        guard let line else {
            self = .stop
            return
        }
        let words = line.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let argument = words.count == 2 ? words[1].trimmingCharacters(in: .whitespaces) : ""
        switch (words.first, argument) {
        case ("preset", let path) where !path.isEmpty: self = .preset(path)
        case ("on", ""): self = .on
        case ("off", ""): self = .off
        case ("calls", "keep"): self = .keepDuringCalls(true)
        case ("calls", "pause"): self = .keepDuringCalls(false)
        case ("status", ""): self = .status
        case ("retry", ""): self = .retry
        case ("stop", ""): self = .stop
        default: throw .command
        }
    }
}

func errorText(_ error: any Error) -> String {
    switch error {
    case CocoaError.fileReadNoSuchFile: "Preset file not found."
    case let error as CocoaError: "Cannot read preset file. \(error.localizedDescription)"
    case PresetCodecError.malformedData: "Malformed preset JSON. Check the fields and types."
    case PresetCodecError.unsupportedSchemaVersion(let version):
        "Unsupported preset schema version \(version)."
    case PresetCodecError.invalidPreset(.emptyName): "The preset name is blank."
    case PresetCodecError.invalidPreset(.notFinite(let field)): "\(field) must be finite."
    case PresetCodecError.invalidPreset(.outOfRange(let field, let value, let allowed)):
        "Invalid \(field) of \(value). Expected \(allowed)."
    case DSPParameterError.tooManyBands(let count, let maximum):
        "Preset has \(count) bands. The engine accepts at most \(maximum)."
    default: String(describing: error)
    }
}
