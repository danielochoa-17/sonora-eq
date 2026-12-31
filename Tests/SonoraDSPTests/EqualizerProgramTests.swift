import Foundation
import SharedModels
import SonoraDSP
import XCTest

/// Expected values come from a separate Python calculation with the W3C cookbook formulas.
final class EqualizerProgramTests: XCTestCase {
    /// The most that the preamp may be below the level that is needed, in dB.
    private let excessRoom = 0.0511

    func testOrdinaryBandsAreSortedByFrequency() throws {
        let result = try program([(4000, 12, 1), (60, -12, 1), (1000, 0, 1), (250, 12, 1)])
        XCTAssertEqual(result.appliedBands.map(\.frequency), [60, 250, 4000])
        // The flat band needs no filter, and is not one that the rate cannot apply.
        XCTAssertEqual(result.skippedBands, [])
        XCTAssertEqual(result.filters[0], try program([(60, -12, 1)]).filters[0])
    }

    /// Long runs of cuts or boosts would amplify rounding errors.
    func testExtremeBandsAlternateBetweenCutsAndBoosts() throws {
        // The last pair is almost equal, as when two sliders are moved by hand.
        for boosted in [60.0, 60.06, 59.94] {
            let cuts = Array(repeating: (frequency: 60.0, gain: -24.0, q: 1.0), count: 16)
            let boosts = Array(repeating: (frequency: boosted, gain: 24.0, q: 1.0), count: 16)
            let result = try program(cuts + boosts)
            XCTAssertEqual(result.appliedBands.count, 32)
            var total = 0.0
            for band in result.appliedBands {
                total += band.gain
                XCTAssertLessThanOrEqual(abs(total), 120)
            }
        }
    }

    /// Bands of equal frequency but different Q do not cancel each other, whatever their gains.
    func testCancellingBandsOfEqualWidthStayTogether() throws {
        let result = try program([(60, -24, 0.1), (60, -24, 20), (60, 24, 20), (60, 24, 0.1)])
        XCTAssertEqual(result.appliedBands.map(\.q), [0.1, 0.1, 20, 20])
    }

    func testCoefficientsMatchTheCookbook() throws {
        let filter = try XCTUnwrap(program([(1000, 6, 1)]).filters.first)
        XCTAssertEqual(filter.b0, 1.043953086990335, accuracy: 1e-12)
        XCTAssertEqual(filter.b1, -1.8953207239365961, accuracy: 1e-12)
        XCTAssertEqual(filter.b2, 0.8677222847598566, accuracy: 1e-12)
        XCTAssertEqual(filter.a1, -1.8953207239365961, accuracy: 1e-12)
        XCTAssertEqual(filter.a2, 0.9116753717501915, accuracy: 1e-12)
    }

    func testBandReachesItsGainAndFadesAway() throws {
        let filters = try program([(1000, 6, 1)]).filters
        let expected = [
            (20.0, 0.002589), (500, 1.879381), (700, 3.882028),
            (1000, 6), (2000, 1.865991), (20_000, 0.002002),
        ]
        for (frequency, gain) in expected {
            XCTAssertEqual(response(filters, at: frequency), gain, accuracy: 1e-5)
        }
    }

    func testFlatPresets() throws {
        XCTAssertEqual(try program([]).filters, [])
        XCTAssertEqual(try program([]).preamp, 0)
        let flat = try program([(1000, 0, 1)])
        assertPreamp(flat, makesRoomFor: 0)
        for frequency in [20.0, 1000, 20_000] {
            XCTAssertEqual(response(flat.filters, at: frequency), 0, accuracy: 1e-9)
        }
    }

    func testEqualCutAndBoostCancel() throws {
        let result = try program([(1000, 12, 2), (1000, -12, 2)])
        for frequency in [20.0, 900, 1000, 1100, 20_000] {
            XCTAssertEqual(response(result.filters, at: frequency), 0, accuracy: 1e-9)
        }
        assertPreamp(result, makesRoomFor: 0)
    }

