import AudioEngine
import Darwin
import Foundation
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
                guard let root = ProcessInfo.processInfo.environment["SONORA_ROOT"],
                      Bundle.main.bundleURL.pathExtension == "app" else {
                    throw InputError.missingLauncher
                }
                let directory = URL(fileURLWithPath: root, isDirectory: true)
                try run(directory, preset: path, keepsDuringCalls: keeps, simulatesHang: hangs)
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
        _ root: URL, preset path: String, keepsDuringCalls: Bool, simulatesHang: Bool
    ) throws {
        let preset = try load(path, in: root)
        let stopped = DispatchSemaphore(value: 0)
        let engine = AudioEngine { report in
            writeLine(statusText(report))
            // After a failed release the engine itself must exit with failure.
            if report.status == .stopped(.requested) { stopped.signal() }
        }
        let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { engine.stop() }
            source.activate()
            return source
        }
        writeLine(Command.guide)
        try engine.start(preset: preset, keepsDuringCalls: keepsDuringCalls)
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
        withExtendedLifetime(signals) { stopped.wait() }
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
