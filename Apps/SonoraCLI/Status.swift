import AudioEngine

func statusText(_ report: EngineReport) -> String {
    let counters = report.counters
    let rate = report.sampleRate.map { " (\($0) Hz)" } ?? ""
    let bands = report.skippedBands.map { "\($0.frequency) Hz" }.joined(separator: ", ")
    let problem = report.lastProblem.map { "\nLast problem \($0.debugDescription)" } ?? ""
    return """
    \(stateText(report))
    Output \(report.outputName?.debugDescription ?? "none")\(rate)
    Preset \(report.presetName.debugDescription), EQ \(report.isEqualizerOn ? "on" : "off"), \
    calls \(report.keepsDuringCalls ? "keep" : "pause")
    Skipped bands \(bands.isEmpty ? "none" : bands)
    Highest output \(counters.highestOutput) of 1, limited frames \(counters.limitedFrames), \
    input discontinuities \(counters.inputDiscontinuities), \
    output discontinuities \(counters.outputDiscontinuities)\(problem)
    """
}

private func stateText(_ report: EngineReport) -> String {
    switch report.status {
    case .checking(.settling): "Checking — waiting for changes to settle."
    case .checking(.waitingForPlayback): "Checking — waiting for playback."
    case .checking(.confirmingCapture): "Checking — listening for system audio."
    case .checking(.silent):
        "Checking — only silence. Resume playback or check Sonora’s system audio recording "
            + "permission in System Settings > Privacy & Security."
    case .equalizing:
        report.isEqualizerOn
            ? "Equalizing — capture confirmed." : "EQ off — flat at preset level."
    case .steppedAside: "Stepped aside — a microphone is in use."
    case .unchanged(.noOutput): "Unchanged — no default output."
    case .unchanged(.unsupported(let reason)):
        switch reason {
        case .notPhysical: "Unchanged — the output is virtual or aggregate."
        case .unknownOwner: "Unchanged — the output driver is unrecognized."
        case .hasInputs: "Unchanged — the output also has input streams."
        case .unexpectedStreams: "Unchanged — cannot identify a safe stereo pair."
        case .unexpectedFormat: "Unchanged — unsupported stream format."
        }
    case .unchanged(.keepsFailing(true)): "Unchanged — repeated failures. Will retry once."
    case .unchanged(.keepsFailing(false)):
        "Unchanged — retries exhausted. Type retry to try again."
    case .stopped(.requested): "Stopped — stop requested."
    case .stopped(.releaseFailed): "Stopped — release failed. Exiting to restore audio."
    }
}