    func testPreampMakesRoomForTheCombinedPeak() throws {
        assertPreamp(try program([(1000, 6, 1)]), makesRoomFor: 6)
        assertPreamp(try program([(60, 6, 1), (90, 5, 1)]), makesRoomFor: 9.392595)
        // The peak lies beside the shared center, where the narrow cut ends.
        assertPreamp(try program([(1000, 12, 0.5), (1000, -12, 4)]), makesRoomFor: 8.760416)
    }

    func testFindsANarrowPeakBetweenTwoCenters() throws {
        let result = try program([(15_989.9, 6, 20), (15_990.1, 6, 20)], sampleRate: 32_000)
        XCTAssertEqual(result.skippedBands, [])
        assertPreamp(result, makesRoomFor: 10.263365)
    }

    /// The rounded filter of this cut boosts by 0.000000146 dB close to half the sample rate.
    func testMakesRoomForRounding() throws {
        assertPreamp(
            try program([(3999.854, -24, 20)], sampleRate: 8000), makesRoomFor: 0.000000146
        )
    }

    func testKeepsALowerPresetPreampAndNeverRaisesTheLevel() throws {
        XCTAssertEqual(try program([(1000, 6, 1)], preamp: -9).preamp, -9)
        assertPreamp(try program([(1000, -6, 1)]), makesRoomFor: 0)
        assertPreamp(try program([(1000, -6, 1)], preamp: 5), makesRoomFor: 0)
    }

    func testCombinedResponseNeverExceedsFullScale() throws {
        var random = SplitMix64(state: 7)
        for sampleRate in [8000.0, 24_000, 44_100, 48_000, 192_000] {
            for _ in 0..<12 {
                let bands = (0..<Int.random(in: 1...8, using: &random)).map { _ in (
                    20 * pow(1000, Double.random(in: 0...1, using: &random)),
                    Double.random(in: -24...24, using: &random),
                    0.1 * pow(200, Double.random(in: 0...1, using: &random))
                ) }
                let result = try program(bands, sampleRate: sampleRate)
                let highest = (0...4000).map {
                    let frequency = 5 * pow(sampleRate / 2 / 5, Double($0) / 4001)
                    return response(result.filters, at: frequency, sampleRate: sampleRate)
                }.max() ?? 0
                XCTAssertLessThanOrEqual(result.preamp + highest, 0, "\(bands)")
            }
        }
    }

    func testSkipsBandsThatTheSampleRateCannotApply() throws {
        let result = try program(
            [(100, 6, 1), (12_000, 9, 1), (15_000, 9, 1)], sampleRate: 24_000
        )
        XCTAssertEqual(result.filters.count, 1)
        XCTAssertEqual(result.skippedBands.map(\.frequency), [12_000, 15_000])
        assertPreamp(result, makesRoomFor: 6)
    }

    /// At 32 kHz, the margin of 0.0001 radians per sample is about 0.51 Hz.
    func testSkipsBandsTooCloseToHalfTheRate() throws {
        let cases: [(distance: Double, gain: Double, q: Double, isAccepted: Bool)] = [
            // The largest valid value: the rounded filter is not stable.
            (16_000 - (16_000.0).nextDown, 24, 20, false),
            // A cut whose rounded filter boosts by 1.34 dB beside its center.
            (0.0001, -1, 2, false),
            (0.5, 24, 20, false),
            (0.52, 24, 20, true),
        ]
        for (distance, gain, q, isAccepted) in cases {
            let result = try program([(16_000 - distance, gain, q)], sampleRate: 32_000)
            XCTAssertEqual(result.filters.count, isAccepted ? 1 : 0, "\(distance) Hz")
            XCTAssertEqual(result.skippedBands.count, isAccepted ? 0 : 1, "\(distance) Hz")
            XCTAssertTrue(result.filters.allSatisfy(isStable))
        }
    }

