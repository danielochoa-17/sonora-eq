@testable import AudioEngine
import AudioRouting
import XCTest

final class EngineModelTests: XCTestCase {
    // MARK: - Start

    func testWaitsWithoutASessionUntilSomethingPlays() {
        var run = Run(.make(playing: false))
        run.pass(120)
        XCTAssertEqual(run.actions, [])
        XCTAssertEqual(run.status, .checking(.waitingForPlayback))

        run.send(.conditions(.make()))
        XCTAssertEqual(run.actions, [.open])
        run.pass(1, signal: true)
        XCTAssertEqual(run.actions, [.open])
        run.pass(0.3, signal: true)
        XCTAssertEqual(run.actions, [.open, .mute])
        XCTAssertEqual(run.status, .equalizing)
    }

    func testSilenceNeverMutesAndHintsAtThePermission() {
        var run = Run(.make())
        run.pass(4.5)
        XCTAssertEqual(run.status, .checking(.confirmingCapture))
        run.pass(1)
        XCTAssertEqual(run.status, .checking(.silent))
        run.pass(100)
        // It reopens every 30 s, which is not a failure.
        XCTAssertEqual(run.actions, [.open] + [.release, .open, .release, .open, .release, .open])
        run.pass(1.3, signal: true)
        XCTAssertEqual(run.actions.last, .mute)
    }

    func testAShortSoundDoesNotMute() {
        var run = Run(.make())
        run.pass(0.8, signal: true)
        run.pass(0.2)
        run.pass(0.8, signal: true)
        run.pass(2)
        XCTAssertEqual(run.actions, [.open])
    }

    /// A delayed reading holds the peak of the whole delay.
    func testADelayedReadingDoesNotConfirmASound() {
        var run = Run(.make())
        run.pass(0.2, signal: true)
        run.wait(1)
        run.pass(0.6, signal: true)
        XCTAssertEqual(run.actions, [.open])
        run.pass(1.2, signal: true)
        XCTAssertEqual(run.actions, [.open, .mute])

        // Another event during the delay does not replace the missing reading.
        var delayed = Run(.make())
        delayed.pass(0.3, signal: true)
        delayed.wait(1)
        delayed.send(.retry)
        XCTAssertEqual(delayed.actions, [.open])

        // The peak of a slightly late reading can be older than the reading.
        var late = Run(.make())
        late.pass(0.9, signal: true)
        late.wait(0.3)
        late.pass(0.1, signal: true)
        late.pass(0.1)
        XCTAssertEqual(late.actions, [.open])
    }

    func testPlaybackThatStopsClosesTheConfirmingSession() {
        var run = Run(.make())
        run.send(.time)
        run.send(.conditions(.make(playing: false)))
        XCTAssertEqual(run.actions, [.open, .release])
        XCTAssertEqual(run.status, .checking(.waitingForPlayback))
    }

    // MARK: - Changes

    func testOutputChangeReleasesFirstAndThenOpens() {
        var run = Run.equalizing()
        run.send(.conditions(.make("B")))
        XCTAssertEqual(run.actions, [.release])
        XCTAssertEqual(run.status, .checking(.settling))
        run.pass(0.4)
        XCTAssertEqual(run.actions, [.release])
        run.pass(0.2)
        XCTAssertEqual(run.actions, [.release, .open])
    }

    func testEventsOfOneChangeCauseOneRelease() {
        var run = Run.equalizing()
        run.send(.conditions(.make(microphone: true)))
        run.pass(0.3)
        run.send(.conditions(.make(rate: 24_000, microphone: true)))
        run.pass(0.3)
        XCTAssertEqual(run.status, .checking(.settling))
        run.send(.conditions(.make("B", microphone: true)))
        run.pass(2)
        XCTAssertEqual(run.actions, [.release])
        XCTAssertEqual(run.status, .steppedAside)
    }

    func testWakeCausesOneRecovery() {
        var run = Run.equalizing()
        run.send(.wake)
        run.pass(0.7)
        XCTAssertEqual(run.actions, [.release, .open])
    }

