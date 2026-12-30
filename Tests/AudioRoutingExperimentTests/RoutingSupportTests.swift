import RoutingSupport
import XCTest

final class ExperimentCommandTests: XCTestCase {
    func testRunIsSilentForTenSecondsByDefault() throws {
        let options = try runOptions("--output", "speakers")
        XCTAssertEqual(options.program, .silent)
        XCTAssertEqual(options.seconds, 10)
        XCTAssertEqual(options.output.targetUID, "speakers")
        XCTAssertFalse(options.output.allowsCoexistence)
        XCTAssertNil(options.output.confirmedPhysicalUID)
    }

    func testReadsEveryOption() throws {
        let options = try runOptions(
            "--output", "usb", "--seconds", "600", "--playback", "--self-capture",
            "--confirm-physical", "usb", "--coexistence", "--simulate-hang"
        )
        XCTAssertEqual(options.program, .playback)
        XCTAssertEqual(options.seconds, 600)
        XCTAssertEqual(options.output.confirmedPhysicalUID, "usb")
        XCTAssertTrue(options.output.allowsCoexistence)
        XCTAssertTrue(options.simulatesHang)
    }

    func testRejectsInvalidDurations() {
        for text in ["0", "-1", "600.1", "nan", "inf", "ten"] {
            assertRejected(["run", "--output", "speakers", "--seconds", text], .invalidDuration(text))
        }
    }

    func testRejectsIncompleteOrUnknownArguments() {
        assertRejected([], .missingCommand)
        assertRejected(["run"], .missingOutput)
        assertRejected(["run", "--output"], .missingValue(option: "--output"))
        assertRejected(["run", "--output", "--playback"], .missingValue(option: "--output"))
        assertRejected(["run", "--gain", "2"], .unknownArgument("--gain"))
        assertRejected(["list", "extra"], .unknownArgument("extra"))
        assertRejected(["play"], .unknownArgument("play"))
    }

    func testReadsProofPrograms() throws {
        XCTAssertEqual(
            try runOptions("--output", "pods", "--unmuted").program,
            .unmuted(checksPermission: false)
        )
        XCTAssertEqual(
            try runOptions("--output", "pods", "--check-permission", "--unmuted").program,
            .unmuted(checksPermission: true)
        )
        XCTAssertEqual(
            try runOptions("--output", "pods", "--confirm-then-mute").program, .confirmThenMute
        )
        XCTAssertEqual(try runOptions("--output", "pods", "--live-mute").program, .liveMute)
        XCTAssertEqual(
            try runOptions("--output", "pods", "--second-tap").program, .secondTap(playingAfter: nil)
        )
        XCTAssertEqual(
            try runOptions("--output", "pods", "--play", "--second-tap").program,
            .secondTap(playingAfter: .firstSignal)
        )
        XCTAssertEqual(
            try runOptions("--output", "pods", "--second-tap", "--play-early").program,
            .secondTap(playingAfter: .firstCallback)
        )
        XCTAssertEqual(
            try runOptions("--output", "pods", "--rebuild", "10").program, .rebuild(count: 10)
        )
    }

    func testOnlyFirstMilestoneProgramsMuteFromTheStart() {
        for program in [RunOptions.Program.silent, .selfCapture, .playback] {
            XCTAssertEqual(program.firstTapMode, .mutedWhenTapped)
        }
        let confirming: [RunOptions.Program] = [
            .unmuted(checksPermission: false), .unmuted(checksPermission: true),
            .confirmThenMute, .liveMute, .secondTap(playingAfter: nil), .secondTap(playingAfter: .firstSignal),
            .rebuild(count: 1),
        ]
        for program in confirming {
            XCTAssertEqual(program.firstTapMode, .unmuted)
        }
    }

    func testReadsZeroInputOption() throws {
        XCTAssertFalse(try runOptions("--output", "pods").disablesDeviceInputs)
        XCTAssertTrue(try runOptions("--output", "pods", "--zero-input").disablesDeviceInputs)
    }

