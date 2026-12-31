@testable import AudioRouting
import RealtimeAudio
import XCTest

final class RoutingSessionTests: XCTestCase {
    private static let output = AudioDevice(
        uid: "output", name: "Output", kind: .hardware, owner: "com.apple.audio.example",
        inputStreams: 0
    )
    private static let openingSteps = [
        "create tap 1", "create device 2", "verify clock 2", "add callback 2", "add listener 2",
        "start 2",
    ]
    private static let releaseSteps = [
        "stop 2", "remove listener 2", "remove callback 2", "destroy device 2", "destroy tap 1",
    ]

    private static let muterReleaseSteps = [
        "stop 4", "remove listener 4", "remove callback 4", "destroy device 4", "destroy tap 3",
    ]

    private let hardware = FakeHardware()

    func testOpensAndReleasesInReverseOrder() throws {
        let session = try open()
        XCTAssertEqual(hardware.steps, Self.openingSteps)
        XCTAssertTrue(session.release().isEmpty)
        XCTAssertEqual(hardware.steps, Self.openingSteps + Self.releaseSteps)
        XCTAssertTrue(session.release().isEmpty)
        XCTAssertEqual(hardware.steps.count, 11)
        XCTAssertNil(session.read())
    }

    func testEachFailedStepReleasesTheEarlierOnes() {
        // How many of the last release steps are needed after each opening step fails.
        let needed = [0, 1, 2, 2, 3, 4]
        for (index, step) in Self.openingSteps.enumerated() {
            let hardware = FakeHardware()
            hardware.failing = [step]
            XCTAssertThrowsError(try open(hardware)) { error in
                guard case SessionOpeningError.failed(let cause) = error else {
                    return XCTFail("\(step): \(error)")
                }
                XCTAssertEqual(cause as? FakeHardware.Failure, .init(step: step))
            }
            XCTAssertEqual(
                hardware.steps,
                Self.openingSteps[...index] + Self.releaseSteps.suffix(needed[index])
            )
        }
    }

    func testFailedReleaseWhileOpeningIsNotAnOrdinaryFailure() {
        hardware.failing = ["start 2", "remove callback 2"]
        XCTAssertThrowsError(try open()) { error in
            guard case SessionOpeningError.releaseFailed(let failures, _) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(failures.map(\.step), ["callback"])
        }
        // The remaining steps still run.
        XCTAssertEqual(hardware.steps.suffix(2), ["destroy device 2", "destroy tap 1"])
    }

    func testChangedConditionsCancelTheSession() {
        // Before the device starts, and just after.
        for (allowed, steps) in [
            (0, Self.openingSteps.dropLast() + Self.releaseSteps.dropFirst()),
            (1, Self.openingSteps + Self.releaseSteps),
        ] {
            let hardware = FakeHardware()
            var checks = 0
            XCTAssertThrowsError(try RoutingSession(
                output: Self.output, hardware: hardware, program: { _ in Self.flat },
                isCurrent: { checks += 1; return checks <= allowed }
            )) { error in
                guard case SessionOpeningError.cancelled = error else {
                    return XCTFail("\(error)")
                }
            }
            XCTAssertEqual(hardware.steps, Array(steps))
        }
    }

    func testRefusesUnsupportedOutputsWithoutMuting() {
        let microphone = AudioDevice(
            uid: "headset", name: "Headset", kind: .hardware, owner: "com.apple.audio.example",
            inputStreams: 1
        )
        XCTAssertThrowsError(try RoutingSession(
            output: microphone, hardware: hardware, program: { _ in Self.flat },
            isCurrent: { true }
        )) { assertUnsupported($0, .hasInputs(name: "Headset")) }
        XCTAssertEqual(hardware.steps, [])

        hardware.layouts = [StreamLayout(
            inputChannels: [2], outputChannels: [1], inputStreams: [.stereo(1)],
            outputStreams: [.stereo(2)]
        )]
        XCTAssertThrowsError(try open()) {
            assertUnsupported($0, .unexpectedStreams(inputChannels: [2], outputChannels: [1]))
        }
        XCTAssertEqual(hardware.steps.last, "destroy tap 1")
    }

    func testWaitsForStreamsWithALimit() throws {
        let empty = StreamLayout(
            inputChannels: [], outputChannels: [2], inputStreams: [], outputStreams: [.stereo(2)]
        )
        // The channels can appear before the streams, whose format is then unknown.
        let unknown = StreamLayout(
            inputChannels: [2], outputChannels: [2], inputStreams: [], outputStreams: [.stereo(2)]
        )
        hardware.layouts = [empty, unknown, FakeHardware.stereo]
        XCTAssertTrue(try open().release().isEmpty)

        let hardware = FakeHardware()
        hardware.layouts = [unknown]
        XCTAssertThrowsError(try open(hardware)) { error in
            guard case SessionOpeningError.failed(let cause) = error else {
                return XCTFail("\(error)")
            }
            XCTAssertEqual(cause as? SessionError, .streamsNotReady)
        }
        XCTAssertEqual(hardware.steps.last, "destroy tap 1")
    }