    func testUnsupportedOutputGivesAReasonUntilTheNextOne() {
        var run = Run(.make(inputStreams: 1))
        run.pass(120)
        XCTAssertEqual(run.actions, [])
        XCTAssertEqual(run.status, .unchanged(.unsupported(.hasInputs(name: "A"))))
        run.send(.conditions(.make("B")))
        run.pass(0.6)
        XCTAssertEqual(run.actions, [.open])

        var none = Run(AudioSnapshot(
            output: nil, isMicrophoneInUse: false, isOtherOutputRunning: true
        ))
        none.pass(1)
        XCTAssertEqual(none.status, .unchanged(.noOutput))
    }

    func testOutputRefusedWhileOpeningIsNotTriedAgain() {
        var run = Run(.make())
        run.results[.open] = .unsupported(.unexpectedFormat)
        run.pass(300)
        XCTAssertEqual(run.actions, [.open])
        XCTAssertEqual(run.status, .unchanged(.unsupported(.unexpectedFormat)))
        run.results = [:]
        run.send(.conditions(.make(rate: 44_100)))
        run.pass(0.6)
        XCTAssertEqual(run.actions, [.open, .open])
    }

    // MARK: - Calls

    func testStepsAsideDuringACallAndReturns() {
        var run = Run.equalizing()
        run.send(.conditions(.make(microphone: true)))
        run.pass(60)
        XCTAssertEqual(run.actions, [.release])
        XCTAssertEqual(run.status, .steppedAside)
        run.send(.conditions(.make()))
        run.pass(0.6)
        XCTAssertEqual(run.actions, [.release, .open])
    }

    func testMicrophoneInUseAtTheStartPreventsASession() {
        var run = Run(.make(microphone: true))
        run.pass(60)
        XCTAssertEqual(run.actions, [])
        XCTAssertEqual(run.status, .steppedAside)
    }

    func testSettingKeepsTheEqualizerDuringCalls() {
        var run = Run.equalizing(keepsDuringCalls: true)
        run.send(.conditions(.make(microphone: true)))
        run.pass(10, signal: true)
        XCTAssertEqual(run.actions, [])
        XCTAssertEqual(run.status, .equalizing)
        // The setting applies at once in both directions.
        run.send(.keepDuringCalls(false))
        XCTAssertEqual(run.actions, [.release])
        XCTAssertEqual(run.status, .steppedAside)
        run.send(.keepDuringCalls(true))
        XCTAssertEqual(run.actions, [.release, .open])
    }

    // MARK: - Silence

    func testLongSilenceReturnsTheOriginal() {
        var run = Run.equalizing()
        run.pass(10, signal: true)
        run.pass(2.8)
        XCTAssertEqual(run.actions, [])
        run.pass(0.1, signal: true)
        run.pass(2.8)
        XCTAssertEqual(run.actions, [])
        run.pass(0.3)
        XCTAssertEqual(run.actions, [.release, .open])
    }

    func testQuickPausesAndOutputChangesAreNotFailures() {
        var pauses = Run.equalizing()
        for _ in 0..<5 {
            pauses.pass(1, signal: true)
            pauses.send(.conditions(.make(playing: false)))
            pauses.pass(4)
            XCTAssertEqual(pauses.status, .checking(.waitingForPlayback))
            pauses.send(.conditions(.make()))
            pauses.pass(1.4, signal: true)
            XCTAssertEqual(pauses.status, .equalizing)
        }
        var changes = Run.equalizing()
        for name in ["B", "C", "D", "E"] {
            changes.send(.conditions(.make(name)))
            changes.pass(2, signal: true)
            XCTAssertEqual(changes.status, .equalizing)
        }
    }

    // MARK: - Failures

