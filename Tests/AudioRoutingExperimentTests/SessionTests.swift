import CoreAudio
import RealtimeCore
import RoutingSupport
import XCTest

private typealias Levels = SessionDirector.Levels

private let quiet = Levels(input: 0, output: 0, markerInInput: 0, isContinuous: true)
private let reference = Levels(input: 0.1, output: 0, markerInInput: 0, isContinuous: true)
private let marker = Levels(input: 0, output: 0.03, markerInInput: 0, isContinuous: true)
private let capturedMarker = Levels(input: 0.03, output: 0.03, markerInInput: 0.03, isContinuous: true)

final class SessionDirectorTests: XCTestCase {
    func testSilentRunNeverPlaysCapturedAudio() {
        var session = Simulation(.silent, seconds: 2)
        XCTAssertEqual(session.run { _, _ in reference }, .completed)
        XCTAssertEqual(session.played, [.silent])
        XCTAssertEqual(session.time, 2, accuracy: 0.11)
    }

    func testSelfCaptureCheckPasses() {
        var session = Simulation(.selfCapture, seconds: 10)
        XCTAssertEqual(session.run(cooperate), .completed)
        XCTAssertEqual(session.played, [.silent, .marker, .silent])
    }

    func testPlaybackFollowsCheckAndCoversEveryLevel() {
        var session = Simulation(.playback, seconds: 60)
        XCTAssertEqual(session.run(cooperate), .completed)
        XCTAssertEqual(session.played, [
            .silent, .marker, .silent,
            .captured(gain: 1), .captured(gain: 0.1), .captured(gain: 0), .captured(gain: 1),
        ])
        XCTAssertLessThan(
            session.time, SessionDirector.longestDuration(program: .playback, seconds: 60)
        )
    }

    func testCapturedMarkerEndsRunBeforePlayback() {
        var session = Simulation(.playback, seconds: 10)
        let ending = session.run { playback, instruction in
            playback == .marker ? capturedMarker : cooperate(playback, instruction)
        }
        XCTAssertEqual(ending, .selfCaptured)
        XCTAssertEqual(session.played, [.silent, .marker, .silent])
    }

    func testLateMarkerEndsRunBeforePlayback() {
        var session = Simulation(.playback, seconds: 10)
        let ending = session.run { playback, instruction in
            instruction.hasPrefix("Checking") ? capturedMarker : cooperate(playback, instruction)
        }
        XCTAssertEqual(ending, .selfCaptured)
        XCTAssertEqual(session.played, [.silent, .marker, .silent])
    }

    func testInterruptedCaptureDuringMarkerIsInconclusive() {
        let stalled = Levels(input: 0, output: 0, markerInInput: 0, isContinuous: false)
        var session = Simulation(.playback, seconds: 10)
        let ending = session.run { playback, instruction in
            playback == .marker ? stalled : cooperate(playback, instruction)
        }
        guard case .inconclusive = ending else { return XCTFail("Expected inconclusive") }
        XCTAssertEqual(session.played, [.silent, .marker])
    }

    func testCoexistenceNeverPlaysUnchangedAudio() {
        var session = Simulation(.playback, seconds: 12, isCoexisting: true)
        XCTAssertEqual(session.run(cooperate), .completed)
        XCTAssertEqual(session.played, [
            .silent, .marker, .silent,
            .captured(gain: 0.1), .captured(gain: 0), .captured(gain: 0.1),
        ])
    }

    func testUnmutedRunNeverRequestsPlayback() {
        var session = Simulation(.unmuted(checksPermission: false), seconds: 2)
        XCTAssertEqual(session.run { _, _ in reference }, .completed)
        XCTAssertEqual(session.played, [.silent])
    }

    func testConfirmationNeedsOneSecondOfSignal() {
        let programs: [RunOptions.Program] = [
            .confirmThenMute, .liveMute, .secondTap(playingAfter: .firstSignal), .rebuild(count: 2),
        ]
        for program in programs {
            var session = Simulation(program, seconds: 10)
            XCTAssertEqual(session.run { _, _ in reference }, .completed)
            XCTAssertEqual(session.time, 1.1, accuracy: 0.11)
            XCTAssertEqual(session.played, [.silent])
        }
    }

