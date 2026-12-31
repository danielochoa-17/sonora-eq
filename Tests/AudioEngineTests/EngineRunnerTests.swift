@testable import AudioEngine
@testable import AudioRouting
import RealtimeAudio
import SharedModels
import SonoraDSP
import XCTest

final class EngineRunnerTests: XCTestCase {
    func testEqualizesWithAProgramForTheRateOfTheOutput() throws {
        let mac = FakeMac(.make(rate: 44_100))
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        XCTAssertEqual(mac.log, ["open A 44100", "mute", "play"])
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
        XCTAssertEqual(mac.program?.bandCount, 1)

        mac.conditions = .make("B", rate: 96_000)
        runner.update(mac.conditions)
        XCTAssertEqual(mac.log.last, "release")
        mac.pass(1.8, runner)
        XCTAssertEqual(mac.log.suffix(3), ["open B 96000", "mute", "play"])
    }

    func testPresetChangesApplyNowOrAtTheNextStart() throws {
        let mac = FakeMac(.make(playing: false))
        let runner = try mac.makeRunner()
        var settings = runner.settings
        settings.mode = .off
        try runner.apply(settings)
        XCTAssertEqual(mac.log, [])

        mac.conditions = .make()
        runner.update(mac.conditions)
        // Off keeps the level of the preset, without its filters.
        XCTAssertEqual(mac.program?.bandCount, 0)
        let level = try XCTUnwrap(mac.program?.preamp)
        XCTAssertLessThan(level, 0.6)
        settings.mode = .on
        try runner.apply(settings)
        XCTAssertEqual(mac.log, ["open A 48000", "program"])
        XCTAssertEqual(mac.program?.bandCount, 1)
        XCTAssertEqual(mac.program?.preamp, level)
        XCTAssertEqual(mac.reports.last?.isEqualizerOn, true)
    }

    func testReportsBandsThatTheRateCannotApply() throws {
        let mac = FakeMac(.make(rate: 16_000))
        let high = try EqualizerBand(frequency: 12_000, gain: 3, q: 1)
        let runner = try mac.makeRunner(bands: [high])
        mac.pass(1.5, runner)
        XCTAssertEqual(mac.reports.last?.skippedBands, [high])
        mac.conditions = .make("B")
        runner.update(mac.conditions)
        mac.pass(0.7, runner)
        XCTAssertEqual(mac.reports.last?.skippedBands, [])
    }

    /// The notification of a change can arrive after the change.
    func testChangeSeenWhileOpeningCancelsAndFollowsTheNewConditions() throws {
        for change in [AudioSnapshot.make("B"), .make(microphone: true)] {
            let mac = FakeMac(.make())
            let runner = try mac.makeRunner()
            mac.conditions = change
            mac.pass(0.1, runner)
            XCTAssertEqual(mac.log, ["open A 48000", "cancel"])
            mac.pass(1, runner)
            if change.isMicrophoneInUse {
                XCTAssertEqual(mac.log.count, 2)
                XCTAssertEqual(mac.reports.last?.status, .steppedAside)
            } else {
                XCTAssertEqual(mac.log.last, "open B 48000")
            }
        }
    }