    func testSkipsBothBandsOfACancellingPair() throws {
        let result = try program(
            [(15_999.9985, 24, 20), (15_999.9985, -24, 20)], sampleRate: 32_000
        )
        XCTAssertEqual(result.filters, [])
        XCTAssertEqual(result.preamp, 0)
    }

    func testSkipsBandsTooCloseToZero() throws {
        let result = try program([(20, 24, 20), (1000, 6, 1)], sampleRate: 2_000_000)
        XCTAssertEqual(result.filters.count, 1)
        XCTAssertEqual(result.skippedBands.map(\.frequency), [20])
    }

    func testExtremeBandsGiveStableFilters() throws {
        for sampleRate in [8000.0, 44_100, 192_000, 768_000] {
            for (gain, q) in [(24.0, 20.0), (-24, 20), (24, 0.1), (-24, 0.1)] {
                let filter = try XCTUnwrap(
                    program([(20, gain, q)], sampleRate: sampleRate).filters.first
                )
                XCTAssertTrue(isStable(filter))
                XCTAssertEqual(
                    response([filter], at: 20, sampleRate: sampleRate), gain, accuracy: 0.01
                )
            }
        }
    }

    func testRejectsInvalidSampleRates() {
        for rate in [0.0, -48_000] {
            assertRejected([], sampleRate: rate, .notPositive(rate))
        }
        for rate in [Double.nan, .infinity, -.infinity] {
            assertRejected([], sampleRate: rate, .notFinite)
        }
    }

    func testLimitsTheNumberOfBands() throws {
        let band = (100.0, 1.0, 1.0)
        let largest = try program(Array(repeating: band, count: 32))
        XCTAssertEqual(largest.filters.count, 32)
        assertPreamp(largest, makesRoomFor: 32)
        assertRejected(
            Array(repeating: band, count: 33), sampleRate: 48_000,
            .tooManyBands(count: 33, maximum: 32)
        )
    }

    // MARK: - Helpers

    private func program(
        _ bands: [(Double, Double, Double)],
        preamp: Double = 0,
        sampleRate: Double = 48_000
    ) throws -> EqualizerProgram {
        try EqualizerProgram(
            preset: EqualizerPreset(
                name: "Test", preamp: preamp,
                bands: bands.map { try EqualizerBand(frequency: $0.0, gain: $0.1, q: $0.2) }
            ),
            sampleRate: sampleRate
        )
    }

    /// Never less room than the peak needs, and only slightly more.
    private func assertPreamp(
        _ program: EqualizerProgram, makesRoomFor peak: Double, line: UInt = #line
    ) {
        XCTAssertLessThanOrEqual(program.preamp, -peak, line: line)
        XCTAssertGreaterThanOrEqual(program.preamp, -peak - excessRoom, line: line)
    }

    private func assertRejected(
        _ bands: [(Double, Double, Double)],
        sampleRate: Double,
        _ expected: DSPParameterError,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try program(bands, sampleRate: sampleRate), line: line) {
            XCTAssertEqual($0 as? DSPParameterError, expected, line: line)
        }
    }

    private func isStable(_ filter: BiquadCoefficients) -> Bool {
        abs(filter.a2) < 1 && abs(filter.a1) < 1 + filter.a2
    }

    /// Gain in dB of filters in series, from their transfer function.
    private func response(
        _ filters: [BiquadCoefficients],
        at frequency: Double,
        sampleRate: Double = 48_000
    ) -> Double {
        let angle = 2 * Double.pi * frequency / sampleRate
        func power(_ c0: Double, _ c1: Double, _ c2: Double) -> Double {
            let real = c0 + c1 * cos(angle) + c2 * cos(2 * angle)
            let imaginary = c1 * sin(angle) + c2 * sin(2 * angle)
            return real * real + imaginary * imaginary
        }
        return filters.reduce(0) {
            $0 + 10 * log10(power($1.b0, $1.b1, $1.b2) / power(1, $1.a1, $1.a2))
        }
    }
}

/// A seeded generator, so that every run tests the same presets.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