    func testInterruptedCaptureDoesNotConfirm() {
        let broken = Levels(input: 0.1, output: 0, markerInInput: 0, isContinuous: false)
        var session = Simulation(.confirmThenMute, seconds: 10)
        guard case .inconclusive = session.run({ _, _ in broken }) else {
            return XCTFail("Expected inconclusive")
        }
    }

    func testBadStreakEndsOnlyAfterFiveInARow() {
        var streak = BadStreak()
        for _ in 0..<3 {
            for _ in 0..<4 { XCTAssertFalse(streak.add(isGood: false)) }
            XCTAssertFalse(streak.add(isGood: true))
        }
        for _ in 0..<4 { XCTAssertFalse(streak.add(isGood: false)) }
        XCTAssertTrue(streak.add(isGood: false))
    }

    func testShortSoundDoesNotConfirm() {
        var session = Simulation(.confirmThenMute, seconds: 10)
        var updates = 0
        let ending = session.run { _, _ in
            updates += 1
            return updates % 8 == 0 ? quiet : reference
        }
        guard case .inconclusive = ending else { return XCTFail("Expected inconclusive") }
        XCTAssertEqual(session.played, [.silent])
    }

    func testBoundedPlaybackCannotGrowIfSonoraCapturesItself() {
        var session = Simulation(.boundedPlayback(seconds: 3))
        XCTAssertEqual(session.run { _, _ in reference }, .completed)
        XCTAssertEqual(session.time, 3, accuracy: 0.11)
        XCTAssertEqual(session.played, [.silent, .captured(gain: SessionDirector.boundedGain)])
        // Worst case: every pass is captured again. The sum must not exceed the original.
        let gain = SessionDirector.boundedGain
        XCTAssertLessThanOrEqual(gain / (1 - gain), 1)
    }

    func testUnmutedTapAllowsOnlySilence() {
        for playback in [SessionDirector.Playback.marker, .captured(gain: 0.1)] {
            XCTAssertFalse(TapMode.unmuted.allows(playback))
            XCTAssertTrue(TapMode.mutedWhenTapped.allows(playback))
            XCTAssertTrue(TapMode.unmuted.allows(playback, isMutedElsewhere: true))
        }
        XCTAssertTrue(TapMode.unmuted.allows(.silent))
    }

    func testMissingOrEndlessReferenceIsInconclusive() {
        for levels in [quiet, reference] {
            var session = Simulation(.playback, seconds: 10)
            guard case .inconclusive = session.run({ _, _ in levels }) else {
                return XCTFail("Expected inconclusive for \(levels)")
            }
            XCTAssertEqual(session.played, [.silent])
        }
    }
}

final class SessionSupportTests: XCTestCase {
    private struct StepError: Error {}

    func testCleanupRunsInReverseAndContinuesAfterFailure() {
        var released: [String] = []
        var cleanup = CleanupStack()
        cleanup.add("tap") { released.append("tap") }
        cleanup.add("device") {
            released.append("device")
            throw StepError()
        }
        cleanup.add("callback") { released.append("callback") }
        XCTAssertEqual(cleanup.releaseAll().map(\.step), ["device"])
        XCTAssertEqual(released, ["callback", "device", "tap"])
        XCTAssertTrue(cleanup.releaseAll().isEmpty)
        XCTAssertEqual(released.count, 3)
    }

    func testStateNamesEachChange() {
        let before = AudioState(settings: ["volume": "0.5", "rate": "48000", "old": "1"])
        let after = AudioState(settings: ["volume": "0.6", "rate": "48000", "new": "2"])
        XCTAssertEqual(after.changes(since: before), [
            "new: absent -> 2", "old: 1 -> absent", "volume: 0.5 -> 0.6",
        ])
        XCTAssertTrue(before.changes(since: before).isEmpty)
    }