    func testChangeSeenWhileMutingReleases() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.conditionsAtMuting = [.make(microphone: true)]
        mac.pass(3, runner)
        XCTAssertEqual(mac.log, ["open A 48000", "cancel", "release"])
        XCTAssertEqual(mac.reports.last?.status, .steppedAside)
    }

    func testStopRequestCancelsAnOpeningSession() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.isStopRequested = true
        mac.pass(0.1, runner)
        XCTAssertEqual(mac.log, ["open A 48000", "cancel"])
        runner.stop()
        XCTAssertEqual(runner.ending, .requested)
        XCTAssertEqual(mac.reports.last?.status, .stopped(.requested))
        mac.pass(5, runner)
        XCTAssertEqual(mac.log.count, 2)
    }

    func testChangedStreamsRebuildTheSession() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        mac.keepsLayout = false
        mac.pass(1.1, runner)
        XCTAssertEqual(mac.log.last, "release")
        XCTAssertNotNil(mac.reports.last?.lastProblem)
        mac.keepsLayout = true
        mac.pass(2, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    func testFailedReleaseEndsTheEngine() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        mac.failsToRelease = true
        runner.wake()
        XCTAssertEqual(runner.ending, .releaseFailed)
        XCTAssertEqual(mac.reports.last?.status, .stopped(.releaseFailed))
        XCTAssertEqual(mac.reports.last?.lastProblem?.contains("tap"), true)
        mac.pass(100, runner)
        XCTAssertEqual(mac.log.last, "release")
    }

    /// The microphone stops before the observer reads it, so no notification follows.
    func testRecoversFromAMicrophoneThatOnlyTheOpeningSaw() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.conditions = .make(microphone: true)
        mac.pass(0.1, runner)
        XCTAssertEqual(mac.log, ["open A 48000", "cancel"])
        mac.conditions = .make()
        mac.pass(2.5, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    /// The refresh after a wake sees the microphone, but the observer never does.
    func testRecoversFromAMicrophoneThatOnlyTheRefreshSaw() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        runner.wake()
        mac.conditions = .make(microphone: true)
        mac.pass(1, runner)
        XCTAssertEqual(mac.reports.last?.status, .steppedAside)
        mac.conditions = .make()
        mac.pass(2.5, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    func testPlaybackThatStopsWhileMutingIsNotAFailure() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.conditionsAtMuting = [AudioSnapshot](repeating: .make(playing: false), count: 4)
        for _ in 0..<4 {
            mac.conditions = .make()
            mac.pass(4, runner)
            XCTAssertEqual(mac.reports.last?.status, .checking(.waitingForPlayback))
        }
        XCTAssertEqual(mac.log.filter { $0 == "cancel" }.count, 4)
        XCTAssertFalse(mac.log.contains("mute"))
    }

    /// The change cancels the action and also arrives as new conditions.
    func testChangeOfRateWhileMutingIsOneFailure() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.conditionsAtMuting = [.make(rate: 44_100), .make()]
        mac.pass(8, runner)
        XCTAssertEqual(mac.log.filter { $0 == "cancel" }.count, 2)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    /// The observer could hang in Core Audio, so nothing reports the call.
    func testStepsAsideWithoutTheObserver() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(5, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
        mac.conditions = .make(microphone: true)
        mac.pass(2, runner)
        XCTAssertEqual(mac.reports.last?.status, .steppedAside)
        runner.update(mac.conditions)
        mac.pass(5, runner)
        mac.conditions = .make()
        mac.pass(4, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    func testChangeJustBeforePlaybackPreventsIt() throws {
        for change in [AudioSnapshot.make("B"), .make(microphone: true), nil] {
            let mac = FakeMac(.make())
            let runner = try mac.makeRunner()
            mac.onLayoutCheck = { [unowned mac] in
                guard mac.log.last == "mute" else { return }
                if let change { mac.conditions = change } else { mac.failsToRead = true }
            }
            for _ in 0..<30 where !mac.log.contains("mute") { mac.pass(0.1, runner) }
            mac.pass(1.2, runner)
            XCTAssertEqual(Array(mac.log.prefix(3)), ["open A 48000", "mute", "release"])
        }
    }

    func testStopRequestDuringTheLastCheckPreventsPlayback() throws {
        // During the check of the streams, and just before playing.
        for isLate in [false, true] {
            let mac = FakeMac(.make())
            let runner = try mac.makeRunner()
            let request = { [unowned mac] in mac.isStopRequested = mac.log.last == "mute" }
            if isLate { mac.onPlay = request } else { mac.onLayoutCheck = request }
            mac.pass(2, runner)
            XCTAssertEqual(mac.log.last, "mute")
            runner.stop()
            XCTAssertEqual(mac.log, ["open A 48000", "mute", "release"])
        }
    }

    /// No report may show the new output as if it were already equalized.
    func testNewOutputIsNeverReportedAsEqualized() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(2, runner)
        let earlier = mac.reports.count
        mac.conditions = .make("B")
        runner.update(mac.conditions)
        XCTAssertEqual(mac.reports.dropFirst(earlier).map(\.status), [.checking(.settling)])
    }

    func testDeviceThatChangesItselfWhileOpeningIsAFailure() throws {
        let mac = FakeMac(.make())
        mac.changesWhileOpening = true
        let runner = try mac.makeRunner()
        mac.pass(10, runner)
        XCTAssertEqual(mac.log.filter { $0.hasPrefix("open") }.count, 3)
        XCTAssertEqual(mac.reports.last?.status, .unchanged(.keepsFailing(retries: true)))
    }

    func testChecksTheStreamsBeforePlaying() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        for _ in 0..<30 where mac.log.last != "mute" { mac.pass(0.1, runner) }
        XCTAssertEqual(mac.log.last, "mute")
        // The first check passes, but the second tap does not run yet.
        mac.isMuterRunning = false
        mac.pass(0.1, runner)
        mac.isMuterRunning = true
        mac.keepsLayout = false
        mac.pass(0.1, runner)
        XCTAssertEqual(mac.log.suffix(2), ["mute", "release"])
    }

    func testFailedReadingAfterAWakeIsRepeated() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        mac.failsToRead = true
        runner.wake()
        mac.pass(3, runner)
        XCTAssertEqual(mac.log.last, "release")
        XCTAssertNotNil(mac.reports.last?.lastProblem)
        mac.failsToRead = false
        mac.pass(3, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    func testFailedReadingsEndTheSessionAndAreRepeated() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        mac.failsToRead = true
        runner.reportFailedReading(CoreAudioError(operation: "Reading", status: -1))
        mac.pass(1.2, runner)
        XCTAssertEqual(mac.log.last, "release")
        mac.failsToRead = false
        mac.pass(2.5, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    func testEachActionFeedsTheWatchdog() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        var earlier = mac.progress
        runner.wake()
        XCTAssertEqual(mac.progress, earlier + 1)

        // A slow check can come just before a slow release.
        mac.pass(2, runner)
        mac.keepsLayout = false
        for _ in 0..<20 where mac.log.last != "release" {
            earlier = mac.progress
            mac.pass(0.1, runner)
        }
        XCTAssertEqual(mac.log.last, "release")
        XCTAssertGreaterThanOrEqual(mac.progress, earlier + 2)

        // A failed reading can be slow too.
        mac.failsToRead = true
        runner.wake()
        earlier = mac.progress
        mac.pass(0.5, runner)
        XCTAssertGreaterThan(mac.progress, earlier)
    }

    func testRepeatedFailuresToOpenAreReported() throws {
        let mac = FakeMac(.make())
        mac.failsToOpen = true
        let runner = try mac.makeRunner()
        mac.pass(3, runner)
        XCTAssertEqual(mac.log.count, 3)
        XCTAssertEqual(mac.reports.last?.status, .unchanged(.keepsFailing(retries: true)))
        mac.failsToOpen = false
        runner.retry()
        XCTAssertEqual(mac.log.count, 4)
        mac.pass(1.5, runner)
        XCTAssertEqual(mac.reports.last?.status, .equalizing)
    }

    func testEachChangeIsReportedOnce() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(5, runner)
        XCTAssertEqual(mac.reports.map(\.status), [
            .checking(.confirmingCapture), .equalizing,
        ])
    }

    func testRejectedPresetLeavesTheCurrentProgramPlaying() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        let before = runner.currentReport()
        let operations = mac.log
        let maximum = EqualizerProgram.maximumBands
        let band = try EqualizerBand(frequency: 80, gain: 1, q: 1)
        var settings = runner.settings
        settings.preset = try EqualizerPreset(
            name: "Too many", bands: Array(repeating: band, count: maximum + 1)
        )
        XCTAssertThrowsError(try runner.apply(settings)) {
            XCTAssertEqual(
                $0 as? DSPParameterError, .tooManyBands(count: maximum + 1, maximum: maximum)
            )
        }
        XCTAssertEqual(runner.currentReport(), before)
        XCTAssertEqual(mac.log, operations)
    }

    func testStatusAndStopCountEachSessionOnceIncludingTheFade() throws {
        let mac = FakeMac(.make(rate: 16_000))
        let high = try EqualizerBand(frequency: 12_000, gain: 3, q: 1)
        let runner = try mac.makeRunner(bands: [high])
        mac.pass(1.5, runner)
        mac.playbackStats.limitedFrames = 4
        mac.playbackStats.inputDiscontinuities = 1
        let first = runner.currentReport()
        XCTAssertEqual(first.counters.limitedFrames, 4)
        XCTAssertEqual(runner.currentReport(), first)

        mac.conditions = .make("B", rate: 16_000)
        runner.update(mac.conditions)
        mac.pass(2, runner)
        mac.playbackStats.limitedFrames = 3
        mac.playbackStats.outputDiscontinuities = 2
        XCTAssertEqual(runner.currentReport().counters.limitedFrames, 8)
        // Louder than anything before, after the last tick.
        mac.outputPeak = 0.75
        runner.stop()
        let summary = try XCTUnwrap(mac.reports.last)
        XCTAssertEqual(summary.status, .stopped(.requested))
        XCTAssertEqual(summary.outputName, "B")
        XCTAssertEqual(summary.sampleRate, 16_000)
        XCTAssertEqual(summary.skippedBands, [high])
        XCTAssertEqual(summary.counters.limitedFrames, 9)
        XCTAssertEqual(summary.counters.inputDiscontinuities, 1)
        XCTAssertEqual(summary.counters.outputDiscontinuities, 2)
        XCTAssertEqual(summary.counters.highestOutput, 0.75)
    }
}

