@testable import AudioEngine
import PresetManager
import RealtimeAudio
import SharedModels
@testable import SonoraCLI
import SonoraDSP
import XCTest

final class TerminalTests: XCTestCase {
    func testStartupNeedsAnExplicitPresetAndOptsInToCallsAndHangs() throws {
        XCTAssertEqual(try Arguments(["--help"]), .help)
        XCTAssertEqual(
            try Arguments(["--preset", "A B"]),
            .start(preset: "A B", keepsDuringCalls: false, simulatesHang: false)
        )
        XCTAssertEqual(
            try Arguments(["--keep-during-calls", "--preset", "A"]),
            .start(preset: "A", keepsDuringCalls: true, simulatesHang: false)
        )
        XCTAssertEqual(
            try Arguments(["--preset", "A", "--simulate-hang"]),
            .start(preset: "A", keepsDuringCalls: false, simulatesHang: true)
        )
        XCTAssertEqual(
            try Arguments(["--simulate-hang", "--preset", "A", "--keep-during-calls"]),
            .start(preset: "A", keepsDuringCalls: true, simulatesHang: true)
        )
        for arguments in [
            [], ["--preset"], ["--preset", " "], ["--preset", "--simulate-hang"],
            ["--preset", "A", "--unknown"], ["--preset", "A", "--preset", "B"],
            ["--help", "--preset", "A"], ["--preset", "A", "--simulate-hang", "--simulate-hang"],
        ] {
            XCTAssertThrowsError(try Arguments(arguments)) { error in
                XCTAssertTrue(errorText(error).contains(Arguments.usage))
            }
        }
    }

    func testEachLineGivesOneRequestAndEndOfInputStops() throws {
        XCTAssertEqual(try Command(" preset   A B.json "), .preset("A B.json"))
        XCTAssertEqual(try Command("on"), .on)
        XCTAssertEqual(try Command("off"), .off)
        XCTAssertEqual(try Command("calls keep"), .keepDuringCalls(true))
        XCTAssertEqual(try Command("calls\tpause"), .keepDuringCalls(false))
        XCTAssertEqual(try Command("status"), .status)
        XCTAssertEqual(try Command("retry"), .retry)
        XCTAssertEqual(try Command("stop"), .stop)
        XCTAssertEqual(try Command(nil), .stop)
    }

    func testInvalidCommandsGiveGuidanceInsteadOfARequest() {
        for line in ["", "preset ", "on off", "calls", "calls yes", "stop now", "unknown"] {
            XCTAssertThrowsError(try Command(line)) { error in
                XCTAssertEqual(error as? InputError, .command)
                XCTAssertTrue(errorText(error).contains(Command.guide))
            }
        }
    }

    func testPresetErrorsExplainWhatWentWrong() {
        let errors: [(any Error, String)] = [
            (CocoaError(.fileReadNoSuchFile), "not found"),
            (PresetCodecError.malformedData("bad"), "Malformed preset JSON"),
            (PresetCodecError.unsupportedSchemaVersion(2), "version 2"),
            (PresetCodecError.invalidPreset(.emptyName), "blank"),
            (PresetCodecError.invalidPreset(.notFinite(field: "q")), "finite"),
            (PresetCodecError.invalidPreset(.outOfRange(
                field: "gain", value: 99, allowed: EqualizerBand.gainRange
            )), "Invalid gain"),
            (DSPParameterError.tooManyBands(count: 33, maximum: 32), "at most 32"),
        ]
        for (error, reason) in errors {
            XCTAssertTrue(errorText(error).contains(reason), errorText(error))
        }
    }

    func testStatusAndStopIncludeTheSettingsOutputAndPlaybackCounters() throws {
        var stats = RAStats()
        stats.limitedFrames = 11
        stats.inputDiscontinuities = 3
        stats.outputDiscontinuities = 4
        var counters = PlaybackCounters()
        counters.add(stats)
        counters.record(outputPeak: 0.75)
        counters.record(outputPeak: 0.5)
        let high = try EqualizerBand(frequency: 16_000, gain: 1, q: 1)
        for state in [EngineStatus.equalizing, .stopped(.requested), .stopped(.releaseFailed)] {
            let text = statusText(EngineReport(
                status: state, presetName: "Test", isEqualizerOn: false, keepsDuringCalls: true,
                outputName: "A", sampleRate: 24_000, skippedBands: [high], lastProblem: "tap",
                counters: counters
            ))
            for field in [
                state == .equalizing ? "flat at preset level" : "Stopped", "Test", "EQ off",
                "calls keep",
                "Output \"A\"", "24000.0 Hz", "16000.0 Hz", "tap",
                "limited frames 11", "Highest output 0.75 of 1",
                "input discontinuities 3", "output discontinuities 4",
            ] {
                XCTAssertTrue(text.contains(field), text)
            }
        }
    }

    func testWaitingAndUnchangedStatesGiveAReason() {
        let states: [(EngineStatus, String)] = [
            (.checking(.waitingForPlayback), "playback"),
            (.checking(.silent), "permission"),
            (.equalizing, "Equalizing"),
            (.steppedAside, "microphone"),
            (.unchanged(.noOutput), "no default output"),
            (.unchanged(.unsupported(.hasInputs(name: "A"))), "input streams"),
            (.unchanged(.keepsFailing(retries: false)), "Type retry"),
            (.stopped(.releaseFailed), "release failed"),
        ]
        for (state, reason) in states {
            let text = statusText(EngineReport(
                status: state, presetName: "Test", isEqualizerOn: true, keepsDuringCalls: false,
                outputName: nil, sampleRate: nil, skippedBands: [], lastProblem: nil
            ))
            XCTAssertTrue(text.contains(reason), text)
        }
    }
}
