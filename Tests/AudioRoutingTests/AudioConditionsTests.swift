@testable import AudioRouting
import XCTest

/// The kinds, owners and streams match what Core Audio reported in the M2 proofs. The names and
/// UIDs are invented.
final class AudioConditionsTests: XCTestCase {
    private static let halPlugIn = "com.apple.audio.example"

    private func device(
        _ name: String = "Device", kind: AudioDevice.Kind = .hardware,
        owner: String? = halPlugIn, inputStreams: Int = 0
    ) -> AudioDevice {
        AudioDevice(uid: name, name: name, kind: kind, owner: owner, inputStreams: inputStreams)
    }

    func testAcceptsAppleHardwareWithoutInputs() throws {
        for name in ["Speakers", "Wired headphones", "Wireless headphones"] {
            XCTAssertNoThrow(try device(name).validateAsOutput())
        }
    }

    func testRefusesOtherOutputsWithAReason() {
        let eqMac = "com.bitgapp.eqmac.driver"
        let cases: [(AudioDevice, UnsupportedOutput)] = [
            (device(kind: .virtual), .notPhysical(name: "Device")),
            (device(kind: .aggregate), .notPhysical(name: "Device")),
            (device(owner: eqMac), .notPhysical(name: "Device")),
            (device(owner: nil), .unknownOwner(name: "Device", owner: nil)),
            (device(owner: "example.driver"),
             .unknownOwner(name: "Device", owner: "example.driver")),
            (device(inputStreams: 1), .hasInputs(name: "Device")),
        ]
        for (device, reason) in cases {
            XCTAssertThrowsError(try device.validateAsOutput()) {
                XCTAssertEqual($0 as? UnsupportedOutput, reason)
            }
        }
    }

    func testStreamsNeedAnUnambiguousStereoPair() throws {
        func layout(_ input: [Int], _ output: [Int], isFloat: Bool = true) -> StreamLayout {
            StreamLayout(
                inputChannels: input, outputChannels: output, inputStreams: [.stereo(1)],
                outputStreams: [.stereo(2, isFloat32: isFloat)]
            )
        }
        let pair = try layout([2], [1, 1]).route()
        XCTAssertEqual([pair.outputLeft.buffer, pair.outputRight.buffer], [0, 1])
        let wide = try layout([1, 1], [6]).route()
        XCTAssertEqual([wide.outputLeft.channel, wide.outputRight.channel], [0, 1])
        XCTAssertEqual(wide.outputLeft.channelCount, 6)
        XCTAssertEqual(try layout([2], [2, 2, 1]).route().outputChannelCount, 5)
        for (input, output) in [([2, 1], [2]), ([1], [2]), ([2], [1]), ([], [2]), ([2], [])] {
            XCTAssertThrowsError(try layout(input, output).route()) {
                XCTAssertEqual(
                    $0 as? UnsupportedOutput,
                    .unexpectedStreams(inputChannels: input, outputChannels: output)
                )
            }
        }
        XCTAssertThrowsError(try layout([2], [2], isFloat: false).route()) {
            XCTAssertEqual($0 as? UnsupportedOutput, .unexpectedFormat)
        }
    }

    func testMicrophoneUse() {
        func isInUse(_ input: AudioProcess.Input, pid: Int32 = 2) -> Bool {
            let process = AudioProcess(pid: pid, input: input, isRunningOutput: false)
            return AudioSnapshot(output: nil, processes: [process], ownPID: 1).isMicrophoneInUse
        }
        XCTAssertTrue(isInUse(.running([device(inputStreams: 1)])))
        XCTAssertTrue(isInUse(.running([device(kind: .virtual), device(inputStreams: 1)])))
        // Unknown cases count as a microphone.
        XCTAssertTrue(isInUse(.running([nil])))
        XCTAssertTrue(isInUse(.running([])))
        XCTAssertTrue(isInUse(.running([device(kind: .aggregate)])))
        XCTAssertTrue(isInUse(.unreadable))
        XCTAssertFalse(isInUse(.idle))
        XCTAssertFalse(isInUse(.running([device(kind: .virtual)])))
        XCTAssertFalse(isInUse(.running([device(inputStreams: 1)]), pid: 1))
    }

    func testAssumptionsAreMarked() {
        func isFullyRead(_ input: AudioProcess.Input) -> Bool {
            AudioProcess(pid: 2, input: input, isRunningOutput: false).isFullyRead
        }
        XCTAssertTrue(isFullyRead(.idle))
        XCTAssertTrue(isFullyRead(.running([device()])))
        XCTAssertFalse(isFullyRead(.running([device(), nil])))
        XCTAssertFalse(isFullyRead(.unreadable))
    }

    func testOnlyOtherProcessesCountAsPlayback() {
        func snapshot(_ pid: Int32) -> AudioSnapshot {
            let process = AudioProcess(pid: pid, input: .idle, isRunningOutput: true)
            return AudioSnapshot(output: nil, processes: [process], ownPID: 1)
        }
        XCTAssertTrue(snapshot(2).isOtherOutputRunning)
        XCTAssertFalse(snapshot(1).isOtherOutputRunning)
    }

    func testEventsDescribeWhatChanged() {
        func snapshot(
            _ name: String? = "A", rate: Double = 48_000, microphone: Bool = false,
            playing: Bool = false, stream: AudioStream = .stereo(1)
        ) -> AudioSnapshot {
            AudioSnapshot(
                output: name.map {
                    .init(device: device($0), sampleRate: rate, channels: [2], streams: [stream])
                },
                isMicrophoneInUse: microphone, isOtherOutputRunning: playing
            )
        }
        let base = snapshot()
        XCTAssertEqual(base.events(since: base), [])
        XCTAssertEqual(snapshot("B").events(since: base), [.outputChanged])
        XCTAssertEqual(snapshot("B", rate: 44_100).events(since: base), [.outputChanged])
        XCTAssertEqual(snapshot(nil).events(since: base), [.outputChanged])
        XCTAssertEqual(snapshot(rate: 24_000).events(since: base), [.formatChanged])
        XCTAssertEqual(snapshot(stream: .stereo(2)).events(since: base), [.formatChanged])
        XCTAssertEqual(snapshot(playing: true).events(since: base), [.playbackStarted])
        XCTAssertEqual(base.events(since: snapshot(playing: true)), [.playbackStopped])
        XCTAssertEqual(base.events(since: snapshot(microphone: true)), [.microphoneStopped])
        // A call on wireless headphones.
        XCTAssertEqual(
            snapshot(rate: 24_000, microphone: true).events(since: base),
            [.formatChanged, .microphoneStarted]
        )
    }
}
