import CoreAudio
import RealtimeAudio
import SharedModels
import SonoraDSP
import XCTest

/// Calls the audio callback with synthetic buffers, without any audio device.
final class ProcessorHarness {
    enum Layout {
        /// Both channels alternate in one buffer.
        case interleaved
        /// Each channel has its own buffer.
        case separate
    }

    let processor: OpaquePointer
    let sampleRate: Double
    private let layout: Layout

    init(
        _ program: RAProgram, layout: Layout = .interleaved, sampleRate: Double = 48_000,
        unusedOutputs: [UInt32] = []
    ) throws {
        var program = program
        self.layout = layout
        self.sampleRate = sampleRate
        var route = Self.route(layout)
        route.outputBufferCount += UInt32(unusedOutputs.count)
        let outputs = (layout == .interleaved ? [2] : [1, 1]) + unusedOutputs
        processor = try XCTUnwrap(RAProcessorCreate(
            sampleRate, route, outputs, &program
        ))
    }

    deinit {
        RAProcessorDestroy(processor)
    }

    var stats: RAStats { RAProcessorReadStats(processor) }

    @discardableResult
    func set(_ program: RAProgram) -> UInt64 {
        var program = program
        return RAProcessorSetProgram(processor, &program)
    }

    /// Makes the processor audible and passes the start fade with silence.
    func start() {
        RAProcessorSetAudible(processor, true)
        play([Float](repeating: 0, count: Int(sampleRate / 10)))
    }

    /// The same signal in both channels. Returns the left one.
    @discardableResult
    func play(_ signal: [Float], bufferSize: Int = 512) -> [Float] {
        play(left: signal, right: signal, bufferSize: bufferSize).left
    }

    func play(
        left: [Float], right: [Float], bufferSize: Int = 512
    ) -> (left: [Float], right: [Float]) {
        var result: (left: [Float], right: [Float]) = ([], [])
        for start in stride(from: 0, to: left.count, by: bufferSize) {
            let range = start..<min(start + bufferSize, left.count)
            let output = call(arrange(Array(left[range]), Array(right[range])))
            switch layout {
            case .interleaved:
                result.left += stride(from: 0, to: output[0].count, by: 2).map { output[0][$0] }
                result.right += stride(from: 1, to: output[0].count, by: 2).map { output[0][$0] }
            case .separate:
                result.left += output[0]
                result.right += output[1]
            }
        }
        return result
    }

    /// Calls the callback once with any buffers, valid or not. The output has the layout and the
    /// size of `output`, or of `input` if it is nil. A sample position that is nil is marked as
    /// unknown.
    func call(
        _ input: [(channels: Int, samples: [Float])],
        output: [(channels: Int, samples: [Float])]? = nil,
        inputSample: Double? = nil, outputSample: Double? = nil
    ) -> [[Float]] {
        let inputList = Self.makeList(input)
        // Old data proves that the callback clears what it does not write.
        let outputList = Self.makeList((output ?? input).map {
            ($0.channels, [Float](repeating: 9, count: $0.samples.count))
        })
        defer {
            Self.free(inputList)
            Self.free(outputList)
        }
        var now = AudioTimeStamp()
        var inputTime = Self.time(inputSample)
        var outputTime = Self.time(outputSample)
        let status = RAProcessorIOProc(
            0, &now, inputList.unsafePointer, &inputTime, outputList.unsafeMutablePointer,
            &outputTime, UnsafeMutableRawPointer(processor)
        )
        XCTAssertEqual(status, noErr)
        return outputList.map { Array(UnsafeMutableBufferPointer<Float>($0)) }
    }

    private static func time(_ sample: Double?) -> AudioTimeStamp {
        var time = AudioTimeStamp()
        if let sample {
            time.mSampleTime = sample
            time.mFlags = .sampleTimeValid
        }
        return time
    }

    private func arrange(
        _ left: [Float], _ right: [Float]
    ) -> [(channels: Int, samples: [Float])] {
        switch layout {
        case .interleaved: [(2, zip(left, right).flatMap { [$0, $1] })]
        case .separate: [(1, left), (1, right)]
        }
    }

    static func route(_ layout: Layout) -> RARoute {
        let left: RAChannel
        let right: RAChannel
        let buffers: UInt32
        switch layout {
        case .interleaved:
            left = RAChannel(buffer: 0, channel: 0, channelCount: 2)
            right = RAChannel(buffer: 0, channel: 1, channelCount: 2)
            buffers = 1
        case .separate:
            left = RAChannel(buffer: 0, channel: 0, channelCount: 1)
            right = RAChannel(buffer: 1, channel: 0, channelCount: 1)
            buffers = 2
        }
        return RARoute(
            inputBufferCount: buffers, outputBufferCount: buffers,
            inputLeft: left, inputRight: right, outputLeft: left, outputRight: right
        )
    }

    private static func makeList(
        _ buffers: [(channels: Int, samples: [Float])]
    ) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: max(buffers.count, 1))
        list.count = buffers.count
        for (index, buffer) in buffers.enumerated() {
            let samples = UnsafeMutablePointer<Float>.allocate(capacity: buffer.samples.count)
            samples.initialize(from: buffer.samples, count: buffer.samples.count)
            list[index] = AudioBuffer(
                mNumberChannels: UInt32(buffer.channels),
                mDataByteSize: UInt32(buffer.samples.count * MemoryLayout<Float>.size),
                mData: UnsafeMutableRawPointer(samples)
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

/// What `SonoraDSP` designs for these bands. Preamp and gains are in dB.
func equalizerProgram(
    _ bands: [(frequency: Double, gain: Double, q: Double)],
    preamp: Double = 0,
    sampleRate: Double
) throws -> EqualizerProgram {
    try EqualizerProgram(
        preset: EqualizerPreset(
            name: "Test", preamp: preamp,
            bands: bands.map {
                try EqualizerBand(frequency: $0.frequency, gain: $0.gain, q: $0.q)
            }
        ),
        sampleRate: sampleRate
    )
}

extension RAProgram {
    /// The program for these bands. Preamp and gains are in dB.
    init(
        _ bands: [(frequency: Double, gain: Double, q: Double)],
        preamp: Double = 0,
        sampleRate: Double = 48_000
    ) throws {
        let design = try equalizerProgram(bands, preamp: preamp, sampleRate: sampleRate)
        self.init()
        self.preamp = try Decibels.toAmplitude(design.preamp)
        bandCount = UInt32(design.appliedBands.count)
        withUnsafeMutableBytes(of: &self.bands) { bytes in
            let slots = bytes.bindMemory(to: RABand.self)
            for (index, band) in design.appliedBands.enumerated() {
                slots[index] = RABand(frequency: band.frequency, gain: band.gain, q: band.q)
            }
        }
    }

    /// The bands of both programs, in that order, at full level.
    func followed(by other: RAProgram) -> RAProgram {
        var result = self
        result.preamp = 1
        result.bandCount += other.bandCount
        withUnsafeBytes(of: other.bands) { source in
            withUnsafeMutableBytes(of: &result.bands) { target in
                let start = Int(bandCount) * MemoryLayout<RABand>.stride
                let size = Int(other.bandCount) * MemoryLayout<RABand>.stride
                UnsafeMutableRawBufferPointer(rebasing: target[start..<start + size])
                    .copyMemory(from: UnsafeRawBufferPointer(rebasing: source[..<size]))
            }
        }
        return result
    }

    /// No filters, at a linear level.
    static func flat(level: Double = 1) -> RAProgram {
        var program = RAProgram()
        program.preamp = level
        return program
    }
}
