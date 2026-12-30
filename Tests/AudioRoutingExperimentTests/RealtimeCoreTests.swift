import CoreAudio
import RealtimeCore
import RoutingSupport
import XCTest

final class RealtimeCoreTests: XCTestCase {
    private static let interleaved = route(input: (0, 0, 0, 1), output: (0, 0, 0, 1))
    private let stereo: [Float] = [0.5, -0.25, 0.1, 0.2, -1, 1]

    func testPassThroughKeepsSamples() throws {
        let harness = try Harness(Self.interleaved)
        SRCoreSetMode(harness.core, .play, 1)
        XCTAssertEqual(harness.process(input: [.init(2, stereo)]), [stereo])
        let peaks = SRCoreTakePeaks(harness.core)
        XCTAssertEqual(peaks.input, 1)
        XCTAssertEqual(peaks.output, 1)
        XCTAssertEqual(SRCoreTakePeaks(harness.core).input, 0)
    }

    func testAttenuationScalesSamples() throws {
        let harness = try Harness(Self.interleaved)
        SRCoreSetMode(harness.core, .play, 0.1)
        let output = harness.process(input: [.init(2, stereo)])[0]
        for (played, captured) in zip(output, stereo) {
            XCTAssertEqual(played, captured * 0.1, accuracy: 1e-7)
        }
    }

    func testGainNeverRaisesTheLevel() throws {
        let harness = try Harness(Self.interleaved)
        SRCoreSetMode(harness.core, .play, 4)
        XCTAssertEqual(harness.process(input: [.init(2, stereo)]), [stereo])
        for gain in [-1, Float.nan] {
            SRCoreSetMode(harness.core, .play, gain)
            XCTAssertEqual(harness.process(input: [.init(2, stereo)])[0].map(abs), silence(6))
        }
    }

    func testStartsSilentAndClearsOldOutput() throws {
        let harness = try Harness(Self.interleaved)
        XCTAssertEqual(harness.process(input: [.init(2, stereo)])[0].map(abs), silence(6))
        XCTAssertEqual(SRCoreTakePeaks(harness.core).input, 1)
    }

    func testSeparateChannelBuffersMatchInterleaved() throws {
        let harness = try Harness(Self.route(input: (0, 0, 1, 0), output: (0, 0, 1, 0)))
        SRCoreSetMode(harness.core, .play, 1)
        let output = harness.process(
            input: [.init(1, [0.5, 0.1, -1]), .init(1, [-0.25, 0.2, 1])],
            outputChannels: [1, 1]
        )
        XCTAssertEqual(output, [[0.5, 0.1, -1], [-0.25, 0.2, 1]])
    }

    func testIgnoresOtherInputStreams() throws {
        let harness = try Harness(Self.route(input: (1, 0, 1, 1), output: (0, 0, 0, 1)))
        SRCoreSetMode(harness.core, .play, 1)
        let microphone = Buffer(1, [0.9, 0.9, 0.9])
        XCTAssertEqual(harness.process(input: [microphone, .init(2, stereo)]), [stereo])
    }

    func testDisabledUnrelatedStreamIsNotRead() throws {
        let harness = try Harness(Self.route(input: (1, 0, 1, 1), output: (0, 0, 0, 1)))
        SRCoreSetMode(harness.core, .play, 1)
        let disabled = Buffer(1, [0, 0, 0], isDisabled: true)
        XCTAssertEqual(harness.process(input: [disabled, .init(2, stereo)]), [stereo])
        XCTAssertFalse(SRCoreStopRequested(harness.core))
    }

    func testExtraOutputChannelsStaySilent() throws {
        let harness = try Harness(
            Self.route(input: (0, 0, 0, 1), output: (0, 0, 0, 1), outputChannels: 4)
        )
        SRCoreSetMode(harness.core, .play, 1)
        let output = harness.process(input: [.init(2, [0.5, 0.25])], outputChannels: [4])
        XCTAssertEqual(output, [[0.5, 0.25, 0, 0]])
    }

    func testLayoutFaultsGiveSilenceAndRequestStop() throws {
        let faults: [[Buffer]] = [
            [],
            [.init(2, stereo, isDisabled: true)],
            [.init(1, [0.5, 0.5, 0.5])],
            [.init(2, [0.5, 0.5])],
            // A stream that appeared after the layout was approved.
            [.init(2, stereo), .init(2, stereo)],
        ]
        for input in faults {
            let harness = try Harness(Self.interleaved)
            SRCoreSetMode(harness.core, .play, 1)
            XCTAssertEqual(harness.process(input: input, frames: 3), [silence(6)])
            XCTAssertEqual(SRCoreReadStats(harness.core).layoutFaults, 1)
            XCTAssertTrue(SRCoreStopRequested(harness.core))
            XCTAssertEqual(harness.process(input: [.init(2, stereo)]), [silence(6)])
        }
    }

