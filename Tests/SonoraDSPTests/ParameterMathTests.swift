import SonoraDSP
import XCTest

final class ParameterMathTests: XCTestCase {
    func testKnownDecibelValues() throws {
        XCTAssertEqual(try Decibels.toAmplitude(0), 1)
        XCTAssertEqual(try Decibels.toAmplitude(20), 10, accuracy: 1e-12)
        XCTAssertEqual(try Decibels.toAmplitude(-20), 0.1, accuracy: 1e-12)
        XCTAssertEqual(try Decibels.fromAmplitude(2), 6.020599913, accuracy: 1e-9)
    }

    func testDecibelRoundTripIsStable() throws {
        for decibels in stride(from: -200.0, through: 200.0, by: 0.5) {
            let result = try Decibels.fromAmplitude(Decibels.toAmplitude(decibels))
            XCTAssertEqual(result, decibels, accuracy: 1e-10)
        }
    }

    func testOppositeGainsCancel() throws {
        for decibels in stride(from: 0.0, through: 120.0, by: 1) {
            let product = try Decibels.toAmplitude(decibels) * Decibels.toAmplitude(-decibels)
            XCTAssertEqual(product, 1, accuracy: 1e-12)
        }
    }

    func testDecibelsRejectInvalidInput() {
        assertThrows(.notFinite) { try Decibels.toAmplitude(.nan) }
        assertThrows(.notFinite) { try Decibels.fromAmplitude(.infinity) }
        assertThrows(.notPositive(0)) { try Decibels.fromAmplitude(0) }
        assertThrows(.notPositive(-1)) { try Decibels.fromAmplitude(-1) }
    }

    func testDecibelsReportOverflowAndUnderflow() {
        assertThrows(.unrepresentableResult) { try Decibels.toAmplitude(10_000) }
        assertThrows(.unrepresentableResult) { try Decibels.toAmplitude(-10_000) }
    }

    func testAngularFrequency() throws {
        let quarter = try AngularFrequency.radiansPerSample(frequency: 12_000, sampleRate: 48_000)
        XCTAssertEqual(quarter, .pi / 2, accuracy: 1e-12)
        let nearNyquist = try AngularFrequency.radiansPerSample(
            frequency: (24_000.0).nextDown, sampleRate: 48_000
        )
        XCTAssertLessThan(nearNyquist, .pi)
    }

    func testAngularFrequencyRejectsInvalidInput() {
        assertThrows(.frequencyNotBelowNyquist(frequency: 24_000, nyquist: 24_000)) {
            try AngularFrequency.radiansPerSample(frequency: 24_000, sampleRate: 48_000)
        }
        assertThrows(.notPositive(0)) {
            try AngularFrequency.radiansPerSample(frequency: 0, sampleRate: 48_000)
        }
        assertThrows(.notPositive(-1)) {
            try AngularFrequency.radiansPerSample(frequency: 100, sampleRate: -1)
        }
        assertThrows(.notFinite) {
            try AngularFrequency.radiansPerSample(frequency: 100, sampleRate: .nan)
        }
    }

    private func assertThrows(
        _ expected: DSPParameterError,
        line: UInt = #line,
        _ body: () throws -> Double
    ) {
        XCTAssertThrowsError(try body(), line: line) {
            XCTAssertEqual($0 as? DSPParameterError, expected, line: line)
        }
    }
}
