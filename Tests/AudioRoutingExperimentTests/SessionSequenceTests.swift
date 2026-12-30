import RoutingSupport
import XCTest

final class SessionSequenceTests: XCTestCase {
    private struct StepError: Error {}

    func testMutesOnlyAfterConfirmationIsReleased() {
        let script = Script()
        XCTAssertEqual(script.run(count: 1), .completed)
        XCTAssertEqual(script.events, [
            "open unmuted", "release", "open mutedWhenTapped", "release",
        ])
    }

    func testNeverMutesWithoutCompletedConfirmation() {
        for ending in [SessionObservation.Ending.inconclusive("reason"), .interrupted("reason")] {
            let script = Script()
            script.observations = [.init(ending: ending, hasSignal: true)]
            XCTAssertEqual(script.run(count: 3), .inconclusive("reason"))
            XCTAssertEqual(script.events, ["open unmuted", "release"])
        }
    }

    func testSingleMutingSessionMustNotBeInterrupted() {
        for hasSignal in [true, false] {
            let script = Script()
            script.observations = [
                .confirmed, .init(ending: .interrupted("sleep"), hasSignal: hasSignal),
            ]
            XCTAssertEqual(script.run(count: 1), .inconclusive("sleep"))
            XCTAssertEqual(script.events.filter { $0 == "open mutedWhenTapped" }.count, 1)
        }
    }

    func testRepeatedInterruptionsWithoutSignalEndTheRun() {
        let script = Script()
        let interrupted = SessionObservation(ending: .interrupted("output"), hasSignal: false)
        script.observations = [.confirmed, interrupted, interrupted, interrupted]
        XCTAssertEqual(script.run(count: 5), .inconclusive("output"))
        XCTAssertEqual(script.events.filter { $0 == "open mutedWhenTapped" }.count, 3)
    }

    func testFailureToMuteReportsTheStep() {
        let script = Script()
        script.openings = [nil, SessionOpeningError(underlying: StepError(), cleanupFailures: [])]
        guard case .openingFailed(let reason) = script.run(count: 1) else {
            return XCTFail("Expected a failed opening")
        }
        XCTAssertTrue(reason.contains("StepError"))
        XCTAssertEqual(script.events, ["open unmuted", "release", "open mutedWhenTapped"])
    }

    func testFailedCleanupWhileOpeningEndsTheRun() {
        let script = Script()
        script.openings = [
            nil, SessionOpeningError(underlying: StepError(), cleanupFailures: ["tap"]),
        ]
        XCTAssertEqual(script.run(count: 5), .releaseFailed(["tap"]))
        XCTAssertEqual(script.events.filter { $0.hasPrefix("open muted") }.count, 1)
    }

    func testFailedReleaseEndsTheRun() {
        for failing in 0...1 {
            let script = Script()
            script.releases = Array(repeating: [], count: failing) + [["device"]]
            XCTAssertEqual(script.run(count: 5), .releaseFailed(["device"]))
            XCTAssertEqual(script.events.filter { $0.hasPrefix("open") }.count, failing + 1)
            XCTAssertEqual(script.events.last, "release")
        }
    }

    func testRebuildsTheRequestedNumberOfTimes() {
        let script = Script()
        XCTAssertEqual(script.run(count: 10), .completed)
        XCTAssertEqual(script.events.filter { $0 == "open mutedWhenTapped" }.count, 10)
        // The original is heard between muting sessions, but not before the first.
        XCTAssertEqual(script.events.filter { $0 == "pause" }.count, 9)
        XCTAssertEqual(script.events[2], "open mutedWhenTapped")
    }

    func testInterruptionRebuildsAndCountsOnlyWithSignal() {
        let script = Script()
        script.observations = [
            .confirmed,
            .init(ending: .interrupted("output"), hasSignal: true),
            .init(ending: .interrupted("output"), hasSignal: false),
        ]
        XCTAssertEqual(script.run(count: 2), .completed)
        XCTAssertEqual(script.events.filter { $0 == "open mutedWhenTapped" }.count, 3)
    }

