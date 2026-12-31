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
            // 12 dB in 300 ms is 0.000833 dB per frame.
            for (previous, next) in zip(output, output.dropFirst()) {
                XCTAssertEqual(20 * log10(Double(next / previous)), 0, accuracy: 0.00085)
            }
        }
    }

    /// The level drops before a boost arrives and rises only after it is gone.
    func testChangesKeepRoomForTheBoost() throws {
        let boost = try RAProgram([(1000, 12, 1)])
        for (first, second) in [(.flat(), boost), (boost, .flat())] as [(RAProgram, RAProgram)] {
            let harness = try ProcessorHarness(first)
            harness.start()
            harness.set(second)
            harness.play(sine(1000, amplitude: 0.98, count: 48_000))
            XCTAssertEqual(harness.stats.activeProgram, 2)
            XCTAssertEqual(harness.stats.limitedFrames, 0)
        }
    }

    func testLastRequestWins() throws {
        let harness = try ProcessorHarness(.flat())
        harness.start()
        let constant = [Float](repeating: 0.5, count: 512)
        XCTAssertEqual(harness.set(.flat(level: 0.9)), 2)
        harness.play(constant)
        // The first change is still in progress.
        XCTAssertEqual(harness.set(.flat(level: 0.2)), 3)
        XCTAssertEqual(harness.set(.flat(level: 0.4)), 4)
        var finished: [UInt64] = []
        for _ in 0..<200 {
            harness.play(constant)
            if finished.last != harness.stats.activeProgram {
                finished.append(harness.stats.activeProgram)
            }
        }
        XCTAssertEqual(finished, [1, 2, 4])
        XCTAssertEqual(harness.play(constant).last ?? 0, 0.2, accuracy: 1e-6)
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
        let harness = try ProcessorHarness(.flat())
        harness.start()
        harness.set(.flat(level: 0.9))
        harness.play([Float](repeating: 0.5, count: 512))
        for index in 0..<1000 {
            XCTAssertEqual(harness.set(.flat(level: 0.5)), UInt64(index) + 3)
        }
        RAProcessorSetAudible(harness.processor, false)
        // The harness releases the processor in the middle of the change.
    }

    func testRejectsInvalidPrograms() throws {
        let harness = try ProcessorHarness(.flat())
        var unstable = RAProgram.flat()
        unstable.filterCount = 1
        unstable.filters.0 = RAFilter(b0: 1, b1: 0, b2: 0, a1: 0, a2: 1)
        var infinite = unstable
        infinite.filters.0 = RAFilter(b0: .infinity, b1: 0, b2: 0, a1: 0, a2: 0)
        var tooLong = RAProgram.flat()
        tooLong.filterCount = UInt32(RA_MAXIMUM_FILTERS) + 1
        let invalid = [
            unstable, infinite, tooLong, .flat(level: 0), .flat(level: 1.1), .flat(level: .nan),
        ]
        for program in invalid {
            XCTAssertEqual(harness.set(program), 0)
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
        ]
        for (input, output) in cases {
            let harness = try ProcessorHarness(.flat())
            harness.start()
            let silence = output.map { [Float](repeating: 0, count: $0.samples.count) }
            XCTAssertEqual(harness.call(input, output: output), silence)
            XCTAssertTrue(RAProcessorStopRequested(harness.processor))
            XCTAssertEqual(harness.call(good), [[0, 0, 0, 0]])
            XCTAssertEqual(harness.stats.layoutFaults, 1)
        }
    }

    func testSilenceLeavesNoResidue() throws {
        let harness = try ProcessorHarness(RAProgram([(20, 24, 20)]))
        harness.start()
        harness.play(sine(20, amplitude: 1, count: 48_000))
        harness.play([Float](repeating: .leastNonzeroMagnitude, count: 48_000))
        // Long enough for the slowest filter to decay by 300 dB.
        harness.play([Float](repeating: 0, count: 48_000 * 60), bufferSize: 4096)
        XCTAssertEqual(
            harness.play([Float](repeating: 0, count: 512)), [Float](repeating: 0, count: 512)
        )
    }

    // MARK: - Muter

    func testPlaysOnlyWhileTheMuterWorks() throws {
        let constant = [Float](repeating: 0.5, count: 4800)
        // The limits are long, so that a slow test machine does not matter.
        let working = try ProcessorHarness(.flat())
        working.play(constant)
        let player = try ProcessorHarness(.flat())
        RAProcessorRequireMuter(player.processor, working.processor, 10, 10)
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
        RAProcessorRequireMuter(player.processor, idle.processor, 10, 10)
        RAProcessorSetAudible(player.processor, true)
        let constant = [Float](repeating: 0.5, count: 4800)
        XCTAssertEqual(player.play(constant), [Float](repeating: 0, count: 4800))
        // The loss is final.
        idle.play(constant)
        XCTAssertEqual(player.play(constant), [Float](repeating: 0, count: 4800))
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

    private func largestStep(_ samples: [Float]) -> Float {
        zip(samples, samples.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }
}