    func testThreeFailuresPauseAndThenAllowOneAttempt() {
        var run = Run(.make())
        run.results[.open] = .failed
        run.pass(3)
        XCTAssertEqual(run.actions, [.open, .open, .open])
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)))
        run.pass(55)
        XCTAssertEqual(run.actions.count, 3)
        run.pass(10)
        XCTAssertEqual(run.actions.count, 4)
        run.pass(1000)
        XCTAssertEqual(run.actions.count, 4)
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: false)))

        // A new rate on the same output does not allow another attempt.
        run.send(.conditions(.make(rate: 44_100)))
        run.pass(1)
        XCTAssertEqual(run.actions.count, 4)
        for event in [EngineModel.Event.retry, .wake, .conditions(.make("B"))] {
            var next = run
            next.send(event)
            next.pass(0.6)
            XCTAssertGreaterThan(next.actions.count, 4, "\(event)")
        }
    }

    func testSessionsThatEndEarlyAreFailures() {
        let endings: [(inout Run) -> Void] = [
            { $0.pass(0.1, signal: true, fault: true) },
            { $0.pass(2.2, signal: true, callbacks: false) },
            { $0.pass(2.2, signal: true, mutingCallbacks: false) },
            // Muted, but nothing more is heard while another process still plays.
            { $0.pass(3.2) },
        ]
        for (index, end) in endings.enumerated() {
            var run = Run.equalizing()
            for _ in 0..<2 {
                end(&run)
                run.pass(2, signal: true)
                XCTAssertEqual(run.status, .equalizing, "ending \(index)")
            }
            end(&run)
            run.pass(2, signal: true)
            XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)), "ending \(index)")
        }
    }

    func testRateChangesCausedByTheSessionItselfAreFailures() {
        var run = Run.equalizing()
        for rate in [44_100.0, 48_000, 44_100] {
            XCTAssertEqual(run.status, .equalizing)
            run.send(.conditions(.make(rate: rate)))
            run.pass(2, signal: true)
        }
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)))
    }

    func testRateChangesWhileConfirmingAreFailures() {
        var run = Run(.make())
        for rate in [44_100.0, 48_000, 44_100] {
            run.pass(0.6, signal: true)
            XCTAssertEqual(run.actions.last, .open)
            run.send(.conditions(.make(rate: rate)))
        }
        run.pass(0.6)
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)))
    }

    /// The action that a change cancels and the change itself are one failure.
    func testOneChangeIsOneFailure() {
        var run = Run(.make())
        run.results[.mute] = .deviceChanged
        for rate in [44_100.0, 48_000] {
            run.actions = []
            for _ in 0..<30 where !run.actions.contains(.mute) { run.pass(0.1, signal: true) }
            XCTAssertEqual(run.actions.last, .release)
            run.send(.conditions(.make(rate: rate)))
        }
        run.results = [:]
        run.pass(2, signal: true)
        XCTAssertEqual(run.status, .equalizing)
    }

    /// Wireless headphones change their rate around a call, often before or after the microphone.
    func testCallsAreNotFailures() {
        for keeps in [false, true] {
            var run = Run.equalizing(keepsDuringCalls: keeps)
            for _ in 0..<5 {
                run.send(.conditions(.make(rate: 24_000)))
                run.pass(0.1, signal: true)
                run.send(.conditions(.make(rate: 24_000, microphone: true)))
                run.pass(2, signal: true)
                XCTAssertEqual(run.status, keeps ? .equalizing : .steppedAside)
                run.send(.conditions(.make(rate: 24_000)))
                run.pass(2, signal: true)
                XCTAssertEqual(run.status, .equalizing)
                run.send(.conditions(.make()))
                // Long enough that the next call must explain its own change.
                run.pass(6, signal: true)
                XCTAssertEqual(run.status, .equalizing)
            }
        }
    }

    /// The microphone can start after the engine already tried again.
    func testLateCallsExplainEarlierFailures() {
        var run = Run.equalizing()
        for _ in 0..<4 {
            run.pass(0.1, signal: true, fault: true)
            run.send(.conditions(.make(rate: 24_000)))
            run.pass(2, signal: true)
            run.send(.conditions(.make(rate: 24_000, microphone: true)))
            run.pass(1)
            XCTAssertEqual(run.status, .steppedAside)
            run.send(.conditions(.make()))
            run.pass(7, signal: true)
            XCTAssertEqual(run.status, .equalizing)
        }
    }

    /// An old failure must not prevent the forgiveness of recent ones.
    func testCallForgivesOnlyTheRecentFailures() {
        var run = Run.equalizing()
        // At 0, 2 and 4 seconds. The call starts at 5.5 seconds.
        run.pass(0.1, signal: true, fault: true)
        for _ in 0..<2 {
            run.pass(1.9, signal: true)
            XCTAssertEqual(run.status, .equalizing)
            run.pass(0.1, signal: true, fault: true)
        }
        run.pass(1.5)
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)))
        run.send(.conditions(.make(microphone: true)))
        run.send(.conditions(.make()))
        run.pass(6, signal: true)
        // The first failure still counts, so two more are enough.
        for _ in 0..<2 {
            XCTAssertEqual(run.status, .equalizing)
            run.pass(0.1, signal: true, fault: true)
            run.pass(2, signal: true)
        }
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)))
    }

    func testTheSameOutputDoesNotGetNewAttemptsByDisappearing() {
        var run = Run(.make())
        run.results[.open] = .failed
        run.pass(100)
        let count = run.actions.count
        for _ in 0..<3 {
            run.send(.conditions(AudioSnapshot(
                output: nil, isMicrophoneInUse: false, isOtherOutputRunning: true
            )))
            run.pass(1)
            XCTAssertEqual(run.status, .unchanged(.noOutput))
            run.send(.conditions(.make()))
            run.pass(2)
        }
        XCTAssertEqual(run.actions.count, count)
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: false)))
    }

    func testSessionsThatMakeTheConditionsUnreadableAreFailures() {
        var run = Run.equalizing()
        for _ in 0..<3 {
            XCTAssertEqual(run.status, .equalizing)
            run.send(.failedConditions)
            run.pass(1.1, signal: true)
            run.send(.conditions(.make()))
            run.pass(2, signal: true)
        }
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)))
    }

    func testNothingMutesWhileTheConditionsAreUnknown() {
        var run = Run(.make())
        run.pass(0.9, signal: true)
        run.send(.failedConditions)
        run.pass(0.6, signal: true)
        run.send(.conditions(.make()))
        run.pass(0.9, signal: true)
        XCTAssertEqual(run.actions, [.open])
        run.pass(0.4, signal: true)
        XCTAssertEqual(run.actions, [.open, .mute])
    }

    /// A session that changes its own device must not reopen forever during a call.
    func testRepeatedChangesDuringACallAreFailures() {
        var run = Run.equalizing(keepsDuringCalls: true)
        run.send(.conditions(.make(microphone: true)))
        run.pass(6, signal: true)
        for rate in [24_000.0, 48_000, 24_000] {
            XCTAssertEqual(run.status, .equalizing)
            run.send(.conditions(.make(rate: rate, microphone: true)))
            run.pass(2, signal: true)
        }
        XCTAssertEqual(run.status, .unchanged(.keepsFailing(retries: true)))
    }

    func testUnreadableConditionsEndTheSessionOnlyIfTheyPersist() {
        var run = Run.equalizing()
        run.send(.failedConditions)
        run.pass(0.8, signal: true)
        run.send(.conditions(.make()))
        run.pass(5, signal: true)
        XCTAssertEqual(run.actions, [])
        // Another failure does not restart the limit, and only a good reading allows a new session.
        run.send(.failedConditions)
        run.pass(0.8, signal: true)
        run.send(.failedConditions)
        XCTAssertEqual(run.actions, [])
        run.pass(0.3, signal: true)
        XCTAssertEqual(run.actions, [.release])
        run.send(.failedConditions)
        run.pass(60, signal: true)
        XCTAssertEqual(run.actions, [.release])
        XCTAssertEqual(run.status, .checking(.settling))
        run.send(.conditions(.make()))
        run.pass(2, signal: true)
        XCTAssertEqual(run.status, .equalizing)
    }

    func testStablePlaybackClearsEarlierFailures() {
        var run = Run.equalizing()
        for _ in 0..<3 {
            // One failure less than the limit.
            for _ in 0..<2 {
                run.pass(0.1, signal: true, fault: true)
                run.pass(2, signal: true)
            }
            run.pass(33, signal: true)
            XCTAssertEqual(run.status, .equalizing)
        }
    }

    func testStalledConfirmingSessionIsReleased() {
        var run = Run(.make())
        run.pass(2.2, callbacks: false)
        XCTAssertEqual(run.actions, [.open, .release])
    }

    func testCancelledActionIsNotAFailure() {
        var run = Run(.make())
        run.results[.mute] = .cancelled
        run.pass(12, signal: true)
        XCTAssertGreaterThan(run.actions.filter { $0 == .mute }.count, 4)
        XCTAssertNotEqual(run.status, .unchanged(.keepsFailing(retries: true)))
    }

    // MARK: - End

    func testStopReleasesFromEveryState() {
        var silent = Run(.make())
        silent.pass(6)
        var failing = Run(.make())
        failing.results[.open] = .failed
        failing.pass(3)
        var settling = Run.equalizing()
        settling.send(.wake)
        let states = [
            (Run.equalizing(), true), (silent, true), (failing, false), (settling, false),
            (Run(.make(playing: false)), false), (Run(.make(microphone: true)), false),
        ]
        for (state, isOpen) in states {
            var run = state
            run.actions = []
            run.send(.stop)
            XCTAssertEqual(run.actions, isOpen ? [.release, .finish] : [.finish])
            XCTAssertEqual(run.status, .stopped(.requested))
            run.send(.conditions(.make("B")))
            run.pass(5, signal: true)
            XCTAssertEqual(run.status, .stopped(.requested))
        }
    }

    func testFailedReleaseEndsTheProcess() {
        for event in [EngineModel.Event.stop, .wake, .conditions(.make("B"))] {
            var run = Run.equalizing()
            run.results[.release] = .releaseFailed
            run.send(event)
            run.pass(120, signal: true)
            XCTAssertEqual(run.actions, [.release, .endProcess])
            XCTAssertEqual(run.status, .stopped(.releaseFailed))
        }
        var opening = Run(.make())
        opening.results[.open] = .releaseFailed
        opening.pass(120)
        XCTAssertEqual(opening.actions, [.open, .endProcess])
    }

    /// Every order of events must keep the rules that protect the sound.
    func testRandomEventsKeepTheRules() {
        var random = SeededGenerator(state: 11)
        for _ in 0..<300 {
            var run = Run(.make())
            run.checksRules = true
            var output = "A"
            var keeps = false
            for _ in 0..<60 {
                switch Int.random(in: 0..<9, using: &random) {
                case 0:
                    run.send(.conditions(.make("B")))
                    if output != "B" { XCTAssertFalse(run.isOpen) }
                    output = "B"
                case 1:
                    run.send(.conditions(.make(microphone: true)))
                    if output != "A" || !keeps { XCTAssertFalse(run.isOpen) }
                    output = "A"
                case 2:
                    run.send(.conditions(.make(playing: false)))
                    output = "A"
                case 3:
                    run.send(.conditions(.make()))
                    run.send(.conditions(.make(rate: 44_100)))
                    XCTAssertFalse(run.isOpen)
                    output = "A"
                case 4:
                    run.send(.wake)
                    XCTAssertFalse(run.isOpen)
                case 5: run.send(.retry)
                case 6:
                    keeps = Bool.random(using: &random)
                    run.send(.keepDuringCalls(keeps))
                case 7:
                    run.results = [
                        [:], [.open: .failed], [.mute: .failed], [.mute: .cancelled],
                        [.open: .deviceChanged], [.mute: .deviceChanged],
                    ].randomElement(using: &random) ?? [:]
                default:
                    run.send(.conditions(.make()))
                    output = "A"
                }
                run.pass(
                    Double.random(in: 0...4, using: &random),
                    signal: Int.random(in: 0..<4, using: &random) > 0
                )
            }
        }
    }

    func testWatchdogMeasuresTheTimeWithoutProgress() {
        var timer = WatchdogTimer(now: 100)
        XCTAssertFalse(timer.hasExpired(at: 109.9))
        XCTAssertTrue(timer.hasExpired(at: 110))
        timer.recordProgress(at: 110)
        XCTAssertFalse(timer.hasExpired(at: 119.9))
        XCTAssertTrue(timer.hasExpired(at: 120))
    }
}

