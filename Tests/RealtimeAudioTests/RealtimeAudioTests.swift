import Foundation
import RealtimeAudio
import SharedModels
import SonoraDSP
import XCTest

final class RealtimeAudioTests: XCTestCase {
    // MARK: - Filters

    func testFlatProgramKeepsSamples() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        let left = sine(440, amplitude: 0.9, count: 4800)
        let right = sine(1000, amplitude: 0.3, count: 4800)
        let output = harness.play(left: left, right: right)
        XCTAssertEqual(output.left, left)
        XCTAssertEqual(output.right, right)
        XCTAssertEqual(harness.stats.limitedFrames, 0)
    }

    func testFilteredSineReachesTheDesignedLevel() throws {
        // The preamp is -20 dB, so the 6 dB band leaves the sine at -14 dB.
        let program = try RAProgram([(1000, 6, 1)], preamp: -20)
        let expected = try Decibels.toAmplitude(-14)
        for layout in [ProcessorHarness.Layout.interleaved, .separate] {
            let harness = try ProcessorHarness(program, layout: layout)
            harness.start()
            let input = sine(1000, amplitude: 1, count: 48_000)
            let output = harness.play(left: input, right: input.map { $0 / 2 })
            XCTAssertEqual(amplitude(output.left.suffix(4800)), expected, accuracy: 1e-4)
            XCTAssertEqual(amplitude(output.right.suffix(4800)), expected / 2, accuracy: 1e-4)
        }
    }

    func testLowNarrowBandAtAHighRateReachesTheDesignedLevel() throws {
        let program = try RAProgram([(20, 24, 20)], preamp: -24, sampleRate: 192_000)
        let harness = try ProcessorHarness(program, sampleRate: 192_000)
        harness.start()
        // This filter needs several seconds to settle.
        let input = sine(20, amplitude: 0.5, count: 192_000 * 12, sampleRate: 192_000)
        let output = harness.play(input, bufferSize: 4096)
        XCTAssertEqual(amplitude(output.suffix(192_000)), 0.5, accuracy: 0.001)
    }

    func testBufferSizeDoesNotChangeTheOutput() throws {
        let program = try RAProgram([(60, 9, 1), (3000, -6, 2)])
        let input = sine(200, amplitude: 0.7, count: 9600)
        let outputs = try [1, 64, 511, 4096].map { size in
            let harness = try ProcessorHarness(program)
            harness.start()
            return harness.play(input, bufferSize: size)
        }
        for output in outputs.dropFirst() {
            XCTAssertEqual(output, outputs[0])
        }
    }

    // MARK: - Full scale

    func testOutputNeverExceedsTheCeiling() throws {
        let program = try RAProgram([(60, 24, 1)])
        let impulse = [Float](unsafeUninitializedCapacity: 24_000) { buffer, count in
            buffer.initialize(repeating: 0)
            buffer[0] = 0.5
            count = 24_000
        }
        let probe = try ProcessorHarness(program)
        probe.start()
        // Full-scale samples whose signs add up every part of the response at the last one.
        let worst = Array(probe.play(impulse).map { $0 < 0 ? Float(-1) : 1 }.reversed())
        for input in [worst, worst.map { $0 * 1.09 }, sine(60, amplitude: 1.09, count: 48_000)] {
            let harness = try ProcessorHarness(program)
            harness.start()
            let output = harness.play(input)
            XCTAssertLessThanOrEqual(output.map(abs).max() ?? .infinity, RACeiling)
        }
        let harness = try ProcessorHarness(program)
        harness.start()
        harness.play(worst)
        XCTAssertGreaterThan(harness.stats.limitedFrames, 0)
    }

    func testLimiterReturnsSlowlyToTheFullLevel() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        harness.play([Float](repeating: 2, count: 512))
        let output = harness.play([Float](repeating: 0.5, count: 192_000))
        let lowestGain = Double(RACeiling) / 2
        XCTAssertEqual(Double(output[0]), 0.5 * lowestGain, accuracy: 1e-3)
        // After its time constant of 0.2 s, 1/e of the reduction is left.
        XCTAssertEqual(
            Double(output[9599]), 0.5 * (1 - (1 - lowestGain) * exp(-1)), accuracy: 1e-3
        )
        XCTAssertEqual(output.last, 0.5)
    }

    func testLimiterKeepsTheBalanceBetweenChannels() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        let output = harness.play(
            left: [Float](repeating: 2, count: 512), right: [Float](repeating: 0.5, count: 512)
        )
        for (left, right) in zip(output.left, output.right) {
            XCTAssertEqual(left / right, 4, accuracy: 1e-4)
        }
    }

    // MARK: - Changes

    func testChangesCauseNoJump() throws {
        let boost = try RAProgram([(1000, 12, 1)])
        let changes: [(RAProgram, RAProgram)] = [
            (.flat(), boost), (boost, .flat()), (boost, .flat(level: boost.preamp)),
        ]
        for (first, second) in changes {
            let harness = try ProcessorHarness(first)
            harness.start()
            let input = sine(1000, amplitude: 0.5, count: 48_000)
            // A quarter of a period later, the change starts at a peak, where a jump is largest.
            var output = harness.play(Array(input[..<12]))
            harness.set(second)
            output += harness.play(Array(input[12...]))
            XCTAssertEqual(harness.stats.activeProgram, 2)
            // A 1 kHz sine at 0.5 moves by at most 0.0655 per sample on its own.
            XCTAssertLessThan(largestStep(output), 0.0665)
        }
    }

    /// Peaking filters do not change a constant signal, so it shows the level alone.
    func testTurningOffKeepsTheLevel() throws {
        let boost = try RAProgram([(1000, 12, 1)])
        let harness = try ProcessorHarness(boost)
        harness.start()
        let constant = [Float](repeating: 0.5, count: 48_000)
        harness.play(constant)
        harness.set(.flat(level: boost.preamp))
        let output = harness.play(constant)
        XCTAssertEqual(harness.stats.activeProgram, 2)
        for sample in output {
            XCTAssertEqual(sample, Float(0.5 * boost.preamp), accuracy: 5e-4)
        }
    }

    func testLevelChangesSlowly() throws {
        let quiet = try Decibels.toAmplitude(-12)
        for (first, second) in [(1, quiet), (quiet, 1)] {
            let harness = try ProcessorHarness(.flat(level: first))
            harness.start()
            harness.set(.flat(level: second))
            let output = harness.play([Float](repeating: 0.5, count: 48_000))
            XCTAssertEqual(output.last ?? 0, Float(0.5 * second), accuracy: 1e-6)
            // The change takes 300 ms, or 14,400 frames, in even decibels. The largest step is at
            // the louder end.
            let step = Float(0.5 * log(1 / quiet) / 14_400)
            XCTAssertLessThan(largestStep(output), step * 1.01)
        }
    }

    /// The boosted sine has the same level before and after, so nothing should be heard.
    /// The preamp comes from the Swift filters, so the callback must play the same ones.
    func testFiltersMatchTheOnesThatSetTheLevel() throws {
        let bands: Bands = [(20, 24, 20), (80, -12, 0.7), (1000, 6, 1), (19_000, -24, 0.1)]
        let design = try equalizerProgram(bands, sampleRate: 48_000)
        XCTAssertEqual(design.filters.count, bands.count)
        let harness = try ProcessorHarness(RAProgram(bands))
        harness.start()
        harness.play([Float](repeating: 0, count: 4800))
        var input = [Float](repeating: 0, count: 9600)
        input[0] = 0.5
        let output = harness.play(input)
        var expected = input.map { Double($0) * pow(10, design.preamp / 20) }
        for filter in design.filters {
            var first = 0.0, second = 0.0
            expected = expected.map { sample in
                let result = filter.b0 * sample + first
                first = filter.b1 * sample - filter.a1 * result + second
                second = filter.b2 * sample - filter.a2 * result
                return result
            }
        }
        for (played, wanted) in zip(output, expected) {
            XCTAssertEqual(Double(played), wanted, accuracy: 1e-7)
        }
    }

    func testChangeToABoostHasNoDip() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        harness.set(try RAProgram([(1000, 12, 1)]))
        let output = harness.play(sine(1000, amplitude: 0.5, count: 48_000))
        XCTAssertEqual(harness.stats.activeProgram, 2)
        assertSteady(output, amplitude: 0.5, period: 48, tolerance: 0.005)
    }

    private typealias Bands = [(frequency: Double, gain: Double, q: Double)]

    /// Mixing the sound of two whole presets makes some of these tones nearly disappear, because
    /// their phases are opposite.
    func testTonesStayNearTheirLevelsDuringAChange() throws {
        func tenBands(_ gain: Double) -> Bands {
            [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000].map {
                ($0, $0 <= 500 ? gain : -gain, 1)
            }
        }
        let cases: [(name: String, first: Bands, second: Bands, tone: Double)] = [
            ("reversed", tenBands(6), tenBands(-6), 700),
            ("strongly reversed", tenBands(12), tenBands(-12), 700),
            ("reduced", tenBands(12), tenBands(6), 700),
            ("shared cut", [(80, 6, 1), (160, -6, 1), (1000, -12, 1)],
             [(80, -6, 1), (160, 6, 1), (1000, -12, 1)], 1000),
            ("narrow", [(960, 12, 12), (1040, -12, 12)],
             [(960, -12, 12), (1040, 12, 12)], 1000),
            ("moved", [(500, 24, 1)], [(2000, 24, 1)], 1000),
            ("opposite to the input", [2000, 3000, 4000, 6000].map { ($0, 24, 1) },
             [(1000, 24, 1)], 1000),
            ("adjusted", [(1000, 12, 1)], [(1000, 11, 1)], 1000),
            ("off", tenBands(6), [], 700),
        ]
        for (name, first, second, tone) in cases {
            try assertChange(name, from: first, to: second, tone: tone)
        }
    }

    func testChangesOfStrongNarrowOrOverlappingBandsKeepTheLevel() throws {
        let kept: Bands = [63, 125, 250, 500].map { ($0, -12, 2) }
        let cases: [(name: String, first: Bands, second: Bands, tone: Double)] = [
            // The level falls by 144 dB to make room for the boosts.
            ("strong", [], Array(repeating: (1000, 24, 1), count: 6), 1000),
            ("raised", [(1000, 1, 1)], [(1000, 22, 1)], 1000),
            ("overlapping", [(80, 12, 0.7), (125, -12, 0.7)], [(80, -12, 0.7), (125, 12, 0.7)],
             100),
            ("others removed", [(80, 12, 0.7), (90, 12, 0.7), (100, 12, 10)], [(100, 12, 10)], 100),
            ("wider and reversed", [(1000, 12, 8)], [(1000, -12, 0.5)], 1400),
            ("narrower", [(80, -12, 0.7), (100, -18, 20)], [(80, -12, 6), (100, -18, 20)], 100),
            ("slightly wider", [(100, 12, 8)], [(100, 12, 7.9)], 100),
            ("wider at one center", [(95, 12, 0.7)], [(95, 12, 20)], 100),
            ("wider and weaker", [(1000, -12, 12)], [(1000, -2, 0.5)], 1100),
            ("one of two removed", [(1000, -2, 0.5), (1000, -12, 12)], [(1000, -12, 12)], 1100),
            ("two moved", [(63, 18, 1.4), (80, 18, 1.4)], [(125, 18, 1.4), (160, 18, 1.4)], 100),
            ("moved a little", [(99, 18, 2), (100, 0, 1)], [(100, 0, 1), (101, 18, 2)], 100),
            ("others stay", [(31, -12, 2)] + kept + [(1000, 20, 2)],
             [(31, -12.1, 2)] + kept + [(1000, 20, 2)], 1000),
            ("new and slow", [(80, 12, 1)], [(100, 12, 10)], 100),
            ("kept and slow", [(50, -12, 0.1), (100, 12, 20)], [(50, -6, 0.1), (100, 12, 20)],
             100),
            ("kept cut", [(100, -18, 10)], [(80, 12, 1), (100, -18, 10)], 100),
            ("removed cut", [(80, 9, 1), (100, -18, 10)], [(80, -9, 1)], 100),
        ]
        for (name, first, second, tone) in cases {
            try assertChange(name, from: first, to: second, tone: tone)
        }
    }

    /// Beside the center, the width decides the level, so it must move slowly too.
    func testWidthChangesSlowly() throws {
        let harness = try ProcessorHarness(RAProgram([(1000, 12, 8)]))
        harness.start()
        let input = sine(1500, amplitude: 0.05, count: 48_000)
        harness.play(input)
        harness.set(try RAProgram([(1000, 12, 0.5)]))
        let output = harness.play(input)
        // Windows of 10 ms, which hold whole periods.
        let levels = stride(from: 0, to: output.count, by: 480).map {
            20 * log10(amplitude(output[$0..<$0 + 480]))
        }
        XCTAssertGreaterThan(levels[99] - levels[0], 6)
        for (previous, next) in zip(levels, levels.dropFirst()) {
            XCTAssertLessThan(abs(next - previous), 1)
        }
    }

    /// A band can ring for seconds after it left, but the next preset must not wait for it.
    func testProgramIsTakenWhileOldBandsFade() throws {
        let harness = try ProcessorHarness(RAProgram([(20, 24, 20)]))
        harness.start()
        harness.play(sine(20, amplitude: 0.5, count: 480_000))
        harness.set(.flat())
        harness.play([Float](repeating: 0, count: 96_512))
        XCTAssertEqual(harness.stats.activeProgram, 2)
        harness.set(.flat(level: 0.5))
        harness.play([Float](repeating: 0, count: 15_360))
        XCTAssertEqual(harness.stats.activeProgram, 3)
    }

    /// The remainder of an old band must go on fading while the next change runs.
    /// Three programs do not fit in the memory for two.
    func testProgramWaitsWhileTooManyOldBandsFade() throws {
        func program(from start: Double) throws -> RAProgram {
            try RAProgram((0..<32).map {
                (start * pow(1.005, Double($0)), $0.isMultiple(of: 2) ? 6 : -6, 20)
            })
        }
        let input = sine(21, amplitude: 0.5, count: 480_000)
        func framesUntilActive(_ number: UInt64, in harness: ProcessorHarness) -> UInt64 {
            let start = harness.stats.frames
            while harness.stats.activeProgram < number, harness.stats.frames - start < 480_000 {
                let position = Int(harness.stats.frames) % input.count
                harness.play(Array(input[position..<(position + 480)]))
            }
            XCTAssertEqual(harness.stats.activeProgram, number)
            return harness.stats.frames - start
        }
        let direct = try ProcessorHarness(program(from: 100))
        direct.start()
        direct.set(try program(from: 400))
        let changeFrames = framesUntilActive(2, in: direct)

        let harness = try ProcessorHarness(program(from: 20))
        harness.start()
        harness.set(try program(from: 100))
        _ = framesUntilActive(2, in: harness)
        harness.set(try program(from: 400))
        // The bands around 20 Hz need more than 0.1 s to fade.
        XCTAssertGreaterThan(framesUntilActive(3, in: harness), changeFrames + 4800)
    }

    func testNewProgramDoesNotDelayTheFade() throws {
        let harness = try ProcessorHarness(RAProgram([(40, 6, 20)]))
        harness.start()
        harness.play(sine(40, amplitude: 0.5, count: 96_000))
        harness.set(.flat())
        var played = 0
        while harness.stats.activeProgram == 1, played < 1000 {
            harness.play(sine(40, amplitude: 0.5, count: 1200), bufferSize: 240)
            played += 1
        }
        harness.set(.flat())
        let output = harness.play([Float](repeating: 0, count: 14_400))
        // After 0.2 s, two time constants of the fade. Alone, the band would keep far more.
        let early = output[..<1200].map(abs).max() ?? 0
        let late = output[9600..<10_800].map(abs).max() ?? .infinity
        XCTAssertGreaterThan(early, 0)
        XCTAssertLessThan(late, early * 0.15)
    }

    /// A low sound is near zero at each crossing, so little in the memory does not mean silence.
    func testEndOfABandIsInaudibleInBothChannels() throws {
        let rate = 192_000.0
        for repeats in [false, true] {
            let harness = try ProcessorHarness(RAProgram([(32, 9, 12)]), sampleRate: rate)
            harness.start()
            let left = sine(32, amplitude: 0.02, count: 384_000, sampleRate: rate)
            let right = sine(32, amplitude: 0.5, count: 384_000, sampleRate: rate)
            _ = harness.play(left: left, right: right)
            harness.set(.flat())
            _ = harness.play(left: left, right: right)
            harness.play([Float](repeating: 0, count: 256), bufferSize: 256)
            if repeats { harness.set(.flat()) }
            let silence = [Float](repeating: 0, count: 288_000)
            let output = harness.play(left: silence, right: silence, bufferSize: 256)
            for channel in [output.left, output.right] {
                // Nothing that could be heard ends at once.
                let end = channel.lastIndex { $0 != 0 } ?? 0
                let last = channel[max(0, end - 6000)...end].map(abs).max() ?? .infinity
                XCTAssertGreaterThan(end, 6000)
                XCTAssertLessThan(last, 3e-5)
            }
        }
    }

    /// The band that just left comes back, which must not disturb the one that is playing.
    func testReturningBandLeavesTheOthersAlone() throws {
        // Without boosts the level stays, so a tone beside the center of the other band must too.
        let harness = try ProcessorHarness(RAProgram([(8000, -12, 8)]))
        harness.start()
        let tone = sine(1500, amplitude: 0.5, count: 14_880)
        harness.play(tone)
        harness.set(try RAProgram([(1000, -24, 1)]))
        // It stops as soon as the change is over, while the first band still fades.
        var played = 0
        while harness.stats.activeProgram == 1, played < 1000 {
            // Three whole periods, so that the tone goes on without a jump.
            harness.play(Array(tone[..<96]), bufferSize: 96)
            played += 1
        }
        XCTAssertEqual(harness.stats.activeProgram, 2)
        harness.set(try RAProgram([(1000, -24, 1), (8000, -12, 8)]))
        let output = harness.play(sine(1500, amplitude: 0.5, count: 48_000))
        XCTAssertEqual(harness.stats.activeProgram, 3)
        let levels = stride(from: 0, to: output.count, by: 480).map {
            20 * log10(amplitude(output[$0..<$0 + 480]))
        }
        XCTAssertEqual(try XCTUnwrap(levels.max()), try XCTUnwrap(levels.min()), accuracy: 0.1)
    }

    /// Bands that leave must not end with a click, even if they ring for seconds.
    func testRemovingANarrowBandLeavesNoJump() throws {
        let harness = try ProcessorHarness(RAProgram([(20, 24, 20)]))
        harness.start()
        harness.play(sine(20, amplitude: 0.5, count: 480_000))
        harness.set(.flat())
        // Silence shows the remainder of the band alone.
        let output = harness.play([Float](repeating: 0, count: 480_000))
        XCTAssertEqual(harness.stats.activeProgram, 2)
        XCTAssertEqual(output.last, 0)
        XCTAssertLessThan(largestStep(Array(output[96_000...])), 1e-3)
    }

    /// Plays a tone during a change and compares its level with those before and after.
    private func assertChange(
        _ name: String, from first: Bands, to second: Bands, tone: Double
    ) throws {
        let harness = try ProcessorHarness(RAProgram(first))
        harness.start()
        // Whole periods of every tone used here. Quiet, so that the limiter hides nothing.
        let input = sine(tone, amplitude: 0.05, count: 96_000)
        let before = amplitude(harness.play(input).suffix(4800))
        harness.set(try RAProgram(second))
        let output = harness.play(input)
        XCTAssertEqual(harness.stats.activeProgram, 2, name)
        let after = amplitude(harness.play(input).suffix(4800))
        let levels = stride(from: 0, to: output.count, by: 480).map {
            amplitude(output[$0..<$0 + 480])
        }
        let lowest = 20 * log10((levels.min() ?? 0) / min(before, after))
        let highest = 20 * log10((levels.max() ?? .infinity) / max(before, after))
        XCTAssertGreaterThan(lowest, -1, name)
        XCTAssertLessThan(highest, 1, name)
        // A sine moves by at most its amplitude times its angle per sample.
        let peak = Double(output.map(abs).max() ?? .infinity)
        XCTAssertLessThan(
            Double(largestStep(output)), peak * 2 * .pi * tone / 48_000 * 1.05, name
        )
    }

    /// Halfway through this change, the chain amplifies one tone above full scale.
    func testExtremeChangeStaysBelowTheCeiling() throws {
        let harness = try ProcessorHarness(RAProgram([
            (69.27, 18.74, 9.03), (1006.44, 11.04, 1.91), (3104, 4.7, 6.26), (5800, -20.94, 2.81),
        ]))
        harness.start()
        let input = sine(70, amplitude: 1, count: 96_000)
        harness.play(input)
        harness.set(try RAProgram([
            (73.58, 4.99, 6.59), (696, -10, 4.95), (1484, -4.45, 2.28), (11_930, -5.96, 5.74),
            (17_391, -20.07, 4.68),
        ]))
        let output = harness.play(input)
        XCTAssertEqual(harness.stats.activeProgram, 2)
        XCTAssertLessThanOrEqual(output.map(abs).max() ?? .infinity, RACeiling)
        XCTAssertEqual(harness.stats.filterResets, 0)
    }

    /// Thirty-two bands become thirty-two others, so the chain has its maximum length.
    func testReplacingEveryBandReachesTheNewLevels() throws {
        func bands(from start: Double) -> [(frequency: Double, gain: Double, q: Double)] {
            (0..<32).map { (start * pow(1.05, Double($0)), $0.isMultiple(of: 2) ? 6 : -6, 3) }
        }
        let input = sine(1000, amplitude: 0.5, count: 48_000)
        let second = try RAProgram(bands(from: 900))
        let direct = try ProcessorHarness(second)
        direct.start()
        let expected = amplitude(direct.play(input).suffix(4800))

        let changed = try ProcessorHarness(RAProgram(bands(from: 100)))
        changed.start()
        changed.set(second)
        while changed.stats.activeProgram == 1, changed.stats.frames < 480_000 {
            changed.play(input)
        }
        XCTAssertEqual(changed.stats.activeProgram, 2)
        XCTAssertEqual(amplitude(changed.play(input).suffix(4800)), expected, accuracy: 1e-4)
        // Every program must leave room for the next one.
        for number in 3...6 {
            changed.set(try RAProgram(bands(from: number.isMultiple(of: 2) ? 900 : 100)))
            changed.play(input + input + input + input)
            XCTAssertEqual(changed.stats.activeProgram, UInt64(number))
        }
        XCTAssertEqual(amplitude(changed.play(input).suffix(4800)), expected, accuracy: 1e-4)
    }

    /// This filter would ring for minutes, but it must not block the control or end in a click.
    func testExtremelyNarrowBandFadesOut() throws {
        let rate = 8000.0
        let narrow = try RAProgram([(3999, 24, 20)], sampleRate: rate)
        let harness = try ProcessorHarness(narrow, sampleRate: rate)
        harness.start()
        let second = (0..<8000).map { Float(0.05 * cos(2 * .pi * 3999 * Double($0) / rate)) }
        for _ in 0..<10 { harness.play(second) }
        harness.set(.flat())
        // Up to 2 s for the change, and then the fade.
        let output = harness.play([Float](repeating: 0, count: 40_000))
        XCTAssertEqual(harness.stats.activeProgram, 2)
        XCTAssertEqual(output.last, 0)
        // The sign alternates near half the sample rate, so compare the size of the samples.
        XCTAssertLessThan(largestStep(output.map(abs)), 0.002)
    }

    func testCountsBreaksInEachTimeline() throws {
        let harness = try ProcessorHarness(.flat())
        // Buffers of 2 frames. The input skips 10 frames once, the output repeats 2 frames once and
        // loses its position once.
        let inputs: [Double?] = [100, 102, 114, 116, 118, 120]
        let outputs: [Double?] = [7, 9, 11, 11, nil, 500]
        for (input, output) in zip(inputs, outputs) {
            _ = harness.call(
                [(2, [0, 0, 0, 0])], inputSample: input, outputSample: output
            )
        }
        XCTAssertEqual(harness.stats.inputDiscontinuities, 1)
        XCTAssertEqual(harness.stats.outputDiscontinuities, 2)
    }

    func testLastRequestWins() throws {
        // At the start and in the middle of a change of 14,400 frames.
        for elapsed in [512, 10_240] {
            let harness = try ProcessorHarness(.flat())
            harness.start()
            XCTAssertEqual(harness.set(.flat(level: 0.9)), 2)
            harness.play([Float](repeating: 0.5, count: elapsed))
            XCTAssertEqual(harness.set(.flat(level: 0.2)), 3)
            XCTAssertEqual(harness.set(.flat(level: 0.4)), 4)
            var finished: [UInt64] = []
            for _ in 0..<200 {
                harness.play([Float](repeating: 0.5, count: 512))
                if finished.last != harness.stats.activeProgram {
                    finished.append(harness.stats.activeProgram)
                }
            }
            XCTAssertEqual(finished, [1, 2, 4])
            XCTAssertEqual(
                harness.play([Float](repeating: 0.5, count: 1))[0], 0.2, accuracy: 1e-6
            )
        }
    }

    func testRepeatingAProgramDoesNotChangeTheSound() throws {
        let bass = try RAProgram([(40, 12, 2)])
        let input = sine(40, amplitude: 0.5, count: 48_000)
        let steady = try ProcessorHarness(bass)
        let changed = try ProcessorHarness(bass)
        for harness in [steady, changed] {
            harness.start()
            harness.play(input)
        }
        changed.set(bass)
        let expected = steady.play(input)
        let output = changed.play(input)
        XCTAssertEqual(changed.stats.activeProgram, 2)
        for (sample, reference) in zip(output, expected) {
            XCTAssertEqual(sample, reference, accuracy: 1e-6)
        }
    }

    func testControlNeverWaitsForStoppedCallbacks() throws {
        for elapsed in [0, 512, 10_240] {
            let harness = try ProcessorHarness(.flat())
            harness.start()
            harness.set(.flat(level: 0.9))
            harness.play([Float](repeating: 0.5, count: elapsed))
            for index in 0..<1000 {
                XCTAssertEqual(harness.set(.flat(level: 0.5)), UInt64(index) + 3)
            }
            RAProcessorSetAudible(harness.processor, false)
            // The harness releases the processor in the middle of the change.
        }
    }

    /// The quotient of these levels is infinite.
    func testAcceptsTheLowestLevel() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        XCTAssertEqual(harness.set(.flat(level: .leastNonzeroMagnitude)), 2)
        let constant = [Float](repeating: 0.5, count: 48_000)
        XCTAssertEqual(harness.play(constant).last, 0)
        XCTAssertEqual(harness.set(.flat()), 3)
        let rising = harness.play(constant)
        XCTAssertEqual(rising.last ?? 0, 0.5, accuracy: 1e-6)
        let largestStep = zip(rising.dropFirst(), rising).map { abs($0 - $1) }.max()
        XCTAssertLessThan(largestStep ?? .infinity, 0.05)
    }

    func testRejectsInvalidPrograms() throws {
        let harness = try ProcessorHarness(.flat())
        func program(_ frequency: Double, _ gain: Double, _ q: Double) -> RAProgram {
            var program = RAProgram.flat()
            program.bandCount = 1
            program.bands.0 = RABand(frequency: frequency, gain: gain, q: q)
            return program
        }
        XCTAssertNotEqual(harness.set(program(1000, 24, 20)), 0)
        var tooLong = RAProgram.flat()
        tooLong.bandCount = UInt32(RA_MAXIMUM_BANDS) + 1
        let invalid = [
            program(0, 6, 1), program(24_000, 6, 1), program(.nan, 6, 1), program(1000, 24.1, 1),
            program(1000, -.infinity, 1), program(1000, .nan, 1), program(1000, 6, 0),
            program(1000, 6, 101), program(1000, 6, .nan), tooLong,
            .flat(level: 0), .flat(level: 1.1), .flat(level: .nan),
        ]
        for program in invalid {
            XCTAssertEqual(harness.set(program), 0)
        }
    }

    /// `RealtimeAudio` cannot import the limits of `SonoraDSP`, so it repeats them.
    func testAcceptsTheLimitsOfSonoraDSP() throws {
        XCTAssertEqual(EqualizerProgram.maximumBands, Int(RA_MAXIMUM_BANDS))
        for gain in [EqualizerBand.gainRange.lowerBound, EqualizerBand.gainRange.upperBound] {
            for q in [EqualizerBand.qRange.lowerBound, EqualizerBand.qRange.upperBound] {
                // The processor refuses a program outside its own limits.
                _ = try ProcessorHarness(RAProgram([(1000, gain, q)]))
            }
        }
    }

    func testRejectsInvalidStart() {
        let route = ProcessorHarness.route(.interleaved)
        var valid = RAProgram.flat()
        var silent = RAProgram.flat(level: 0)
        for rate in [Double.nan, .infinity, -48_000, 999, 1_000_001] {
            XCTAssertNil(RAProcessorCreate(rate, route, [2], &valid))
        }
        XCTAssertNil(RAProcessorCreate(48_000, route, [2], &silent))
    }

    func testRejectsRoutesThatAreNotStereo() {
        let left = RAChannel(buffer: 0, channel: 0, channelCount: 2)
        let right = RAChannel(buffer: 0, channel: 1, channelCount: 2)
        let outside = RAChannel(buffer: 0, channel: 2, channelCount: 2)
        let missing = RAChannel(buffer: 1, channel: 1, channelCount: 2)
        let contradictory = RAChannel(buffer: 0, channel: 1, channelCount: 3)
        for other in [left, outside, missing, contradictory] {
            for (input, output) in [(other, right), (right, other)] {
                var program = RAProgram.flat()
                let route = RARoute(
                    inputBufferCount: 1, outputBufferCount: 1,
                    inputLeft: left, inputRight: input, outputLeft: left, outputRight: output
                )
                XCTAssertNil(RAProcessorCreate(48_000, route, [2], &program))
            }
        }
    }

    // MARK: - Start and stop

    func testFadesFromAndToExactSilence() throws {
        let harness = try ProcessorHarness(.flat())
        let constant = [Float](repeating: 0.5, count: 4800)
        XCTAssertEqual(harness.play(constant), [Float](repeating: 0, count: 4800))
        XCTAssertTrue(RAProcessorIsSilent(harness.processor))

        RAProcessorSetAudible(harness.processor, true)
        XCTAssertFalse(RAProcessorIsSilent(harness.processor))
        let start = harness.play(constant)
        XCTAssertLessThan(start[0], 0.001)
        XCTAssertEqual(start.last, 0.5)

        RAProcessorSetAudible(harness.processor, false)
        XCTAssertFalse(RAProcessorIsSilent(harness.processor))
        let stop = harness.play(constant)
        XCTAssertEqual(stop.last, 0)
        XCTAssertTrue(RAProcessorIsSilent(harness.processor))
        for output in [start, stop] {
            // The fade takes 960 frames, so each step is 0.5 / 960.
            XCTAssertLessThan(largestStep(output), 0.00053)
        }
    }

    func testConfirmsSilenceOnlyAfterASilentBuffer() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        RAProcessorSetAudible(harness.processor, false)
        // The fade takes 960 frames, so most of this buffer is audible.
        let last = harness.play([Float](repeating: 0.5, count: 1024), bufferSize: 1024)
        XCTAssertGreaterThan(last[0], 0)
        XCTAssertFalse(RAProcessorIsSilent(harness.processor))
        harness.play([Float](repeating: 0.5, count: 1024), bufferSize: 1024)
        XCTAssertTrue(RAProcessorIsSilent(harness.processor))
        // The silence before a new start does not confirm the next stop.
        RAProcessorSetAudible(harness.processor, true)
        RAProcessorSetAudible(harness.processor, false)
        XCTAssertFalse(RAProcessorIsSilent(harness.processor))
    }

    // MARK: - Bad input

    func testInvalidSamplesDoNotSpoilLaterAudio() throws {
        let program = try RAProgram([(60, 12, 1)])
        let harness = try ProcessorHarness(program)
        let clean = try ProcessorHarness(program)
        harness.start()
        clean.start()
        let bad = harness.play([.nan, .infinity, -.infinity, .greatestFiniteMagnitude, 0.5])
        XCTAssertTrue(bad.allSatisfy { $0.isFinite && abs($0) <= RACeiling })
        XCTAssertEqual(harness.stats.invalidSamples, 8)

        let input = sine(200, amplitude: 0.5, count: 96_000)
        let output = harness.play(input).suffix(4800)
        XCTAssertEqual(amplitude(output), amplitude(clean.play(input).suffix(4800)), accuracy: 1e-4)
    }

    func testInvalidSamplesDoNotCountAsSignal() throws {
        let harness = try ProcessorHarness(.flat())
        harness.play([.nan, .infinity, .greatestFiniteMagnitude, 0])
        XCTAssertEqual(harness.stats.firstSignalTicks, 0)
        XCTAssertEqual(RAProcessorTakePeaks(harness.processor).input, 0)
        harness.play([RASignalThreshold])
        XCTAssertGreaterThan(harness.stats.firstSignalTicks, 0)
    }

    func testUnexpectedBuffersSilenceForGood() throws {
        let good: [(channels: Int, samples: [Float])] = [(2, [0.5, 0.5, 0.5, 0.5])]
        let cases: [(
            input: [(channels: Int, samples: [Float])],
            output: [(channels: Int, samples: [Float])]
        )] = [
            ([], good),
            ([(1, [0.5, 0.5])], good),
            ([(2, [0.5, 0.5])], good),
            (good + good, good),
            (good, good + good),
            ([(2, [])], [(2, [])]),
            // One and a half frames.
            ([(2, [0.5, 0.5, 0.5])], [(2, [0.5, 0.5])]),
        ]
        for (input, output) in cases {
            let harness = try ProcessorHarness(.flat())
            harness.start()
            let silence = output.map { [Float](repeating: 0, count: $0.samples.count) }
            XCTAssertEqual(harness.call(input, output: output), silence)
            XCTAssertTrue(RAProcessorStopRequested(harness.processor))
            XCTAssertTrue(RAProcessorIsSilent(harness.processor))
            XCTAssertEqual(harness.call(good), [[0, 0, 0, 0]])
            XCTAssertEqual(harness.stats.layoutFaults, 1)
        }
    }

    func testChangeOfAnUnusedOutputBufferSilencesForGood() throws {
        // The second one keeps the total number of channels.
        for changed in [[2, 1], [1, 3]] {
            let harness = try ProcessorHarness(.flat(), unusedOutputs: [2, 2])
            func call(_ unused: [Int]) {
                _ = harness.call([(2, [0.5, 0.5])], output: ([2] + unused).map {
                    (channels: $0, samples: [Float](repeating: 0, count: $0))
                })
            }
            call([2, 2])
            XCTAssertFalse(RAProcessorStopRequested(harness.processor))
            call(changed)
            XCTAssertTrue(RAProcessorStopRequested(harness.processor))
        }
    }

    func testSilenceLeavesNoResidue() throws {
        let harness = try ProcessorHarness(RAProgram([(1000, 24, 1)]))
        harness.start()
        harness.play(sine(1000, amplitude: 1, count: 4800))
        harness.play([Float](repeating: .leastNonzeroMagnitude, count: 4800))
        harness.play([Float](repeating: 0, count: 96_000))
        XCTAssertEqual(
            harness.play([Float](repeating: 0, count: 512)), [Float](repeating: 0, count: 512)
        )
    }

    /// The cuts leave tiny values that the boosts multiply again. Clearing them would be heard.
    func testCuttingAndBoostingATinySignalKeepsItTiny() throws {
        let cuts = try RAProgram(Array(repeating: (1000, -24, 1), count: 14))
        let boosts = try RAProgram(Array(repeating: (1000, 24, 1), count: 14))
        let harness = try ProcessorHarness(cuts.followed(by: boosts))
        harness.start()
        var input = [Float](repeating: 0, count: 48_000)
        input[0] = 1e-12
        let output = harness.play(input, bufferSize: 128)
        XCTAssertLessThan(output.map(abs).max() ?? .infinity, 1e-6)
    }

    /// Rounding errors must not grow into noise after the sound ends.
    func testManyCancellingBandsStaySilentAfterASound() throws {
        let bands = Array(repeating: (frequency: 60.0, gain: -24.0, q: 1.0), count: 16)
            + Array(repeating: (frequency: 60.0, gain: 24.0, q: 1.0), count: 16)
        let harness = try ProcessorHarness(RAProgram(bands))
        harness.start()
        var input = [Float](repeating: 0, count: 48_000)
        input[0] = 0.5
        let output = harness.play(input)
        XCTAssertEqual(output[0], 0.5, accuracy: 0.01)
        XCTAssertLessThan(output.dropFirst().map(abs).max() ?? .infinity, 1e-6)
    }

    // MARK: - Muter

    func testPlaysOnlyWhileTheMuterWorks() throws {
        let constant = [Float](repeating: 0.5, count: 4800)
        // The limit is an hour, so that a slow test machine does not matter.
        let working = try ProcessorHarness(.flat())
        working.play(constant)
        let player = try ProcessorHarness(.flat())
        RAProcessorRequireMuter(player.processor, working.processor, 3600, 3600)
        player.start()
        XCTAssertEqual(player.play(constant).last, 0.5)
        XCTAssertFalse(RAProcessorMuterLost(player.processor))

        // A layout fault in the muter stops playback at once, even in the middle of a fade.
        RAProcessorSetAudible(player.processor, false)
        player.play([Float](repeating: 0.5, count: 100))
        _ = working.call([])
        XCTAssertEqual(player.play(constant), [Float](repeating: 0, count: 4800))
        XCTAssertTrue(RAProcessorMuterLost(player.processor))
    }

    func testNeverPlaysWithoutAMuterThatRan() throws {
        let idle = try ProcessorHarness(.flat())
        let player = try ProcessorHarness(.flat())
        RAProcessorRequireMuter(player.processor, idle.processor, 3600, 3600)
        RAProcessorSetAudible(player.processor, true)
        let constant = [Float](repeating: 0.5, count: 4800)
        XCTAssertEqual(player.play(constant), [Float](repeating: 0, count: 4800))
        // The loss is final.
        idle.play(constant)
        XCTAssertEqual(player.play(constant), [Float](repeating: 0, count: 4800))
    }

    /// A callback of the muter that began in time can publish its signal after the limit. Until its
    /// heartbeat is too old, only a signal that began too late counts as a loss.
    func testWaitsForAMuterThatIsStillMeasuringItsSignal() throws {
        let constant = [Float](repeating: 0.5, count: 512)
        let muter = try ProcessorHarness(.flat())
        muter.play([Float](repeating: 0, count: 512))
        let player = try ProcessorHarness(.flat())
        // One microsecond passes long before the player runs.
        RAProcessorRequireMuter(player.processor, muter.processor, 3600, 1e-6)
        RAProcessorSetAudible(player.processor, true)
        player.play(constant)
        XCTAssertFalse(RAProcessorMuterLost(player.processor))

        muter.play(constant)
        XCTAssertEqual(player.play(constant), [Float](repeating: 0, count: 512))
        XCTAssertTrue(RAProcessorMuterLost(player.processor))
    }

    func testStopsWhenAMuterKeepsRunningWithoutSignal() throws {
        let silence = [Float](repeating: 0, count: 512)
        let muter = try ProcessorHarness(.flat())
        muter.play(silence)
        // The last callback is recent and the first one is not.
        Thread.sleep(forTimeInterval: 0.1)
        muter.play(silence)
        let player = try ProcessorHarness(.flat())
        RAProcessorRequireMuter(player.processor, muter.processor, 0.05, 1e-6)
        RAProcessorSetAudible(player.processor, true)
        XCTAssertEqual(player.play([Float](repeating: 0.5, count: 512)), silence)
        XCTAssertTrue(RAProcessorMuterLost(player.processor))
    }

    func testStopsWhenTheMuterIsTooOldOrBroken() throws {
        let constant = [Float](repeating: 0.5, count: 512)
        let working = try ProcessorHarness(.flat())
        working.play(constant)
        let quiet = try ProcessorHarness(.flat())
        quiet.play([Float](repeating: 0, count: 512))
        let broken = try ProcessorHarness(.flat())
        _ = broken.call([])
        XCTAssertEqual(broken.stats.firstCallbackTicks, 0)
        // A limit of 0 has always passed. One microsecond passes long before the player runs.
        for (muter, age, signal) in [
            (working, 0.0, 3600.0), (working, 1e-6, 3600), (working, 3600, 0),
            (working, .nan, 3600), (quiet, 3600, 0),
            (broken, 3600, 3600),
        ] {
            let player = try ProcessorHarness(.flat())
            RAProcessorRequireMuter(player.processor, muter.processor, age, signal)
            RAProcessorSetAudible(player.processor, true)
            XCTAssertEqual(player.play(constant), [Float](repeating: 0, count: 512))
            XCTAssertTrue(RAProcessorMuterLost(player.processor))
            XCTAssertTrue(RAProcessorIsSilent(player.processor))
        }
    }

    func testTimeLimits() {
        XCTAssertTrue(RAIsWithin(100, 110, 10))
        XCTAssertFalse(RAIsWithin(100, 111, 10))
        XCTAssertTrue(RAIsWithin(100, 99, 10))
        XCTAssertFalse(RAIsWithin(0, 5, 10))
        XCTAssertFalse(RAIsWithin(100, 100, 0))
    }

    // MARK: - Helpers

    private func sine(
        _ frequency: Double, amplitude: Double, count: Int, sampleRate: Double = 48_000
    ) -> [Float] {
        (0..<count).map {
            Float(amplitude * sin(2 * .pi * frequency * Double($0) / sampleRate))
        }
    }

    /// Amplitude of a sine, from its mean square over whole periods.
    private func amplitude(_ samples: ArraySlice<Float>) -> Double {
        sqrt(2 * samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count))
    }

    /// Checks the highest sample of every period of a sine.
    private func assertSteady(
        _ samples: [Float], amplitude: Float, period: Int, tolerance: Float, line: UInt = #line
    ) {
        for start in stride(from: 0, to: samples.count, by: period) {
            let peak = samples[start..<start + period].map(abs).max() ?? 0
            XCTAssertEqual(peak, amplitude, accuracy: amplitude * tolerance, line: line)
        }
    }

    private func largestStep(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }
}