/// Simulates the Mac and its sessions, and records what the runner does.
private final class FakeMac: EngineSession {
    private struct Failure: Error {}

    var conditions: AudioSnapshot
    var isStopRequested = false
    var failsToOpen = false
    var failsToRelease = false
    var keepsLayout = true
    /// The aggregate device changes while it opens, which the conditions do not show.
    var changesWhileOpening = false
    var failsToRead = false
    var outputPeak: Float = 0.5
    var isMuterRunning = true
    /// What each attempt to mute finds, while there are any.
    var conditionsAtMuting: [AudioSnapshot] = []
    var onLayoutCheck: () -> Void = {}
    var onPlay: () -> Void = {}
    private(set) var progress = 0
    private(set) var log: [String] = []
    private(set) var reports: [EngineReport] = []
    private(set) var program: RAProgram?
    private(set) var sampleRate = 0.0
    var playbackStats = RAStats()
    private var now = 1000.0
    private var callbacks: UInt64 = 0
    private var isMuted = false

    init(_ conditions: AudioSnapshot) {
        self.conditions = conditions
    }

    func makeRunner(bands: [EqualizerBand]? = nil) throws -> EngineRunner {
        let bands = try bands ?? [EqualizerBand(frequency: 60, gain: 6, q: 1)]
        return EngineRunner(
            settings: EqualizerSettings(
                preset: try EqualizerPreset(name: "Test", preamp: 0, bands: bands), mode: .on
            ),
            keepsDuringCalls: false, conditions: conditions,
            environment: EngineEnvironment(
                now: { [unowned self] in now },
                snapshot: { [unowned self] in
                    if failsToRead { throw Failure() }
                    return conditions
                },
                isStopRequested: { [unowned self] in isStopRequested },
                unlessStopRequested: { [unowned self] body in
                    onPlay()
                    return !isStopRequested && body()
                },
                recordProgress: { [unowned self] in progress += 1 },
                open: { [unowned self] in try open($0, $1, $2) }
            ),
            report: { [unowned self] in reports.append($0) }
        )
    }