    func testSettledStateRetriesErrorsAndReportsThem() throws {
        let before = AudioState(settings: ["rate": "48000"])
        let changed = AudioState(settings: ["rate": "44100"])
        let success = try settle(before, [.failure(StepError()), .success(changed), .success(before)])
        XCTAssertEqual(success.changes, [])
        XCTAssertEqual(success.errors, 1)
        XCTAssertEqual(success.retries, 2)

        let different = try settle(before, [.success(changed), .success(changed), .success(changed)])
        XCTAssertEqual(different.changes, ["rate: 48000 -> 44100"])

        let failures = [Result<AudioState, any Error>](repeating: .failure(StepError()), count: 3)
        XCTAssertThrowsError(try settle(before, failures)) { XCTAssertTrue($0 is StepError) }
    }

    /// Reads one scripted result for each attempt.
    private func settle(
        _ before: AudioState,
        _ results: [Result<AudioState, any Error>]
    ) throws -> (changes: [String], errors: Int, retries: Int) {
        var remaining = results[...]
        var errors = 0
        var retries = 0
        let changes = try AudioState.settledChanges(
            since: before,
            read: { try XCTUnwrap(remaining.popFirst()).get() },
            reportError: { _ in errors += 1 },
            retry: {
                retries += 1
                return retries < results.count
            }
        )
        return (changes, errors, retries)
    }

    func testDriftCompensationNeedsTheExpectedTap() {
        func composition(_ taps: [(uid: String, drift: Int)]) -> [String: Any] {
            [kAudioAggregateDeviceTapListKey: taps.map {
                [kAudioSubTapUIDKey: $0.uid, kAudioSubTapDriftCompensationKey: $0.drift] as [String: Any]
            }]
        }
        func isAccepted(_ taps: [(uid: String, drift: Int)]) -> Bool {
            AggregateComposition.compensatesDrift(composition(taps), tapUID: "tap")
        }
        XCTAssertTrue(isAccepted([("tap", 1)]))
        XCTAssertFalse(isAccepted([("tap", 0)]))
        XCTAssertFalse(isAccepted([("other", 1)]))
        XCTAssertFalse(isAccepted([("tap", 1), ("other", 1)]))
        XCTAssertFalse(AggregateComposition.compensatesDrift([:], tapUID: "tap"))
    }

    func testLayoutMapsStereoToFirstOutputPair() throws {
        let interleaved = try layout(input: [2], output: [4]).route()
        XCTAssertEqual(interleaved.inputRight.buffer, 0)
        XCTAssertEqual(interleaved.inputRight.channel, 1)
        XCTAssertEqual(interleaved.outputRight.channel, 1)

        let separate = try layout(input: [1, 1], output: [1, 1]).route()
        XCTAssertEqual(separate.inputRight.buffer, 1)
        XCTAssertEqual(separate.outputRight.buffer, 1)
        XCTAssertEqual(separate.outputRight.channel, 0)
    }

    func testDisabledInputsNeedTheExpectedOutput() {
        func composition(_ outputs: [[String: Any]]) -> [String: Any] {
            [kAudioAggregateDeviceSubDeviceListKey: outputs]
        }
        func isAccepted(_ outputs: [[String: Any]]) -> Bool {
            AggregateComposition.disablesInputs(composition(outputs), outputUID: "pods")
        }
        func output(_ uid: String, _ channels: Int) -> [String: Any] {
            [kAudioSubDeviceUIDKey: uid, kAudioSubDeviceInputChannelsKey: channels]
        }
        XCTAssertTrue(isAccepted([output("pods", 0)]))
        XCTAssertFalse(isAccepted([output("pods", 1)]))
        XCTAssertFalse(isAccepted([output("other", 0)]))
        XCTAssertFalse(isAccepted([output("pods", 0), output("other", 0)]))
        XCTAssertFalse(isAccepted([[kAudioSubDeviceUIDKey: "pods"]]))
        XCTAssertFalse(AggregateComposition.disablesInputs([:], outputUID: "pods"))
    }