    func testRepeatedOpeningFailuresEndTheRun() {
        let script = Script()
        let failure = SessionOpeningError(underlying: StepError(), cleanupFailures: [])
        script.openings = [nil, failure, failure, nil, failure, failure, failure]
        guard case .openingFailed = script.run(count: 5) else {
            return XCTFail("Expected a failed opening")
        }
        XCTAssertEqual(script.events.filter { $0 == "open mutedWhenTapped" }.count, 6)
    }

    func testCompletedSessionWithoutSignalEndsTheRun() {
        let script = Script()
        script.observations = [.confirmed, .init(ending: .completed, hasSignal: false)]
        guard case .inconclusive = script.run(count: 5) else {
            return XCTFail("Expected inconclusive")
        }
        XCTAssertEqual(script.events.last, "release")
    }

    func testStopRequestReleasesAndEnds() {
        let during = Script()
        during.observations = [.confirmed, .init(ending: .stopped("signal"), hasSignal: true)]
        XCTAssertEqual(during.run(count: 5), .stopped("signal"))
        XCTAssertEqual(during.events.last, "release")

        let between = Script()
        between.stopInPause = "signal"
        XCTAssertEqual(between.run(count: 5), .stopped("signal"))
        XCTAssertEqual(between.events.last, "pause")
    }
}

final class AudioUseTests: XCTestCase {
    private static let ownBundleID = "sonora.test"
    private let microphone = AudioDevice(
        uid: "mic", name: "Microphone", kind: .hardware, owner: "com.apple.audio"
    )

    func testInputOnARealDeviceIsMicrophoneUse() {
        XCTAssertTrue(isUsing([microphone]))
        XCTAssertFalse(isUsing([microphone], isRunningInput: false))
    }

    func testOwnProcessAndAggregateAreNotMicrophoneUse() {
        let aggregate = AudioDevice(
            uid: AudioDevice.experimentUIDPrefix + "1", name: "Sonora", kind: .aggregate, owner: nil
        )
        XCTAssertFalse(isUsing([aggregate]))
        XCTAssertTrue(isUsing([aggregate, microphone]))
        XCTAssertFalse(isUsing([microphone], bundleID: Self.ownBundleID))
    }

    func testVirtualDevicesAreNotMicrophones() {
        let virtual = AudioDevice(uid: "v", name: "V", kind: .virtual, owner: nil)
        let eqMac = AudioDevice(
            uid: "eqmac", name: "eqMac", kind: .hardware, owner: "com.bitgapp.eqmac.driver"
        )
        XCTAssertFalse(isUsing([virtual, eqMac]))
    }

    func testUnknownDevicesCountAsMicrophones() {
        XCTAssertTrue(isUsing([nil]))
        XCTAssertTrue(isUsing([]))
        let aggregate = AudioDevice(uid: "a", name: "A", kind: .aggregate, owner: nil)
        XCTAssertTrue(isUsing([aggregate]))
    }

    private func isUsing(
        _ devices: [AudioDevice?],
        isRunningInput: Bool = true,
        bundleID: String = "com.example.app"
    ) -> Bool {
        AudioProcess(
            pid: 1, bundleID: bundleID, isRunningInput: isRunningInput, isRunningOutput: false,
            inputDevices: devices, outputDevices: []
        ).usesMicrophone(ownBundleID: Self.ownBundleID)
    }
}

/// Scripted sessions. Values that are not scripted succeed.
private final class Script {
    var openings: [SessionOpeningError?] = []
    var observations: [SessionObservation] = []
    var releases: [[String]] = []
    var stopInPause: String?
    private(set) var events: [String] = []

    func run(count: Int) -> SequenceEnding {
        SessionSequence<Int>(
            open: { [self] mode in
                events.append("open \(mode)")
                if !openings.isEmpty, let error = openings.removeFirst() { throw error }
                return events.count
            },
            observe: { [self] _, _ in
                observations.isEmpty ? .confirmed : observations.removeFirst()
            },
            release: { [self] _ in
                events.append("release")
                return releases.isEmpty ? [] : releases.removeFirst()
            },
            pause: { [self] in
                events.append("pause")
                return stopInPause
            }
        ).run(mutingSessions: count)
    }
}

private extension SessionObservation {
    static let confirmed = SessionObservation(ending: .completed, hasSignal: true)
}