    func testFirstProgramUsesTheRateOfTheDevice() throws {
        hardware.rate = 44_100
        var rates: [Double] = []
        let session = try RoutingSession(
            output: Self.output, hardware: hardware,
            program: { rates.append($0); return Self.flat }, isCurrent: { true }
        )
        XCTAssertEqual(rates, [44_100])
        XCTAssertTrue(session.release().isEmpty)
    }

    func testPlaysOnlyAfterTheSecondTapRuns() throws {
        let session = try open()
        XCTAssertEqual(hardware.runCallback(0, sample: 0.5), 0)
        XCTAssertFalse(session.playWhenMuted())

        try session.mute { true }
        XCTAssertTrue(hardware.steps.contains("create muting tap 3"))
        XCTAssertFalse(session.playWhenMuted())
        XCTAssertEqual(hardware.runCallback(0, sample: 0.5), 0)

        // The first callback is enough. Waiting for its first sound would lengthen the gap.
        XCTAssertEqual(hardware.runCallback(1, sample: 0), 0)
        XCTAssertTrue(session.playWhenMuted())
        XCTAssertGreaterThan(hardware.runCallback(0, sample: 0.5), 0)
        XCTAssertEqual(hardware.runCallback(1, sample: 0.5), 0)
        XCTAssertEqual(session.read()?.hasFault, false)
        XCTAssertTrue(session.release().isEmpty)
    }

