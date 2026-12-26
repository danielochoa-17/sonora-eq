/// Decides what the callback plays, from elapsed time and measured levels.
///
/// Captured audio is played only after the self-capture check passes.
public struct SessionDirector {
    public enum Playback: Equatable, Sendable {
        case silent
        case marker
        case captured(gain: Float)
    }

    public enum Ending: Equatable, Sendable {
        case completed
        case selfCaptured
        case inconclusive(String)
    }

    public enum Decision: Equatable, Sendable {
        case play(Playback)
        case end(Ending)
    }

    /// Linear peaks since the previous update, and whether capture ran without interruption.
    public struct Levels: Equatable, Sendable {
        public let input: Float
        public let output: Float
        public let markerInInput: Float
        public let isContinuous: Bool

        public init(input: Float, output: Float, markerInInput: Float, isContinuous: Bool) {
            self.input = input
            self.output = output
            self.markerInInput = markerInInput
            self.isContinuous = isContinuous
        }
    }

    private enum Phase {
        case silent
        case awaitingReference(checked: Bool)
        case awaitingQuiet
        case marker
        /// Silence after the marker, to catch a late capture of it.
        case draining
        case playing(step: Int)
    }

    static let waitLimit = 30.0
    static let settleTime = 1.0
    static let markerTime = 3.0
    static let drainTime = 1.0
    /// Longest duration of each level before the last one.
    static let levelTime = 5.0
    /// Unchanged, 20 dB lower, silent, unchanged.
    static let gains: [Float] = [1, 0.1, 0, 1]
    /// Another equalizer may add its own copy of the audio, so nothing plays unchanged.
    static let coexistenceGains: [Float] = [0.1, 0, 0.1]

    private let gains: [Float]
    private let program: RunOptions.Program
    private let seconds: Double
    private var phase: Phase
    private var phaseStart = 0.0
    /// When the awaited condition started to hold without interruption.
    private var heldSince: Double?
    private var referencePeak: Float = 0
    private var emittedPeak: Float = 0
    private var capturedPeak: Float = 0
    private var markerInCapture: Float = 0

    public init(program: RunOptions.Program, seconds: Double, isCoexisting: Bool) {
        gains = isCoexisting ? Self.coexistenceGains : Self.gains
        self.program = program
        self.seconds = seconds
        self.phase = program == .silent ? .silent : .awaitingReference(checked: false)
    }

    /// Upper bound in seconds, used to set the deadline.
    public static func longestDuration(program: RunOptions.Program, seconds: Double) -> Double {
        switch program {
        case .silent: seconds
        case .selfCapture: 2 * waitLimit + markerTime + drainTime
        case .playback: 3 * waitLimit + markerTime + drainTime + seconds
        }
    }

    public var instruction: String {
        switch phase {
        case .silent: "Silent run. The reference sound should be inaudible."
        case .awaitingReference: "Play the reference sound."
        case .awaitingQuiet: "Stop the reference sound."
        case .marker: "Playing the marker tone. It should be audible."
        case .draining: "Checking for a late marker."
        case .playing(let step): "Playing captured audio at gain \(gains[step])."
        }
    }

    /// - Parameter time: Seconds since the run started. It must not decrease.
    public mutating func update(time: Double, levels: Levels) -> Decision {
        let elapsed = time - phaseStart
        let hasSignal = levels.input >= SelfCaptureCheck.signalThreshold

        switch phase {
        case .silent:
            return elapsed >= seconds ? .end(.completed) : .play(.silent)

        case .awaitingReference(let checked):
            if !checked { referencePeak = max(referencePeak, levels.input) }
            if holds(hasSignal, at: time) {
                enter(checked ? .playing(step: 0) : .awaitingQuiet, at: time)
                return .play(checked ? .captured(gain: gains[0]) : .silent)
            }
            return elapsed >= Self.waitLimit
                ? .end(.inconclusive("The reference sound was not captured.")) : .play(.silent)

        case .awaitingQuiet:
            if holds(!hasSignal && levels.isContinuous, at: time) {
                enter(.marker, at: time)
                return .play(.marker)
            }
            return elapsed >= Self.waitLimit
                ? .end(.inconclusive("Another sound kept playing.")) : .play(.silent)

        case .marker, .draining:
            guard levels.isContinuous else {
                return .end(.inconclusive("Capture was interrupted during the marker."))
            }
            emittedPeak = max(emittedPeak, levels.output)
            capturedPeak = max(capturedPeak, levels.input)
            markerInCapture = max(markerInCapture, levels.markerInInput)
            if case .draining = phase {
                return elapsed >= Self.drainTime
                    ? finishSelfCaptureCheck(at: time) : .play(.silent)
            }
            guard elapsed >= Self.markerTime else { return .play(.marker) }
            enter(.draining, at: time)
            return .play(.silent)

        case .playing(let step):
            return updatePlayback(step: step, elapsed: elapsed, time: time)
        }
    }

    private mutating func finishSelfCaptureCheck(at time: Double) -> Decision {
        let check = SelfCaptureCheck(
            referencePeak: referencePeak, emittedPeak: emittedPeak,
            capturedPeak: capturedPeak, markerInCapture: markerInCapture
        )
        switch check.result {
        case .failed:
            return .end(.selfCaptured)
        case .inconclusive(let reason):
            return .end(.inconclusive(reason))
        case .passed where program == .playback:
            enter(.awaitingReference(checked: true), at: time)
            return .play(.silent)
        case .passed:
            return .end(.completed)
        }
    }

    private mutating func updatePlayback(step: Int, elapsed: Double, time: Double) -> Decision {
        let shortStep = min(Self.levelTime, seconds / Double(gains.count))
        let isLast = step == gains.count - 1
        let duration = isLast ? seconds - shortStep * Double(step) : shortStep
        guard elapsed >= duration else {
            return .play(.captured(gain: gains[step]))
        }
        guard !isLast else { return .end(.completed) }
        enter(.playing(step: step + 1), at: time)
        return .play(.captured(gain: gains[step + 1]))
    }

    private mutating func holds(_ condition: Bool, at time: Double) -> Bool {
        guard condition else {
            heldSince = nil
            return false
        }
        let start = heldSince ?? time
        heldSince = start
        return time - start >= Self.settleTime
    }

    private mutating func enter(_ next: Phase, at time: Double) {
        phase = next
        phaseStart = time
        heldSince = nil
    }
}