    func testLimitsPlaybackToFullScale() throws {
        let harness = try Harness(Self.interleaved)
        SRCoreSetMode(harness.core, .play, 1)
        let loud: [Float] = [100, -100, .greatestFiniteMagnitude, 1]
        XCTAssertEqual(harness.process(input: [.init(2, loud)]), [[1, -1, 1, 1]])
        XCTAssertEqual(SRCoreReadStats(harness.core).clippedSamples, 3)
    }

    func testReplacesNonFiniteSamples() throws {
        let harness = try Harness(Self.interleaved)
        SRCoreSetMode(harness.core, .play, 1)
        let output = harness.process(input: [.init(2, [.nan, 0.5, .infinity, -.infinity])])
        XCTAssertEqual(output, [[0, 0.5, 0, 0]])
        XCTAssertEqual(SRCoreReadStats(harness.core).nonFiniteSamples, 3)
    }

    func testCountsInputAndOutputGapsSeparately() throws {
        let harness = try Harness(Self.interleaved)
        let block = [Buffer(2, stereo)]
        _ = harness.process(input: block, inputTime: 0, outputTime: 100)
        _ = harness.process(input: block, inputTime: 3, outputTime: 103)
        XCTAssertEqual(SRCoreReadStats(harness.core).inputDiscontinuities, 0)
        _ = harness.process(input: block, inputTime: 9, outputTime: 106)
        let stats = SRCoreReadStats(harness.core)
        XCTAssertEqual(stats.inputDiscontinuities, 1)
        XCTAssertEqual(stats.outputDiscontinuities, 0)
        XCTAssertEqual(stats.callbacks, 3)
        XCTAssertEqual(stats.frames, 9)
    }

    func testRecordsFirstSignalAndFirstOutputOnce() throws {
        let harness = try Harness(Self.interleaved)
        let block = [Buffer(2, stereo)]
        XCTAssertEqual(SRCoreReadStats(harness.core).firstCallbackTicks, 0)
        _ = harness.process(input: [.init(2, silence(6))])
        let quiet = SRCoreReadStats(harness.core)
        XCTAssertGreaterThan(quiet.firstCallbackTicks, 0)
        XCTAssertEqual(quiet.firstSignalTicks, 0)

        _ = harness.process(input: block)
        let signal = SRCoreReadStats(harness.core)
        XCTAssertGreaterThan(signal.firstSignalTicks, 0)
        XCTAssertEqual(signal.firstOutputTicks, 0)

        SRCoreSetMode(harness.core, .play, 1)
        _ = harness.process(input: block)
        _ = harness.process(input: block)
        let output = SRCoreReadStats(harness.core)
        XCTAssertEqual(output.firstCallbackTicks, quiet.firstCallbackTicks)
        XCTAssertEqual(output.firstSignalTicks, signal.firstSignalTicks)
        XCTAssertGreaterThanOrEqual(output.firstOutputTicks, signal.firstSignalTicks)
        _ = harness.process(input: block)
        XCTAssertEqual(
            SRCoreReadStats(harness.core).firstOutputTicks, output.firstOutputTicks
        )
    }

    func testMuterStopsCountingAfterItsMaximumAge() {
        XCTAssertTrue(SRMuterIsRunning(100, 110, 10))
        XCTAssertFalse(SRMuterIsRunning(100, 111, 10))
        XCTAssertTrue(SRMuterIsRunning(100, 90, 10), "Its thread can read a later time")
        XCTAssertFalse(SRMuterIsRunning(0, 5, 10), "It never ran")
        XCTAssertFalse(SRMuterIsRunning(100, 100, 0))
    }

    func testPlaybackDoesNotResumeAfterLosingTheMuter() throws {
        let block = [Buffer(2, stereo)]
        let player = try Harness(Self.interleaved)
        let muter = try Harness(Self.interleaved)
        SRCoreRequireMuter(player.core, muter.core, 10, 10)
        _ = muter.process(input: block)
        SRCoreSetMode(player.core, .play, 1)
        _ = player.process(input: block)
        XCTAssertGreaterThan(SRCoreTakePeaks(player.core).output, 0)
        XCTAssertFalse(SRCoreMuterLost(player.core))

        SRCoreRequireMuter(player.core, muter.core, 0, 10)
        _ = player.process(input: block)
        XCTAssertEqual(SRCoreTakePeaks(player.core).output, 0)
        XCTAssertTrue(SRCoreMuterLost(player.core))

        SRCoreRequireMuter(player.core, muter.core, 10, 10)
        _ = muter.process(input: block)
        _ = player.process(input: block)
        XCTAssertEqual(SRCoreTakePeaks(player.core).output, 0)
    }