    func testDeviceInputsAreAcceptedOnlyWhenDisabledAndAbsent() throws {
        let route = try layout(deviceInputs: 1, disabled: true, input: [2], output: [2]).route()
        XCTAssertEqual(route.inputBufferCount, 1)
        assertRejected(
            layout(deviceInputs: 1, input: [2], output: [2]),
            .ambiguousInput(deviceInputStreams: 1)
        )
        // Two mono buffers could be a microphone and half of something else.
        for input in [[1, 2], [2, 1], [1, 1], [1], []] {
            assertRejected(
                layout(deviceInputs: 1, disabled: true, input: input, output: [2]),
                .unsupportedInput(channelsPerBuffer: input)
            )
        }
    }

    func testLayoutRejectsMicrophonesAndUnsupportedStreams() {
        assertRejected(
            layout(deviceInputs: 1, input: [1, 2], output: [2]),
            .ambiguousInput(deviceInputStreams: 1)
        )
        assertRejected(
            layout(input: [2, 2], output: [2]), .unsupportedInput(channelsPerBuffer: [2, 2])
        )
        assertRejected(layout(input: [2], output: [1]), .unsupportedOutput(channelsPerBuffer: [1]))
        assertRejected(layout(input: [2], output: []), .unsupportedOutput(channelsPerBuffer: []))
    }

    private func layout(
        deviceInputs: Int = 0,
        disabled: Bool = false,
        input: [Int],
        output: [Int]
    ) -> StreamLayout {
        StreamLayout(
            deviceInputStreams: deviceInputs, deviceInputsDisabled: disabled,
            inputChannels: input, outputChannels: output
        )
    }

    private func assertRejected(
        _ layout: StreamLayout,
        _ expected: StreamLayoutError,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try layout.route(), line: line) {
            XCTAssertEqual($0 as? StreamLayoutError, expected, line: line)
        }
    }
}

/// An operator who follows each instruction.
private func cooperate(_ playback: SessionDirector.Playback, _ instruction: String) -> Levels {
    if playback == .marker { return marker }
    let isQuiet = instruction.hasPrefix("Stop") || instruction.hasPrefix("Checking")
    return isQuiet ? quiet : reference
}

/// Drives a director with synthetic time and levels.
private struct Simulation {
    private var director: SessionDirector
    private(set) var played: [SessionDirector.Playback] = [.silent]
    private(set) var time = 0.0

    init(_ program: RunOptions.Program, seconds: Double, isCoexisting: Bool = false) {
        self.init(SessionDirector(
            program: program, seconds: seconds, isCoexisting: isCoexisting
        ))
    }

    init(_ director: SessionDirector) {
        self.director = director
    }

    /// Returns nil if the director exceeds any allowed duration.
    mutating func run(
        _ levels: (SessionDirector.Playback, String) -> Levels
    ) -> SessionDirector.Ending? {
        while time < 1_000 {
            time += 0.1
            let current = played.last ?? .silent
            switch director.update(time: time, levels: levels(current, director.instruction)) {
            case .end(let ending):
                return ending
            case .play(let next):
                if next != current { played.append(next) }
            }
        }
        return nil
    }
}

final class SustainedCaptureTests: XCTestCase {
    func testOneReadingWithSoundIsNotEnough() {
        var capture = SustainedCapture()
        XCTAssertFalse(capture.isCapturing)
        XCTAssertFalse(capture.add(input: 0.5, isContinuous: true))
        for _ in 0..<4 { XCTAssertFalse(capture.add(input: 0, isContinuous: true)) }
        XCTAssertFalse(capture.isCapturing)
        XCTAssertTrue(capture.add(input: 0, isContinuous: true))
    }

    func testShortPauseIsAccepted() {
        var capture = SustainedCapture()
        for input: Float in [0.5, 0, 0, 0.5] {
            XCTAssertFalse(capture.add(input: input, isContinuous: true))
        }
        XCTAssertTrue(capture.isCapturing)
        XCTAssertEqual(capture.readings, 4)
        XCTAssertEqual(capture.readingsWithSignal, 2)
    }

    func testStalledOrInvalidCaptureIsAGap() {
        for (input, isContinuous) in [(Float(0.5), false), (.nan, true)] {
            var capture = SustainedCapture()
            for _ in 0..<4 { XCTAssertFalse(capture.add(input: input, isContinuous: isContinuous)) }
            XCTAssertTrue(capture.add(input: input, isContinuous: isContinuous))
        }
    }
}
