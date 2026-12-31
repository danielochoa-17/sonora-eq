import Foundation
import RealtimeAudio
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
            // A quarter of a period later, the crossfade starts at a peak, where a jump is largest.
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
            XCTAssertEqual(sample, Float(0.5 * boost.preamp), accuracy: 1e-5)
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
            // The change is spread evenly over 300 ms, or 14,400 frames.
            let step = Float(0.5 * (1 - quiet) / 14_400)
            XCTAssertLessThan(largestStep(output), step * 1.01)
        }
    }

    /// The boosted sine has the same level before and after, so nothing should be heard.
    func testChangeToABoostHasNoDip() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        harness.set(try RAProgram([(1000, 12, 1)]))
        let output = harness.play(sine(1000, amplitude: 0.5, count: 48_000))
        XCTAssertEqual(harness.stats.activeProgram, 2)
        assertSteady(output, amplitude: 0.5, period: 48, tolerance: 0.001)
    }

    /// The new filter needs about 6 s to settle, so a short preparation would lose the bass.
    func testChangeBetweenNarrowFiltersHasNoDip() throws {
        let rate = 8000.0
        let narrow = try RAProgram([(20, 24, 20)], sampleRate: rate)
        let harness = try ProcessorHarness(narrow, sampleRate: rate)
        harness.start()
        let input = sine(20, amplitude: 0.5, count: 80_000, sampleRate: rate)
        harness.play(input)
        harness.set(try RAProgram([(20, 24, 19.99)], sampleRate: rate))
        let output = harness.play(input)
        XCTAssertEqual(harness.stats.activeProgram, 2)
        assertSteady(output, amplitude: 0.5, period: 400, tolerance: 0.01)
    }

    /// These two presets shift a 1 kHz tone in opposite directions, so it dips while they mix.
    func testChangeBetweenCommonBoostsHasASmallDip() throws {
        let harness = try ProcessorHarness(RAProgram([(500, 6, 1)]))
        harness.start()
        let input = sine(1000, amplitude: 0.5, count: 48_000)
        let before = amplitude(harness.play(input).suffix(4800))
        harness.set(try RAProgram([(2000, 6, 1)]))
        let output = harness.play(input)
        XCTAssertEqual(harness.stats.activeProgram, 2)
        assertSteady(output, amplitude: Float(before), period: 48, tolerance: 0.07)
    }

    /// Reversing these ten bands turns the phase of 700 Hz around, so a direct mix loses 27 dB.
    func testReversingACommonPresetDoesNotLoseATone() throws {
        let frequencies = [31, 63, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000.0]
        let bands = frequencies.map { (frequency: $0, gain: $0 <= 500 ? 6.0 : -6, q: 1.0) }
        let input = sine(700, amplitude: 0.5, count: 48_000)
        let harness = try ProcessorHarness(RAProgram(bands))
        harness.start()
        let before = amplitude(harness.play(input).suffix(4800))
        harness.set(try RAProgram(bands.map { ($0.frequency, -$0.gain, $0.q) }))
        let output = harness.play(input)
        XCTAssertEqual(harness.stats.activeProgram, 2)
        let after = amplitude(output.suffix(4800))
        for start in stride(from: 0, to: output.count, by: 480) {
            // Seven periods of the tone.
            let level = amplitude(output[start..<start + 480])
            XCTAssertGreaterThan(20 * log10(level / min(before, after)), -3.5)
        }
        // A sine moves by at most its amplitude times its angle per sample. Mixing adds little.
        let highest = Double(output.map(abs).max() ?? .infinity)
        XCTAssertLessThan(
            Double(largestStep(output)), highest * 2 * .pi * 700 / 48_000 * 1.05
        )
    }

    /// This filter needs almost two minutes of audio to settle.
    func testVerySlowProgramIsHeardOnlyWhenSettled() throws {
        let rate = 8000.0
        let harness = try ProcessorHarness(.flat(), sampleRate: rate)
        harness.start()
        harness.set(try RAProgram([(3999, 24, 20)], sampleRate: rate))
        // One second holds a whole number of periods.
        let second = sine(3999, amplitude: 0.5, count: 8000, sampleRate: rate)
        for _ in 0..<150 where harness.stats.activeProgram == 1 {
            harness.play(second, bufferSize: 4000)
        }
        XCTAssertEqual(harness.stats.activeProgram, 2)
        XCTAssertEqual(amplitude(harness.play(second)[...]), 0.5, accuracy: 0.01)
    }

    func testVerySlowProgramGivesWayToANewerOne() throws {
        let rate = 8000.0
        let harness = try ProcessorHarness(.flat(), sampleRate: rate)
        harness.start()
        harness.set(try RAProgram([(3999, 24, 20)], sampleRate: rate))
        harness.play([Float](repeating: 0.5, count: 512))
        harness.set(.flat(level: 0.5))
        harness.play([Float](repeating: 0.5, count: 8000))
        XCTAssertEqual(harness.stats.activeProgram, 3)
    }

    func testLastRequestWins() throws {
        // The preparation takes 4800 frames and the crossfade 14,400.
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

    func testRejectsInvalidPrograms() throws {
        let harness = try ProcessorHarness(.flat())
        var unstable = RAProgram.flat()
        unstable.filterCount = 1
        unstable.filters.0 = RAFilter(b0: 1, b1: 0, b2: 0, a1: 0, a2: 1)
        var infinite = unstable
        infinite.filters.0 = RAFilter(b0: .infinity, b1: 0, b2: 0, a1: 0, a2: 0)
        var huge = unstable
        huge.filters.0 = RAFilter(b0: .greatestFiniteMagnitude, b1: 0, b2: 0, a1: 0, a2: 0)
        var tooLong = RAProgram.flat()
        tooLong.filterCount = UInt32(RA_MAXIMUM_FILTERS) + 1
        let invalid = [
            unstable, infinite, huge, tooLong,
            .flat(level: 0), .flat(level: 1.1), .flat(level: .nan),
        ]
        for program in invalid {
            XCTAssertEqual(harness.set(program), 0)
        }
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
                    inputBufferCount: 1, outputBufferCount: 1, inputLeft: left, inputRight: input,
                    outputLeft: left, outputRight: output
                )
                XCTAssertNil(RAProcessorCreate(48_000, route, &program))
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

    func testStopsWhenTheMuterIsTooOldOrBroken() throws {
        let constant = [Float](repeating: 0.5, count: 512)
        let working = try ProcessorHarness(.flat())
        working.play(constant)
        let quiet = try ProcessorHarness(.flat())
        quiet.play([Float](repeating: 0, count: 512))
        let broken = try ProcessorHarness(.flat())
        _ = broken.call([])
        XCTAssertEqual(broken.stats.firstCallbackTicks, 0)
        // A limit of 0 has always passed.
        for (muter, age, signal) in [
            (working, 0.0, 3600.0), (working, 3600, 0), (working, .nan, 3600), (quiet, 3600, 0),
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
