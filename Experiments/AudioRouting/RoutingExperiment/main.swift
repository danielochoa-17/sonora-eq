import Foundation
import RoutingSupport

/// Writes immediately, so the launch script can follow the output.
func log(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

let usage = """
    Usage:
      RoutingExperiment list
      RoutingExperiment snapshot
      RoutingExperiment run --output UID [--seconds N] [--self-capture | --playback]
                            [--confirm-physical UID] [--coexistence] [--simulate-hang]
    Without --self-capture or --playback, a run captures audio and outputs silence.
    """

do {
    switch try ExperimentCommand(arguments: Array(CommandLine.arguments.dropFirst())) {
    case .list:
        let defaultUID = try AudioSystem.defaultOutputUID()
        for (_, device) in try AudioSystem.outputs() {
            let marker = device.uid == defaultUID ? "*" : " "
            log("\(marker) \(device.name)\n    uid: \(device.uid)\n    kind: \(device.kind)"
                + "\n    owner: \(device.owner ?? "not reported")")
        }
    case .snapshot:
        for (name, value) in try AudioSystem.state().settings.sorted(by: { $0.key < $1.key }) {
            log("\(name): \(value)")
        }
    case .run(let options):
        let run = ExperimentRun(options: options)
        // The launch script reads these lines.
        log("limit: \(Int(run.externalLimit.rounded(.up)))")
        log("pid: \(getpid())")
        let passed = try run.perform()
        log("result: \(passed ? "passed" : "failed")")
        exit(passed ? 0 : 1)
    }
} catch let error as ExperimentCommandError {
    log("error: \(error)\n\(usage)")
    exit(64)
} catch {
    log("error: \(error)")
    exit(1)
}