/// Runs a model with simulated time and records its actions.
private struct Run {
    var model: EngineModel
    var actions: [EngineModel.Action] = []
    /// What an action returns, if not success.
    var results: [EngineModel.Action: EngineModel.ActionResult] = [:]
    var checksRules = false
    private var now = 1000.0
    private var callbacks: UInt64 = 0
    private var mutingCallbacks: UInt64 = 0
    private(set) var isOpen = false
    private var isMuted = false
    private var signalSeconds = 0.0

    var status: EngineStatus { model.status }

    init(_ conditions: AudioSnapshot, keepsDuringCalls: Bool = false) {
        model = EngineModel(conditions: conditions, keepsDuringCalls: keepsDuringCalls)
    }

    static func equalizing(keepsDuringCalls: Bool = false) -> Run {
        var run = Run(.make(), keepsDuringCalls: keepsDuringCalls)
        run.pass(1.3, signal: true)
        XCTAssertEqual(run.status, .equalizing)
        run.actions = []
        return run
    }

    mutating func send(_ event: EngineModel.Event) {
        var next = event
        var count = 0
        while let action = model.handle(next, at: now) {
            count += 1
            // An error in the model could otherwise repeat an action forever.
            guard count <= 5 else { return XCTFail("\(action) repeats without time passing") }
            actions.append(action)
            if action == .finish || action == .endProcess { return }
            let result = results[action] ?? .succeeded
            if checksRules { check(action) }
            switch (action, result) {
            case (.open, .succeeded): (isOpen, signalSeconds) = (true, 0)
            case (.mute, .succeeded): isMuted = true
            case (.release, .succeeded): (isOpen, isMuted) = (false, false)
            default: break
            }
            next = .result(result)
        }
    }

