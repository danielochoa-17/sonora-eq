import Foundation
import SharedModels
import XCTest

final class EqualizerModelsTests: XCTestCase {
    func testBandAcceptsRangeBoundaries() throws {
        let low = try EqualizerBand(frequency: 20, gain: -24, q: 0.1)
        let high = try EqualizerBand(frequency: 20_000, gain: 24, q: 20)
        XCTAssertEqual([low.frequency, low.gain, low.q], [20, -24, 0.1])
        XCTAssertEqual([high.frequency, high.gain, high.q], [20_000, 24, 20])
    }

    func testBandRejectsOutOfRangeValues() {
        assertThrows(
            .outOfRange(field: "frequency", value: 19.9, allowed: 20...20_000)
        ) { try EqualizerBand(frequency: 19.9, gain: 0, q: 1) }
        assertThrows(
            .outOfRange(field: "gain", value: 24.1, allowed: -24...24)
        ) { try EqualizerBand(frequency: 1_000, gain: 24.1, q: 1) }
        assertThrows(
            .outOfRange(field: "q", value: 0, allowed: 0.1...20)
        ) { try EqualizerBand(frequency: 1_000, gain: 0, q: 0) }
    }

    func testBandRejectsNonFiniteValues() {
        assertThrows(.notFinite(field: "frequency")) {
            try EqualizerBand(frequency: .infinity, gain: 0, q: 1)
        }
        assertThrows(.notFinite(field: "gain")) {
            try EqualizerBand(frequency: 1_000, gain: .nan, q: 1)
        }
    }

    func testPresetTrimsNameAndRejectsBlankName() throws {
        XCTAssertEqual(try EqualizerPreset(name: "  Flat\n", bands: []).name, "Flat")
        assertThrows(.emptyName) { try EqualizerPreset(name: " \n", bands: []) }
    }

    func testPresetRejectsInvalidPreamp() {
        assertThrows(
            .outOfRange(field: "preamp", value: -25, allowed: -24...24)
        ) { try EqualizerPreset(name: "Quiet", preamp: -25, bands: []) }
    }

    func testPresetCodableRoundTripPreservesBandOrder() throws {
        let preset = try EqualizerPreset(name: "Voz clara", preamp: -3.5, bands: [
            EqualizerBand(frequency: 3_000, gain: 4, q: 1.2),
            EqualizerBand(frequency: 120, gain: -2.5, q: 0.7),
        ])
        let data = try JSONEncoder().encode(preset)
        XCTAssertEqual(try JSONDecoder().decode(EqualizerPreset.self, from: data), preset)
    }

    func testDecodingAppliesValidation() {
        let data = Data(#"{"frequency": 5, "gain": 0, "q": 1}"#.utf8)
        assertThrows(
            .outOfRange(field: "frequency", value: 5, allowed: 20...20_000)
        ) { try JSONDecoder().decode(EqualizerBand.self, from: data) }
    }

    private func assertThrows<T>(
        _ expected: ModelValidationError,
        line: UInt = #line,
        _ body: () throws -> T
    ) {
        XCTAssertThrowsError(try body(), line: line) {
            XCTAssertEqual($0 as? ModelValidationError, expected, line: line)
        }
    }
}
