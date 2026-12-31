@testable import AudioEngine
@testable import AudioRouting
import RealtimeAudio
import SharedModels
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
        mac.pass(0.5, runner)
        mac.conditions = .make(microphone: true)
        mac.pass(2, runner)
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
        while mac.log.last != "mute" { mac.pass(0.1, runner) }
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

    func testEachActionFeedsTheWatchdog() throws {
        let mac = FakeMac(.make())
        let runner = try mac.makeRunner()
        mac.pass(1.5, runner)
        XCTAssertEqual(mac.progress, 2)
        runner.wake()
        XCTAssertEqual(mac.progress, 3)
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
    private(set) var progress = 0
    private(set) var log: [String] = []
    private(set) var reports: [EngineReport] = []
    private(set) var program: RAProgram?
    private(set) var sampleRate = 0.0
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
        isMuted = false
        return self
    }

    private func cancelIfChanged(_ isCurrent: () throws -> Bool) throws {
        guard try !isCurrent() || changesWhileOpening else { return }
        log.append("cancel")
        throw SessionOpeningError.cancelled
    }

    func mute(isCurrent: () throws -> Bool) throws {
        try cancelIfChanged(isCurrent)
        log.append("mute")
        isMuted = true
    }

    func playWhenMuted() -> Bool {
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
            capture: stats, muting: isMuted ? stats : nil, inputPeak: 0.5, outputPeak: 0.5,
            hasFault: false
        )
    }

    func hasApprovedLayout() throws -> Bool { keepsLayout }

    func release() -> [ReleaseFailure] {
        log.append("release")
        return failsToRelease ? [ReleaseFailure(step: "tap", underlying: Failure())] : []
    }
}
