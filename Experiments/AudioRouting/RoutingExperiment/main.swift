import Foundation
import RoutingSupport

/// The bundle identifier in Info.plist. Read-only commands run outside the bundle.
private let experimentBundleID = "io.github.danielochoa-17.sonora-eq.routing-experiment"

/// Writes immediately, so the launch script can follow the output.
func log(_ message: String) {
    FileHandle.standardOutput.write(Data((message + "\n").utf8))
}

let usage = """
    Usage:
      RoutingExperiment list
      RoutingExperiment snapshot
      RoutingExperiment run --output UID [--seconds N] [program] [--zero-input]
                            [--confirm-physical UID] [--coexistence] [--simulate-hang]
    Programs:
      --self-capture | --playback | --unmuted [--check-permission]
      --confirm-then-mute | --live-mute | --second-tap [--play | --play-early] | --rebuild COUNT
    Without a program, a run mutes other audio, captures it and outputs silence.
    """

/// Prints what each device offers and which processes use audio. It changes nothing.
private func printAudioUse() throws {
    log("\ndevices:")
    for (id, device) in try AudioSystem.devices() {
        log("  \(device.name) [\(device.uid)]: \(try AudioSystem.format(of: id))")
    }
    log("\nprocesses that use audio:")
    func names(_ devices: [AudioDevice?]) -> String {
        devices.map { $0?.name ?? "unknown device" }.joined(separator: ", ")
    }
    let active = try AudioSystem.processes().filter { $0.isRunningInput || $0.isRunningOutput }
    if active.isEmpty { log("  none") }
    for process in active {
        log("""
              \(process.bundleID.isEmpty ? "no bundle ID" : process.bundleID) (\(process.pid))
                input: \(process.isRunningInput) [\(names(process.inputDevices))]
                output: \(process.isRunningOutput) [\(names(process.outputDevices))]
                counts as microphone use: \(process.usesMicrophone(ownBundleID: experimentBundleID))
            """)
    }
}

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
        try printAudioUse()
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
