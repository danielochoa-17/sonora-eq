import AudioEngine
import Darwin
import Foundation
import os
import PresetManager
import SharedModels

@main
enum SonoraCLI {
    static func main() {
        do {
            switch try Arguments(Array(CommandLine.arguments.dropFirst())) {
            case .help: print(Arguments.usage)
            case .start(let path, let keeps, let hangs):
                // Launch Services does not preserve the terminal's working directory.
                let environment = ProcessInfo.processInfo.environment
                guard let root = environment["SONORA_ROOT"],
                      let launcher = environment["SONORA_LAUNCHER"].flatMap(pid_t.init),
                      Bundle.main.bundleURL.pathExtension == "app" else {
                    throw InputError.missingLauncher
                }
                let directory = URL(fileURLWithPath: root, isDirectory: true)
                try run(
                    directory, launcher: launcher, preset: path, keepsDuringCalls: keeps,
                    simulatesHang: hangs
                )
            }
        } catch {
            FileHandle.standardError.write(Data("Error: \(errorText(error))\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func load(_ path: String, in root: URL) throws -> EqualizerPreset {
        let url = URL(fileURLWithPath: path, relativeTo: root)
        return try PresetCodec().decode(Data(contentsOf: url))
    }

    private static func run(
        _ root: URL, launcher: pid_t, preset path: String, keepsDuringCalls: Bool,
        simulatesHang: Bool
    ) throws {
        let preset = try load(path, in: root)
        let stopped = DispatchSemaphore(value: 0)
        let engine = AudioEngine { report in
            writeLine(statusText(report))
            // After a failed release the engine itself must exit with failure.
            if report.status == .stopped(.requested) { stopped.signal() }
        }
        // The engine forgets a request to stop that comes before its start.
        let isStopRequested = OSAllocatedUnfairLock(initialState: false)
        let stop: @Sendable () -> Void = {
            isStopRequested.withLock { $0 = true }
            engine.stop()
        }
        let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler(handler: stop)
            source.activate()
            return source
        }
        // Closed input shows this too, but not while a command waits for a slow file.
        let launcherExit = DispatchSource.makeProcessSource(
            identifier: launcher, eventMask: .exit, queue: .global()
        )
        launcherExit.setEventHandler(handler: stop)
        launcherExit.activate()
        // It could have ended before it was observed.
        if kill(launcher, 0) != 0 { stop() }

        writeLine(Command.guide)
        try engine.start(preset: preset, keepsDuringCalls: keepsDuringCalls)
        if isStopRequested.withLock({ $0 }) { engine.stop() }
        if simulatesHang {
            // Wait for startup, then block the actual control queue so its watchdog must act.
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                engine.requestStatus { _ in
                    writeLine("Simulating a control loop hang. Waiting for the watchdog.")
                    DispatchSemaphore(value: 0).wait()
                }
            }
        }
        DispatchQueue.global().async { readCommands(engine, in: root) }
        withExtendedLifetime((signals, launcherExit)) { stopped.wait() }
    }

    private static func readCommands(_ engine: AudioEngine, in root: URL) {
        while true {
            do {
                switch try Command(readLine()) {
                case .preset(let path):
                    engine.setPreset(try load(path, in: root)) { error in
                        if let error { writeLine(errorText(error)) }
                    }
                case .on: engine.turnOn()
                case .off: engine.turnOff()
                case .keepDuringCalls(let keeps): engine.setKeepsDuringCalls(keeps)
                case .status: engine.requestStatus { writeLine(statusText($0)) }
                case .retry: engine.retry()
                case .stop:
                    engine.stop()
                    return
                }
            } catch {
                writeLine(errorText(error))
            }
        }
    }

    private static func writeLine(_ message: String) {
        // Bypass stdio buffering so the final report reaches the pipe before _exit.
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
}