    func testStaysSilentWithoutAUsableMuter() throws {
        let block = [Buffer(2, stereo)]
        for age in [0, -1, Double.nan] {
            let player = try Harness(Self.interleaved)
            let muter = try Harness(Self.interleaved)
            _ = muter.process(input: block)
            SRCoreRequireMuter(player.core, muter.core, age, 10)
            SRCoreSetMode(player.core, .play, 1)
            _ = player.process(input: block)
            XCTAssertEqual(SRCoreTakePeaks(player.core).output, 0)
        }
        // This muter never ran.
        let player = try Harness(Self.interleaved)
        let muter = try Harness(Self.interleaved)
        SRCoreRequireMuter(player.core, muter.core, 10, 10)
        SRCoreSetMode(player.core, .play, 1)
        _ = player.process(input: block)
        XCTAssertEqual(SRCoreTakePeaks(player.core).output, 0)
    }

    func testPlaysBeforeTheMuterHasSignalOnlyWithinTheLimit() throws {
        for (limit, isAudible) in [(10.0, true), (0, false)] {
            let player = try Harness(Self.interleaved)
            let muter = try Harness(Self.interleaved)
            _ = muter.process(input: [Buffer(2, silence(6))])
            SRCoreRequireMuter(player.core, muter.core, 10, limit)
            SRCoreSetMode(player.core, .play, 1)
            _ = player.process(input: [Buffer(2, stereo)])
            XCTAssertEqual(SRCoreTakePeaks(player.core).output > 0, isAudible)
            XCTAssertEqual(SRCoreMuterLost(player.core), !isAudible)

            // Late signal must not restart playback.
            _ = muter.process(input: [Buffer(2, stereo)])
            _ = player.process(input: [Buffer(2, stereo)])
            XCTAssertEqual(SRCoreTakePeaks(player.core).output > 0, isAudible)
        }
    }

    func testSignalAfterTheLimitDoesNotAllowPlayback() throws {
        let player = try Harness(Self.interleaved)
        let muter = try Harness(Self.interleaved)
        _ = muter.process(input: [Buffer(2, silence(6))])
        _ = muter.process(input: [Buffer(2, stereo)])
        XCTAssertGreaterThan(SRCoreReadStats(muter.core).firstSignalTicks, 0)
        SRCoreRequireMuter(player.core, muter.core, 10, 0)
        SRCoreSetMode(player.core, .play, 1)
        _ = player.process(input: [Buffer(2, stereo)])
        XCTAssertEqual(SRCoreTakePeaks(player.core).output, 0)
        XCTAssertTrue(SRCoreMuterLost(player.core))
    }

    func testLayoutFaultInTheMuterStopsPlayback() throws {
        let player = try Harness(Self.interleaved)
        let muter = try Harness(Self.interleaved)
        _ = muter.process(input: [])
        XCTAssertTrue(SRCoreStopRequested(muter.core))
        SRCoreRequireMuter(player.core, muter.core, 10, 10)
        SRCoreSetMode(player.core, .play, 1)
        _ = player.process(input: [Buffer(2, stereo)])
        XCTAssertEqual(SRCoreTakePeaks(player.core).output, 0)
    }

    func testMissingTimestampsCountAsGaps() throws {
        let harness = try Harness(Self.interleaved)
        _ = harness.process(input: [.init(2, stereo)], inputTime: nil)
        let stats = SRCoreReadStats(harness.core)
        XCTAssertEqual(stats.inputDiscontinuities, 1)
        XCTAssertEqual(stats.outputDiscontinuities, 0)
    }

    func testMarkerIsPlayedAloneAndDetectedOnlyWhenCaptured() throws {
        let emitter = try Harness(Self.interleaved)
        SRCoreSetMode(emitter.core, .marker, 0)
        let frames = 9_600
        let loudInput = [Float](repeating: 0.5, count: frames * 2)
        let marker = emitter.process(input: [.init(2, loudInput)])[0]
        XCTAssertEqual(
            SRCoreTakePeaks(emitter.core).output, SRMarkerAmplitude, accuracy: 1e-4
        )

        let listener = try Harness(Self.interleaved)
        _ = listener.process(input: [.init(2, marker)])
        XCTAssertEqual(
            SRCoreTakePeaks(listener.core).markerInInput, SRMarkerAmplitude, accuracy: 1e-3
        )
        _ = listener.process(input: [.init(2, silence(frames * 2))])
        XCTAssertEqual(SRCoreTakePeaks(listener.core).markerInInput, 0, accuracy: 1e-6)
    }