    func testRejectsConflictingPrograms() {
        let run = ["run", "--output", "pods"]
        assertRejected(
            run + ["--unmuted", "--playback"], .conflictingOption("--playback")
        )
        assertRejected(
            run + ["--playback", "--live-mute"], .conflictingOption("--live-mute")
        )
        let programs = [
            ["--confirm-then-mute"], ["--live-mute"], ["--second-tap"], ["--rebuild", "2"],
        ]
        for program in programs {
            for option in ["--coexistence", "--simulate-hang"] {
                assertRejected(run + program + [option], .conflictingOption(option))
            }
        }
        assertRejected(
            run + ["--check-permission"],
            .missingRequirement(option: "--check-permission", needs: "--unmuted")
        )
        assertRejected(
            run + ["--live-mute", "--play"],
            .missingRequirement(option: "--play", needs: "--second-tap")
        )
        assertRejected(
            run + ["--second-tap", "--play", "--play-early"], .conflictingOption("--play-early")
        )
    }

    func testRejectsInvalidRebuildCounts() {
        for text in ["0", "-1", "1.5", "many", "21"] {
            assertRejected(
                ["run", "--output", "pods", "--rebuild", text], .invalidCount(text)
            )
        }
        XCTAssertThrowsError(try ExperimentCommand(
            arguments: ["run", "--output", "pods", "--rebuild", "20", "--seconds", "600"]
        )) {
            guard case .runTooLong = $0 as? ExperimentCommandError else {
                return XCTFail("Unexpected error \($0)")
            }
        }
    }

    func testReadsCommandsWithoutOptions() throws {
        XCTAssertEqual(try ExperimentCommand(arguments: ["list"]), .list)
        XCTAssertEqual(try ExperimentCommand(arguments: ["snapshot"]), .snapshot)
    }

    private func runOptions(_ arguments: String...) throws -> RunOptions {
        guard case .run(let options) = try ExperimentCommand(arguments: ["run"] + arguments) else {
            throw ExperimentCommandError.missingCommand
        }
        return options
    }

    private func assertRejected(
        _ arguments: [String],
        _ expected: ExperimentCommandError,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try ExperimentCommand(arguments: arguments), line: line) {
            XCTAssertEqual($0 as? ExperimentCommandError, expected, line: line)
        }
    }
}

final class OutputPolicyTests: XCTestCase {
    private let speakers = AudioDevice(
        uid: "speakers", name: "Speakers", kind: .hardware, owner: "com.apple.audio"
    )
    /// Claims to be hardware, as eqMac's device does.
    private let equalizer = AudioDevice(
        uid: "eq", name: "Equalizer", kind: .hardware, owner: "com.example.driver"
    )
    private let interface = AudioDevice(
        uid: "usb", name: "Interface", kind: .hardware, owner: nil
    )

    func testApprovesDefaultPhysicalOutput() throws {
        XCTAssertEqual(try approve("speakers", defaultUID: "speakers"), speakers)
    }

    func testRejectsTargetThatIsNotDefault() {
        assertRejected(
            "speakers", defaultUID: "eq",
            .notDefault(target: "Speakers", defaultOutput: "Equalizer")
        )
    }

    func testRejectsEqualizerEvenWhenItIsTheDefault() {
        let expected = OutputPolicyError.unknownOwner(
            name: "Equalizer", owner: "com.example.driver"
        )
        assertRejected("eq", defaultUID: "eq", expected)
        assertRejected("eq", defaultUID: "eq", coexistence: true, expected)
    }

    func testConfirmationCannotApproveEqMac() {
        let eqMac = AudioDevice(
            uid: "eqmac", name: "eqMac", kind: .hardware, owner: "com.bitgapp.eqmac.driver"
        )
        for coexistence in [false, true] {
            let policy = OutputPolicy(
                targetUID: "eqmac", confirmedPhysicalUID: "eqmac", allowsCoexistence: coexistence
            )
            XCTAssertThrowsError(
                try policy.approvedTarget(among: [eqMac], defaultUID: "eqmac")
            ) {
                XCTAssertEqual($0 as? OutputPolicyError, .notPhysical(name: "eqMac"))
            }
        }
    }

    func testCoexistenceAllowsAnotherDefaultOutput() throws {
        XCTAssertEqual(
            try approve("speakers", defaultUID: "eq", coexistence: true), speakers
        )
    }

    func testUnknownOwnerNeedsConfirmationOfTheSameDevice() throws {
        let expected = OutputPolicyError.unknownOwner(name: "Interface", owner: nil)
        assertRejected("usb", defaultUID: "usb", expected)
        assertRejected("usb", defaultUID: "usb", confirmed: "eq", expected)
        XCTAssertEqual(try approve("usb", defaultUID: "usb", confirmed: "usb"), interface)
    }