    /// Lets time pass without a reading.
    mutating func wait(_ seconds: Double) {
        now += seconds
    }

    /// Sends readings ten times per second, as the engine does.
    mutating func pass(
        _ seconds: Double, signal: Bool = false, fault: Bool = false, callbacks runs: Bool = true,
        mutingCallbacks mutingRuns: Bool = true
    ) {
        for _ in 0..<Int((seconds * 10).rounded()) {
            now += 0.1
            guard isOpen else {
                send(.time)
                continue
            }
            if runs { callbacks += 10 }
            if runs, mutingRuns { mutingCallbacks += 10 }
            signalSeconds = signal ? signalSeconds + 0.1 : 0
            send(.reading(EngineModel.Reading(
                hasSignal: signal, hasFault: fault, captureCallbacks: callbacks,
                mutingCallbacks: isMuted ? mutingCallbacks : nil
            )))
        }
    }

    private func check(_ action: EngineModel.Action) {
        switch action {
        case .open: XCTAssertFalse(isOpen)
        case .mute:
            XCTAssertTrue(isOpen && !isMuted)
            XCTAssertGreaterThan(signalSeconds, 0.95)
        case .release: XCTAssertTrue(isOpen)
        case .finish, .endProcess: break
        }
    }
}

extension AudioSnapshot {
    static func make(
        _ name: String = "A", rate: Double = 48_000, inputStreams: Int = 0,
        microphone: Bool = false, playing: Bool = true
    ) -> AudioSnapshot {
        AudioSnapshot(
            output: Output(
                device: AudioDevice(
                    uid: name, name: name, kind: .hardware, owner: "com.apple.audio.example",
                    inputStreams: inputStreams
                ),
                sampleRate: rate, channels: [2], streams: []
            ),
            isMicrophoneInUse: microphone, isOtherOutputRunning: playing
        )
    }
}

/// SplitMix64, so that every run tests the same events.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