    func testFaultBeforeMutingLeavesTheOriginalAudible() throws {
        let session = try open()
        hardware.runCallback(0, sample: 0.5, inputBuffers: 0)
        XCTAssertThrowsError(try session.mute { true }) { error in
            guard case SessionOpeningError.cancelled = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(hardware.steps.contains("start 4"))
        XCTAssertTrue(session.release().isEmpty)
    }

    func testFaultWhileTheSecondTapStartsCancelsMuting() throws {
        let session = try open()
        hardware.onStart = { [unowned hardware] in
            hardware.runCallback(1, sample: 0.5, inputBuffers: 0)
        }
        XCTAssertThrowsError(try session.mute { true }) { error in
            guard case SessionOpeningError.cancelled = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(hardware.steps.last, "destroy tap 3")

        // The conditions can be slow to read, and the callback runs meanwhile.
        hardware.onStart = {}
        XCTAssertThrowsError(try session.mute { [hardware] in
            if hardware.steps.last == "start 6" {
                hardware.runCallback(2, sample: 0.5, inputBuffers: 0)
            }
            return true
        })
        XCTAssertEqual(hardware.steps.last, "destroy tap 5")
        XCTAssertTrue(session.release().isEmpty)
    }

    /// Reading the device can be slow, and a request to stop can arrive meanwhile.
    func testStopDuringTheLastReadingPreventsTheStart() {
        var isStopped = false
        hardware.onRateReading = { [unowned hardware] in
            isStopped = hardware.steps.contains("add listener 2")
        }
        XCTAssertThrowsError(try RoutingSession(
            output: Self.output, hardware: hardware, program: { _ in Self.flat },
            isCurrent: { !isStopped }
        ))
        XCTAssertFalse(hardware.steps.contains("start 2"))
    }

    func testFaultOfEitherCallbackPreventsPlayback() throws {
        for faulty in [0, 1] {
            let hardware = FakeHardware()
            let session = try open(hardware)
            try session.mute { true }
            hardware.runCallback(1, sample: 0.5)
            hardware.runCallback(faulty, sample: 0.5, inputBuffers: 0)
            XCTAssertFalse(session.playWhenMuted())
            XCTAssertTrue(session.release().isEmpty)
        }
    }

    func testLostMuterIsAFault() throws {
        let session = try open()
        try session.mute { true }
        // Playback without a second tap that runs must never be heard, and ends the session.
        RAProcessorSetAudible(hardware.processors[0], true)
        XCTAssertEqual(hardware.runCallback(0, sample: 0.5), 0)
        XCTAssertEqual(session.read()?.hasFault, true)
        XCTAssertTrue(session.release().isEmpty)
    }

    func testReleasesTheMutingTapFirstAndAfterTheFade() throws {
        let session = try open()
        try session.mute { true }
        hardware.runCallback(1, sample: 0.5)
        XCTAssertTrue(session.playWhenMuted())
        for _ in 0..<4 { hardware.runCallback(0, sample: 0.5) }

        var last: Float = 1
        hardware.onWait = { [unowned hardware] in
            XCTAssertFalse(hardware.steps.contains("stop 4"))
            last = hardware.runCallback(0, sample: 0.5)
        }
        let opened = hardware.steps.count
        XCTAssertTrue(session.release().isEmpty)
        XCTAssertEqual(last, 0)
        XCTAssertEqual(Array(hardware.steps[opened...]), Self.muterReleaseSteps + Self.releaseSteps)
    }

    func testStoppedCallbacksReleaseTheirSessionFirst() throws {
        let session = try open()
        try session.mute { true }
        hardware.runCallback(1, sample: 0.5)
        XCTAssertTrue(session.playWhenMuted())
        hardware.runCallback(0, sample: 0.5)
        let opened = hardware.steps.count
        // It could go on during the release and play over the original.
        XCTAssertTrue(session.release().isEmpty)
        XCTAssertEqual(Array(hardware.steps[opened...]), Self.releaseSteps + Self.muterReleaseSteps)
    }

    func testOtherFailuresOfAStoppedSessionStillReturnTheOriginal() throws {
        let session = try open()
        try session.mute { true }
        hardware.runCallback(1, sample: 0.5)
        XCTAssertTrue(session.playWhenMuted())
        hardware.runCallback(0, sample: 0.5)
        hardware.failing = ["destroy tap 1"]
        XCTAssertEqual(session.release().map(\.step), ["tap"])
        XCTAssertEqual(hardware.steps.last, "destroy tap 3")
    }

    func testOriginalStaysMutedIfPlaybackDoesNotStop() throws {
        let session = try open()
        try session.mute { true }
        hardware.runCallback(1, sample: 0.5)
        XCTAssertTrue(session.playWhenMuted())
        hardware.runCallback(0, sample: 0.5)
        hardware.failing = ["stop 2"]
        XCTAssertEqual(session.release().map(\.step), ["device"])
        XCTAssertFalse(hardware.steps.contains("stop 4"))
    }

    func testFailedCleanupOfTheSecondTapIsNotForgotten() throws {
        let session = try open()
        hardware.failing = ["start 4", "destroy tap 3"]
        XCTAssertThrowsError(try session.mute { true }) { error in
            guard case SessionOpeningError.releaseFailed = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(session.release().map(\.step), ["tap"])
        XCTAssertEqual(hardware.steps.last, "destroy tap 1")
    }

    func testStreamsReplacedWhileOpeningCancelTheSession() {
        let replaced = StreamLayout(
            inputChannels: [2], outputChannels: [2], inputStreams: [.stereo(1)],
            outputStreams: [.stereo(9)]
        )
        // Before the device starts, and just after.
        for (approved, starts) in [(1, false), (2, true)] {
            let hardware = FakeHardware()
            hardware.layouts = Array(repeating: FakeHardware.stereo, count: approved) + [replaced]
            XCTAssertThrowsError(try open(hardware)) { error in
                guard case SessionOpeningError.cancelled = error else { return XCTFail("\(error)") }
            }
            XCTAssertEqual(hardware.steps.contains("start 2"), starts)
            XCTAssertEqual(hardware.steps.last, "destroy tap 1")
        }
    }

    func testDroppedSessionGivesTheOriginalBack() throws {
        var session: RoutingSession? = try open()
        try session?.mute { true }
        let opened = hardware.steps.count
        session = nil
        XCTAssertEqual(
            Set(hardware.steps[opened...]), Set(Self.releaseSteps + Self.muterReleaseSteps)
        )
    }

    func testReleaseWhileMutingCancelsTheSecondTap() throws {
        let session = try open()
        XCTAssertThrowsError(try session.mute {
            XCTAssertTrue(session.release().isEmpty)
            return true
        }) { error in
            guard case SessionOpeningError.cancelled = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(hardware.steps.contains("start 4"))
        XCTAssertEqual(hardware.steps.last, "destroy tap 3")
    }

    func testFailedMutingLeavesTheFirstSessionOpen() throws {
        let session = try open()
        hardware.failing = ["start 4"]
        XCTAssertThrowsError(try session.mute { true })
        XCTAssertEqual(hardware.steps.last, "destroy tap 3")
        XCTAssertFalse(session.playWhenMuted())
        XCTAssertNotNil(session.read())
        XCTAssertTrue(session.release().isEmpty)
    }

    func testFailedReleaseIsReportedAndTheRestStillRuns() throws {
        let session = try open()
        try session.mute { true }
        hardware.failing = ["stop 4", "destroy tap 1"]
        let opened = hardware.steps.count
        XCTAssertEqual(session.release().map(\.step), ["device", "tap"])
        XCTAssertEqual(Array(hardware.steps[opened...]), Self.muterReleaseSteps + Self.releaseSteps)
        // A second call must not look like a success.
        XCTAssertEqual(session.release().map(\.step), ["device", "tap"])
    }

    // MARK: - Helpers

    private static let flat: RAProgram = {
        var program = RAProgram()
        program.preamp = 1
        return program
    }()

    private func open(_ other: FakeHardware? = nil) throws -> RoutingSession {
        try RoutingSession(
            output: Self.output, hardware: other ?? hardware, muterMaximumAge: 3600,
            program: { _ in Self.flat },
            isCurrent: { true }
        )
    }

    private func assertUnsupported(
        _ error: any Error, _ expected: UnsupportedOutput, line: UInt = #line
    ) {
        guard case SessionOpeningError.unsupported(let reason) = error else {
            return XCTFail("\(error)", line: line)
        }
        XCTAssertEqual(reason, expected, line: line)
    }
}