    /// Runs the engine for some seconds while music plays.
    func pass(_ seconds: Double, _ runner: EngineRunner) {
        for _ in 0..<Int((seconds * 10).rounded()) {
            now += 0.1
            callbacks += 10
            runner.tick()
        }
    }

    private func open(
        _ output: AudioDevice, _ design: (Double) throws -> RAProgram,
        _ isCurrent: () throws -> Bool
    ) throws -> any EngineSession {
        sampleRate = conditions.output?.sampleRate ?? 0
        log.append("open \(output.name) \(Int(sampleRate))")
        if failsToOpen { throw SessionOpeningError.failed(Failure()) }
        program = try design(sampleRate)
        try cancelIfChanged(isCurrent)
        playbackStats = RAStats()
        isMuted = false
        return self
    }

    private func cancelIfChanged(_ isCurrent: () throws -> Bool) throws {
        guard try !isCurrent() || changesWhileOpening else { return }
        log.append("cancel")
        throw SessionOpeningError.cancelled
    }

    func mute(isCurrent: () throws -> Bool) throws {
        if !conditionsAtMuting.isEmpty { conditions = conditionsAtMuting.removeFirst() }
        try cancelIfChanged(isCurrent)
        log.append("mute")
        isMuted = true
    }

    func playWhenMuted() -> Bool {
        guard isMuterRunning else { return false }
        log.append("play")
        return true
    }

    func setProgram(_ program: RAProgram) -> Bool {
        log.append("program")
        self.program = program
        return true
    }

    func read() -> SessionReading? {
        var stats = RAStats()
        stats.callbacks = callbacks
        return SessionReading(
            capture: stats, muting: isMuted ? stats : nil, inputPeak: 0.5, outputPeak: outputPeak,
            hasFault: false
        )
    }

    func hasApprovedLayout() throws -> Bool {
        onLayoutCheck()
        return keepsLayout
    }

    func release() -> [ReleaseFailure] {
        // One more frame is limited during the fade.
        playbackStats.limitedFrames += 1
        log.append("release")
        return failsToRelease ? [ReleaseFailure(step: "tap", underlying: Failure())] : []
    }
}