    func testConfirmationCannotApproveVirtualOrAggregateDevices() {
        for kind in [AudioDevice.Kind.virtual, .aggregate] {
            let device = AudioDevice(uid: "x", name: "X", kind: kind, owner: "com.apple.audio")
            let policy = OutputPolicy(
                targetUID: "x", confirmedPhysicalUID: "x", allowsCoexistence: false
            )
            XCTAssertThrowsError(try policy.approvedTarget(among: [device], defaultUID: "x")) {
                XCTAssertEqual($0 as? OutputPolicyError, .notPhysical(name: "X"))
            }
        }
    }

    func testFollowingAnotherDefaultKeepsTheOtherRules() throws {
        let policy = OutputPolicy(
            targetUID: "speakers", confirmedPhysicalUID: nil, allowsCoexistence: false
        )
        let devices = [speakers, equalizer]
        XCTAssertEqual(
            try policy.following("speakers").approvedTarget(among: devices, defaultUID: "speakers"),
            speakers
        )
        XCTAssertThrowsError(
            try policy.following("eq").approvedTarget(among: devices, defaultUID: "eq")
        )
        let confirmed = OutputPolicy(
            targetUID: "speakers", confirmedPhysicalUID: "usb", allowsCoexistence: false
        )
        XCTAssertEqual(
            try confirmed.following("usb").approvedTarget(among: [interface], defaultUID: "usb"),
            interface
        )
    }

    func testRejectsMissingDevice() {
        assertRejected("gone", defaultUID: "speakers", .targetNotFound(uid: "gone"))
    }

    private func approve(
        _ uid: String,
        defaultUID: String,
        confirmed: String? = nil,
        coexistence: Bool = false
    ) throws -> AudioDevice {
        try OutputPolicy(
            targetUID: uid, confirmedPhysicalUID: confirmed, allowsCoexistence: coexistence
        ).approvedTarget(among: [speakers, equalizer, interface], defaultUID: defaultUID)
    }

    private func assertRejected(
        _ uid: String,
        defaultUID: String,
        confirmed: String? = nil,
        coexistence: Bool = false,
        _ expected: OutputPolicyError,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(
            try approve(
                uid, defaultUID: defaultUID, confirmed: confirmed, coexistence: coexistence
            ),
            line: line
        ) {
            XCTAssertEqual($0 as? OutputPolicyError, expected, line: line)
        }
    }
}

final class EvidenceTests: XCTestCase {
    func testSelfCapturePassesOnlyWithCompleteEvidence() {
        XCTAssertEqual(check().result, .passed)
        XCTAssertEqual(check(captured: 0.03, marker: 0.03).result, .failed)
    }

    func testSelfCaptureIsInconclusiveWithoutControls() {
        let incomplete = [check(reference: 0), check(emitted: 0), check(captured: 0.2)]
        for evidence in incomplete {
            guard case .inconclusive = evidence.result else {
                return XCTFail("Expected inconclusive for \(evidence)")
            }
        }
    }

    func testRunWithoutCallbacksHasNoAverages() throws {
        let run = measurements(callbacks: 0, elapsed: 0, peak: 0)
        XCTAssertEqual(run.outcome, .noCallbacks)
        XCTAssertNil(run.callbacksPerSecond)
        XCTAssertNil(run.averageProcessing)
        XCTAssertNil(try run.highestInputLevel())
    }

    func testRunDistinguishesSilenceFromSignal() throws {
        XCTAssertEqual(
            measurements(callbacks: 100, elapsed: 1, peak: 0).outcome, .onlySilenceCaptured
        )
        let run = measurements(callbacks: 100, elapsed: 2, peak: 0.1)
        XCTAssertEqual(run.outcome, .signalCaptured)
        XCTAssertEqual(run.callbacksPerSecond, 50)
        XCTAssertEqual(try XCTUnwrap(run.averageProcessing), 0.00001, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(run.highestInputLevel()), -20, accuracy: 1e-5)
    }

    private func check(
        reference: Float = 0.1,
        emitted: Float = 0.03,
        captured: Float = 0,
        marker: Float = 0
    ) -> SelfCaptureCheck {
        SelfCaptureCheck(
            referencePeak: reference, emittedPeak: emitted,
            capturedPeak: captured, markerInCapture: marker
        )
    }

    private func measurements(callbacks: UInt64, elapsed: Double, peak: Float) -> RunMeasurements {
        RunMeasurements(
            callbacks: callbacks, frames: callbacks * 512, elapsed: elapsed,
            processingTotal: 0.001, processingMaximum: 0.0001, highestInputPeak: peak
        )
    }
}
