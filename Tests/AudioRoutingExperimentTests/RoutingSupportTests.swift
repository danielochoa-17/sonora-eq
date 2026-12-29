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
    private let speakers = OutputDevice(
        uid: "speakers", name: "Speakers", kind: .hardware, owner: "com.apple.audio"
    )
    /// Claims to be hardware, as eqMac's device does.
    private let equalizer = OutputDevice(
        uid: "eq", name: "Equalizer", kind: .hardware, owner: "com.example.driver"
    )
    private let interface = OutputDevice(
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
        let eqMac = OutputDevice(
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
        for kind in [OutputDevice.Kind.virtual, .aggregate] {
            let device = OutputDevice(uid: "x", name: "X", kind: kind, owner: "com.apple.audio")
            let policy = OutputPolicy(
                targetUID: "x", confirmedPhysicalUID: "x", allowsCoexistence: false
            )
            XCTAssertThrowsError(try policy.approvedTarget(among: [device], defaultUID: "x")) {
                XCTAssertEqual($0 as? OutputPolicyError, .notPhysical(name: "X"))
            }
        }
    }

    func testRejectsMissingDevice() {
        assertRejected("gone", defaultUID: "speakers", .targetNotFound(uid: "gone"))
    }

    private func approve(
        _ uid: String,
        defaultUID: String,
        confirmed: String? = nil,
        coexistence: Bool = false
    ) throws -> OutputDevice {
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