    func testMarkerDetectionIgnoresOtherTones() throws {
        let harness = try Harness(Self.interleaved)
        let music = (0..<9_600).flatMap { frame -> [Float] in
            let time = 2 * Double.pi * Double(frame) / 48_000
            let sample = Float(0.1 * sin(220 * time) + 0.1 * sin(440 * time) + 0.1 * sin(3_000 * time))
            return [sample, sample]
        }
        _ = harness.process(input: [.init(2, music)])
        let peaks = SRCoreTakePeaks(harness.core)
        XCTAssertGreaterThan(peaks.input, 0.1)
        XCTAssertLessThan(peaks.markerInInput, SelfCaptureCheck.signalThreshold)
    }

    func testRejectsUnusableSampleRates() {
        for rate in [0, -48_000, 2_000, Double.nan, .infinity] {
            XCTAssertNil(SRCoreCreate(rate, Self.interleaved))
        }
    }

    private func silence(_ count: Int) -> [Float] {
        [Float](repeating: 0, count: count)
    }

    private static func route(
        input: (UInt32, UInt32, UInt32, UInt32),
        output: (UInt32, UInt32, UInt32, UInt32),
        outputChannels: UInt32? = nil
    ) -> SRRoute {
        func channel(_ buffer: UInt32, _ channel: UInt32, of count: UInt32) -> SRChannel {
            SRChannel(buffer: buffer, channel: channel, channelCount: count)
        }
        let outputCount = outputChannels ?? output.3 + 1
        return SRRoute(
            inputBufferCount: input.2 + 1, outputBufferCount: output.2 + 1,
            inputLeft: channel(input.0, input.1, of: input.3 + 1),
            inputRight: channel(input.2, input.3, of: input.3 + 1),
            outputLeft: channel(output.0, output.1, of: outputCount),
            outputRight: channel(output.2, output.3, of: outputCount)
        )
    }
}

private struct Buffer {
    let channels: Int
    let samples: [Float]
    let isDisabled: Bool

    init(_ channels: Int, _ samples: [Float], isDisabled: Bool = false) {
        self.channels = channels
        self.samples = samples
        self.isDisabled = isDisabled
    }
}

/// Calls the callback with synthetic buffers, without an audio device.
private final class Harness {
    let core: OpaquePointer

    init(_ route: SRRoute) throws {
        core = try XCTUnwrap(SRCoreCreate(48_000, route))
    }

    deinit {
        SRCoreDestroy(core)
    }

    func process(
        input: [Buffer],
        outputChannels: [Int] = [2],
        frames: Int? = nil,
        inputTime: Double? = 0,
        outputTime: Double = 0
    ) -> [[Float]] {
        let frameCount = frames ?? input.last.map { $0.samples.count / $0.channels } ?? 0
        let inputList = Self.makeList(input)
        // Old data proves that the callback clears what it does not write.
        let outputList = Self.makeList(outputChannels.map {
            Buffer($0, [Float](repeating: 9, count: $0 * frameCount))
        })
        defer {
            Self.free(inputList)
            Self.free(outputList)
        }
        var now = AudioTimeStamp()
        var inputStamp = Self.stamp(inputTime)
        var outputStamp = Self.stamp(outputTime)
        let status = SRCoreIOProc(
            0, &now, inputList.unsafePointer, &inputStamp,
            outputList.unsafeMutablePointer, &outputStamp, UnsafeMutableRawPointer(core)
        )
        XCTAssertEqual(status, noErr)
        return outputList.map { buffer in
            Array(UnsafeMutableBufferPointer<Float>(buffer))
        }
    }

    private static func stamp(_ sampleTime: Double?) -> AudioTimeStamp {
        var stamp = AudioTimeStamp()
        guard let sampleTime else { return stamp }
        stamp.mSampleTime = sampleTime
        stamp.mFlags = .sampleTimeValid
        return stamp
    }

    private static func makeList(_ buffers: [Buffer]) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: max(buffers.count, 1))
        list.count = buffers.count
        for (index, buffer) in buffers.enumerated() {
            var data: UnsafeMutableRawPointer?
            if !buffer.isDisabled {
                let samples = UnsafeMutablePointer<Float>.allocate(capacity: buffer.samples.count)
                samples.initialize(from: buffer.samples, count: buffer.samples.count)
                data = UnsafeMutableRawPointer(samples)
            }
            list[index] = AudioBuffer(
                mNumberChannels: UInt32(buffer.channels),
                mDataByteSize: UInt32(buffer.samples.count * MemoryLayout<Float>.size),
                mData: data
            )
        }
        return list
    }

    private static func free(_ list: UnsafeMutableAudioBufferListPointer) {
        for buffer in list {
            buffer.mData?.assumingMemoryBound(to: Float.self).deallocate()
        }
        list.unsafeMutablePointer.deallocate()
    }
}
